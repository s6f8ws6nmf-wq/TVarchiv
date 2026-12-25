import AVFoundation

/// Sťahuje MP4 po malých samostatných častiach (HTTP Range) namiesto jedného dlhého spojenia.
/// Server JOJ totiž spojenie, z ktorého prehrávač chvíľu nečíta (má plný buffer), po asi minúte zavrie.
final class ChunkLoader: NSObject, AVAssetResourceLoaderDelegate {
    static let scheme = "tvachunk"

    private let url: URL
    private let source: HTTPByteSource
    private let queue = DispatchQueue(label: "chunk-loader")
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]   // len na queue

    private let lock = NSLock()
    private var _size: Int64?
    private var _played: Double = 0
    private var _starving = true

    init(url: URL, headers: [String: String]) {
        self.url = url
        source = HTTPByteSource(url: url, headers: headers) { line in Task { @MainActor in PlaybackLog.add(line) } }
    }

    /// Asset, ktorý si dáta pýta cez tento loader.
    func makeAsset() -> AVURLAsset? {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        c.scheme = Self.scheme
        guard let u = c.url else { return nil }
        let asset = AVURLAsset(url: u)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    /// Stav prehrávania – podľa neho sa sťahuje len primerane dopredu.
    func update(played: Double, starving: Bool) {
        lock.lock(); defer { lock.unlock() }
        if played.isFinite { _played = min(1, max(0, played)) }
        _starving = starving
    }

    func cancel() {
        queue.async {
            self.tasks.values.forEach { $0.cancel() }
            self.tasks = [:]
            self.source.cancel()
        }
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        let id = ObjectIdentifier(request)
        tasks[id] = Task.detached { [weak self] in
            await self?.serve(request)
            self?.queue.async { self?.tasks[id] = nil }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        tasks[ObjectIdentifier(request)]?.cancel()
    }

    // MARK: - Sťahovanie

    private static let ahead: Int64 = 60_000_000      // koľko dopredu pred miestom prehrávania
    private static let burst: Int64 = 20_000_000      // toľko z každej požiadavky vždy bez čakania

    private func serve(_ request: AVAssetResourceLoadingRequest) async {
        do {
            let size = try await totalSize()
            if let info = request.contentInformationRequest {
                info.contentType = AVFileType.mp4.rawValue
                info.contentLength = size
                info.isByteRangeAccessSupported = true
            }
            if let data = request.dataRequest {
                let start = data.requestedOffset
                let end = data.requestsAllDataToEndOfResource ? size : min(size, start + Int64(data.requestedLength))
                var offset = data.currentOffset
                var step: Int64 = 262_144
                while offset < end {
                    try Task.checkCancellation()
                    while offset - start > Self.burst, shouldWait(offset: offset, size: size) {
                        try await Task.sleep(nanoseconds: 500_000_000)
                    }
                    let chunk = try await source.fetch(from: offset, to: min(end, offset + step) - 1).data
                    try Task.checkCancellation()
                    data.respond(with: chunk)
                    offset += Int64(chunk.count)
                    step = min(step * 2, 2_097_152)
                }
            }
            request.finishLoading()
        } catch {
            if !Task.isCancelled { request.finishLoading(with: error) }
        }
    }

    private func shouldWait(offset: Int64, size: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !_starving && offset > Int64(_played * Double(size)) + Self.ahead
    }

    private func knownSize() -> Int64? { lock.lock(); defer { lock.unlock() }; return _size }
    private func setSize(_ s: Int64) { lock.lock(); _size = s; lock.unlock() }

    private func totalSize() async throws -> Int64 {
        if let s = knownSize() { return s }
        guard let total = try await source.fetch(from: 0, to: 1).total else { throw URLError(.cannotParseResponse) }
        setSize(total)
        return total
    }
}
