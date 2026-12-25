// Test prevodníka MP4 → HLS.
//   hlstest serve <súbor|url> [posun]   spustí server a vypíše adresu
//   hlstest play  <súbor|url>           (macOS) prehrá výsledok skutočným AVPlayerom vrátane pretočenia
import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif

struct FileSource: ByteSource {
    let path: String
    func fetch(from: Int64, to: Int64) async throws -> (data: Data, total: Int64?) {
        let h = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? h.close() }
        let size = Int64(try h.seekToEnd())
        try h.seek(toOffset: UInt64(from))
        return (try h.read(upToCount: Int(to - from + 1)) ?? Data(), size)
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
@Sendable func log(_ s: String) { print("LOG", s) }
let source: ByteSource = args[2].hasPrefix("http")
    ? HTTPByteSource(url: URL(string: args[2])!, headers: ["User-Agent": "TVArchiv/6.4 (AppleTV; tvOS) CFNetwork"], log: log)
    : FileSource(path: args[2])
let t0 = Date()
let remuxer = try await HLSRemuxer(source: source, audioOffset: args.count > 3 ? Double(args[3])! : 0)
let server = try HLSServer(remuxer: remuxer, log: log)
print("index za \(String(format: "%.2f", Date().timeIntervalSince(t0))) s, úsekov \(remuxer.segmentCount), dĺžka \(remuxer.duration)")
print("URL \(server.url)")

if args[1] == "serve" {
    while true { try await Task.sleep(nanoseconds: 1_000_000_000) }
}
#if canImport(AVFoundation)
@MainActor func play() async throws {
    let item = AVPlayerItem(url: server.url)
    let player = AVPlayer(playerItem: item)
    player.volume = 0
    func fail(_ s: String) -> Never {
        print("CHYBA: \(s); status \(item.status.rawValue), \(String(describing: item.error))")
        item.errorLog()?.events.forEach { print("  ", $0.errorStatusCode, $0.errorComment ?? "") }
        exit(1)
    }
    player.play()
    func run(_ from: Double, _ seconds: Double) async throws {
        for _ in 0..<80 {
            try await Task.sleep(nanoseconds: 250_000_000)
            if item.status == .failed { fail("položka zlyhala") }
            if item.currentTime().seconds >= from + seconds { return }
        }
        fail("prehrávanie nepokračuje, čas \(item.currentTime().seconds)")
    }
    try await run(0, 8)
    print("OK začiatok, čas \(item.currentTime().seconds), dĺžka \(item.duration.seconds)")
    let types = item.tracks.compactMap { $0.assetTrack?.mediaType.rawValue ?? "?" }
    print("stopy \(types), obraz \(item.presentationSize)")
    guard abs(item.duration.seconds - remuxer.duration) < 1, item.presentationSize.width > 0 else { fail("zlá dĺžka alebo obraz") }
    let target = remuxer.duration * 0.6
    _ = await player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    try await run(target, 5)
    print("OK po pretočení, čas \(item.currentTime().seconds)")
    let errors = item.errorLog()?.events ?? []
    errors.forEach { print("  záznam:", $0.errorStatusCode, $0.errorComment ?? "") }
    if !errors.isEmpty { fail("prehrávač hlásil chyby") }
}
try await play()
print("VŠETKO V PORIADKU")
exit(0)
#endif
