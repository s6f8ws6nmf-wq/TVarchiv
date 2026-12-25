import AVKit
import UIKit

/// Režim obrazu – na roztiahnutie videa, ktoré je „stlačené“ na 4:3.
enum PictureMode: String, CaseIterable {
    case original, stretch, fill

    var title: String {
        switch self {
        case .original: return tr("Pôvodný pomer strán")
        case .stretch: return tr("Roztiahnuť na 16:9")
        case .fill: return tr("Vyplniť obrazovku (orezať)")
        }
    }

    var icon: String {
        switch self {
        case .original: return "rectangle"
        case .stretch: return "arrow.left.and.right.square"
        case .fill: return "arrow.up.left.and.arrow.down.right"
        }
    }

    var gravity: AVLayerVideoGravity {
        switch self {
        case .original: return .resizeAspect
        case .stretch: return .resize
        case .fill: return .resizeAspectFill
        }
    }

    /// Voľba sa pamätá pre každú reláciu zvlášť (epizódy jednej relácie majú rovnaký formát).
    static func saved(for showPath: String) -> PictureMode {
        PictureMode(rawValue: UserDefaults.standard.string(forKey: "picture." + showPath) ?? "") ?? .original
    }

    static func save(_ mode: PictureMode, for showPath: String) {
        UserDefaults.standard.set(mode.rawValue, forKey: "picture." + showPath)
    }
}

/// Posun zvuku voči obrazu (v sekundách), pamätá sa pre každú reláciu.
enum AudioSync {
    static func saved(for showPath: String) -> Double {
        UserDefaults.standard.double(forKey: "avsync." + showPath)
    }

    static func save(_ value: Double, for showPath: String) {
        UserDefaults.standard.set(value, forKey: "avsync." + showPath)
    }
}

final class VideoPlayerController: AVPlayerViewController {
    private let item: VideoItem
    private weak var library: Library?
    private var timeObserver: Any?
    private var lastSaved: Double = -10
    private var pictureMode: PictureMode = .original

    // Synchronizácia zvuku: pri posune ≠ 0 hrá obraz hlavný prehrávač (stlmený)
    // a zvuk druhý prehrávač, posunutý o audioOffset sekúnd (kladné = zvuk neskôr).
    private var streamURL: URL?
    private var streamHeaders: [String: String] = [:]
    private var audioOffset: Double = 0
    private var audioPlayer: AVPlayer?
    private var statusObservation: NSKeyValueObservation?
    private var jumpObserver: NSObjectProtocol?
    private var driftTimer: Timer?
    private var isHLS = false
    /// Posun zvuku je zabudovaný priamo v položke (MP4) – netreba druhý prehrávač.
    private var shiftedInComposition = false
    private var audioReadyObservation: NSKeyValueObservation?
    /// Spôsob prehrávania MP4; pri zlyhaní sa prejde na ďalší.
    private enum MP4Mode: Int { case hls, chunks, direct }
    private var mp4Mode = MP4Mode.hls
    private var server: HLSServer?
    private var byteSource: HTTPByteSource?
    private var lastPosition: Double = 0
    private var lastFailure: Date?
    private var loader: ChunkLoader?
    private var startAt: Double = 0
    private var itemStatusObservation: NSKeyValueObservation?
    private var bufferObserver: Any?
    private var audioGuard: AudioGuard?

    init(item: VideoItem, library: Library) {
        self.item = item
        self.library = library
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func load(url: URL, headers: [String: String], start: Double) {
        var allHeaders = headers
        allHeaders["User-Agent"] = Net.userAgent
        streamURL = url
        streamHeaders = allHeaders
        startAt = start
        isHLS = url.absoluteString.lowercased().contains(".m3u8")
        audioOffset = AudioSync.saved(for: item.showPath)
        pictureMode = PictureMode.saved(for: item.showPath)

        let player = AVPlayer()
        self.player = player
        applyPictureMode()
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 600),
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveProgress() }
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateLoader(); self?.resyncAudio() } }
        }
        bufferObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600),
                                                        queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLoader() }
        }
        jumpObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification,
                                                              object: nil, queue: .main) { [weak self] note in
            // len preskočenie času obrazu (nie vlastné preskočenie zvukového prehrávača – tým by vznikla slučka)
            let jumped = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, let jumped, jumped === self.player?.currentItem else { return }
                self.resyncAudio()
            }
        }
        Task { @MainActor in
            let playerItem = await self.makeItem(url: url)
            guard !self.closed else { return }
            player.replaceCurrentItem(with: playerItem)
            if start > 0 { _ = await player.seek(to: CMTime(seconds: start, preferredTimescale: 600)) }
            self.configureAudioSync()
            player.play()
            guard !self.closed, !self.item.path.hasPrefix("live:") else { return }
            let kind = self.isHLS ? "HLS" : (self.server != nil ? "MP4 ako HLS" : "MP4")
            PlaybackLog.add("Prehrávam \(kind) \(url.host ?? ""), posun \(Int(self.audioOffset * 1000)) ms, \(AudioGuard.outputs)")
            self.audioGuard = AudioGuard(player: player)
        }
    }

    private func updateLoader() {
        guard let player, let it = player.currentItem else { return }
        let now = it.currentTime().seconds
        if it.status == .readyToPlay, now.isFinite, now > 1 { lastPosition = now }
        guard let loader else { return }
        let d = it.duration.seconds
        loader.update(played: d > 0 ? it.currentTime().seconds / d : 0,
                      starving: !it.isPlaybackLikelyToKeepUp || player.timeControlStatus == .waitingToPlayAtSpecifiedRate)
    }

    /// Prehrávanie MP4 zlyhalo – pokračovať od rovnakého miesta. Ak to nie je prvá chyba za poslednú minútu
    /// (alebo sa video ani nespustilo), skúsi sa ďalší spôsob.
    private func itemFailed(_ reason: String) {
        PlaybackLog.add("Prehrávanie zlyhalo: \(reason)")
        guard !isHLS, !closed else { return }
        let repeated = lastFailure.map { Date().timeIntervalSince($0) < 60 } ?? false
        lastFailure = Date()
        if lastPosition < 1 || repeated {
            guard let next = MP4Mode(rawValue: mp4Mode.rawValue + 1) else { return }
            mp4Mode = next
        }
        Task { @MainActor in
            await self.reloadItem()
            self.player?.play()
        }
    }

    private func stopServer() {
        server?.stop()
        server = nil
        byteSource?.cancel()
        byteSource = nil
    }

    /// MP4 prebalené na HLS priamo v zariadení (posun zvuku je už v ňom).
    private func hlsItem(url: URL) async -> AVPlayerItem? {
        let log: @Sendable (String) -> Void = { line in Task { @MainActor in PlaybackLog.add(line) } }
        let source = HTTPByteSource(url: url, headers: streamHeaders, log: log)
        do {
            let remuxer = try await HLSRemuxer(source: source, audioOffset: audioOffset)
            guard !closed else { source.cancel(); return nil }
            let server = try HLSServer(remuxer: remuxer, log: log)
            stopServer()
            self.server = server
            byteSource = source
            return AVPlayerItem(url: server.url)
        } catch {
            source.cancel()
            PlaybackLog.add("Prerobiť MP4 na HLS sa nedá: \(error.localizedDescription)")
            return nil
        }
    }

    private var closed = false

    /// Vytvorí položku prehrávača. Pri posune zvuku a súbore MP4 sa zvuk posunie priamo v jednej položke
    /// (bez druhého sťahovania videa); pri HLS ostáva druhý prehrávač len pre zvuk.
    private func makeItem(url: URL) async -> AVPlayerItem {
        loader?.cancel()
        loader = nil
        stopServer()
        shiftedInComposition = false
        let playerItem: AVPlayerItem
        if !isHLS, mp4Mode == .hls, let converted = await hlsItem(url: url) {
            playerItem = converted
            shiftedInComposition = true
        } else {
            if mp4Mode == .hls { mp4Mode = .chunks }
            playerItem = await plainItem(url: url)
        }
        playerItem.externalMetadata = metadata()
        itemStatusObservation = playerItem.observe(\.status, options: [.new, .initial]) { [weak self] it, _ in
            guard it.status == .failed else { return }
            let reason = it.error?.localizedDescription ?? "?"
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.itemFailed(reason) } }
        }
        return playerItem
    }

    private func plainItem(url: URL) async -> AVPlayerItem {
        var asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": streamHeaders])
        if !isHLS, mp4Mode == .chunks {
            let l = ChunkLoader(url: url, headers: streamHeaders)
            if let a = l.makeAsset() { asset = a; loader = l }
        }
        if abs(audioOffset) >= 0.001, !isHLS, let shifted = await shiftedItem(asset: asset, offset: audioOffset) {
            shiftedInComposition = true
            return shifted
        }
        return AVPlayerItem(asset: asset)
    }

    /// Obraz a zvuk z toho istého súboru, zvuk časovo posunutý (kladné = zvuk neskôr).
    private func shiftedItem(asset: AVURLAsset, offset: Double) async -> AVPlayerItem? {
        do {
            let duration = try await asset.load(.duration)
            guard duration.isNumeric, duration.seconds > 2,
                  let video = try await asset.loadTracks(withMediaType: .video).first,
                  let audio = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
            let comp = AVMutableComposition()
            guard let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                  let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
            let off = CMTime(seconds: abs(offset), preferredTimescale: 600)
            try cv.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: video, at: .zero)
            cv.preferredTransform = try await video.load(.preferredTransform)
            if offset > 0 {
                try ca.insertTimeRange(CMTimeRange(start: .zero, duration: duration - off), of: audio, at: off)
            } else {
                try ca.insertTimeRange(CMTimeRange(start: off, duration: duration - off), of: audio, at: .zero)
            }
            return AVPlayerItem(asset: comp)
        } catch {
            return nil
        }
    }

    private func applyPictureMode() {
        videoGravity = pictureMode.gravity
        rebuildMenus()
    }

    private func rebuildMenus() {
        transportBarCustomMenuItems = [pictureMenu(), audioSyncMenu()]
    }

    // MARK: - Synchronizácia zvuku a obrazu

    private func configureAudioSync() {
        guard let player else { return }
        stopAudioPlayer()
        if abs(audioOffset) < 0.001 || shiftedInComposition {
            player.isMuted = false
            return
        }
        // HLS (alebo MP4 sa nepodarilo posunúť): druhý prehrávač len pre zvuk
        guard let url = streamURL else { return }
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": streamHeaders])
        let audioItem = AVPlayerItem(asset: asset)
        audioItem.preferredPeakBitRate = 1 // pri HLS stačí najnižšia kvalita – berieme z nej len zvuk
        let a = AVPlayer(playerItem: audioItem)
        a.automaticallyWaitsToMinimizeStalling = false
        audioPlayer = a
        audioReadyObservation = audioItem.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] it, _ in
            let ready = it.isPlaybackLikelyToKeepUp
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.audioBufferChanged(ready: ready) } }
        }
        driftTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkDrift() }
        }
        player.isMuted = true
        resyncAudio()
    }

    private func stopAudioPlayer() {
        driftTimer?.invalidate()
        driftTimer = nil
        audioReadyObservation = nil
        audioPlayer?.pause()
        audioPlayer = nil
    }

    /// Druhý prehrávač (zvuk) má opäť dáta – zosúladiť ho s obrazom. Obraz sa naňho nikdy nečaká.
    private func audioBufferChanged(ready: Bool) {
        if ready, player != nil, audioPlayer != nil { resyncAudio() }
    }

    /// Nastaví zvukový prehrávač na čas obrazu mínus posun a spustí ho v rovnakom okamihu.
    private func resyncAudio() {
        guard let player, let audio = audioPlayer else { return }
        let playing = player.timeControlStatus == .playing
        let lead = 0.25
        let videoNow = player.currentTime().seconds
        guard videoNow.isFinite else { return }
        if !playing {
            audio.pause()
            let t = max(0, videoNow - audioOffset)
            audio.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            return
        }
        let rate = player.rate > 0 ? player.rate : 1
        let target = videoNow + lead * Double(rate) - audioOffset
        if target < 0 {
            // zvuk má začať až neskôr, než je začiatok záznamu
            audio.pause()
            audio.seek(to: .zero)
            DispatchQueue.main.asyncAfter(deadline: .now() + (-target)) { [weak self] in
                MainActor.assumeIsolated { self?.resyncAudio() }
            }
            return
        }
        let host = CMTimeAdd(CMClockGetTime(CMClockGetHostTimeClock()), CMTime(seconds: lead, preferredTimescale: 1_000_000))
        audio.setRate(rate, time: CMTime(seconds: target, preferredTimescale: 600), atHostTime: host)
    }

    private var audioFailures = 0

    /// Kontrola každé 2 s. Zvuk nesmie nikdy ostať ticho: ak druhý prehrávač prestane hrať, po 3 kontrolách
    /// (6 s) sa vrátime k zvuku hlavného prehrávača (aj keď nie je presne zosúladený).
    private func checkDrift() {
        guard let player, let audio = audioPlayer, player.timeControlStatus == .playing else {
            audioFailures = 0
            return
        }
        if audio.timeControlStatus != .playing {
            audioFailures += 1
            if audioFailures >= 3 { fallbackToVideoAudio() } else { resyncAudio() }
            return
        }
        audioFailures = 0
        let expected = player.currentTime().seconds - audioOffset
        let actual = audio.currentTime().seconds
        guard expected.isFinite, actual.isFinite else { return }
        // tolerancia 0,3 s – prísnejšie zosúlaďovanie (60 ms) zvuk neustále prerušovalo
        if abs(actual - expected) > 0.3 { resyncAudio() }
    }

    /// Núdzový režim: zvuk z hlavného prehrávača (bez posunu), len aby nebolo ticho.
    private func fallbackToVideoAudio() {
        audioFailures = 0
        player?.isMuted = false
        stopAudioPlayer()
    }

    private func setAudioOffset(_ value: Double) {
        audioOffset = (value * 1000).rounded() / 1000
        AudioSync.save(audioOffset, for: item.showPath)
        rebuildMenus()
        if isHLS {
            if abs(audioOffset) < 0.001 || audioPlayer == nil { configureAudioSync() } else { resyncAudio() }
        } else {
            Task { @MainActor in await self.reloadItem() }
        }
    }

    /// Znovu vytvorí položku s novým posunom zvuku a pokračuje od rovnakého miesta.
    private func reloadItem() async {
        guard let player, let url = streamURL else { return }
        let wasPlaying = player.timeControlStatus != .paused
        var position = player.currentTime()
        if !position.isNumeric || position.seconds < 1 {
            position = CMTime(seconds: lastPosition > 1 ? lastPosition : startAt, preferredTimescale: 600)
        }
        player.pause()
        stopAudioPlayer()
        player.isMuted = false
        let newItem = await makeItem(url: url)
        player.replaceCurrentItem(with: newItem)
        _ = await player.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero)
        configureAudioSync()
        if wasPlaying { player.play() }
    }

    private func audioSyncMenu() -> UIMenu {
        let ms = Int((audioOffset * 1000).rounded())
        let current = ms == 0 ? tr("bez posunu") : (ms > 0 ? trf("zvuk neskôr o %d ms", ms) : trf("zvuk skôr o %d ms", -ms))
        let step: [UIMenuElement] = [
            UIAction(title: tr("Posunúť zvuk neskôr (+50 ms)"), subtitle: tr("keď zvuk predbieha obraz"),
                     image: UIImage(systemName: "plus.circle")) { [weak self] _ in
                guard let self else { return }
                self.setAudioOffset(self.audioOffset + 0.05)
            },
            UIAction(title: tr("Posunúť zvuk skôr (−50 ms)"), subtitle: tr("keď zvuk mešká za obrazom"),
                     image: UIImage(systemName: "minus.circle")) { [weak self] _ in
                guard let self else { return }
                self.setAudioOffset(self.audioOffset - 0.05)
            }
        ]
        let presets: [UIMenuElement] = [-1.0, -0.5, -0.3, -0.2, -0.1, 0, 0.1, 0.2, 0.3, 0.5, 1.0].map { v in
            let vms = Int((v * 1000).rounded())
            let title = vms == 0 ? tr("Bez posunu") : (vms > 0 ? trf("Zvuk neskôr o %d ms", vms) : trf("Zvuk skôr o %d ms", -vms))
            return UIAction(title: title, state: vms == ms ? .on : .off) { [weak self] _ in self?.setAudioOffset(v) }
        }
        return UIMenu(title: tr("Synchronizácia zvuku"), subtitle: current, image: UIImage(systemName: "timer"), children: [
            UIMenu(title: "", options: .displayInline, children: step),
            UIMenu(title: tr("Predvoľby"), image: UIImage(systemName: "list.bullet"), children: presets)
        ])
    }

    /// Menu „Obraz“ v lište prehrávača (potiahnutím nadol / tlačidlom v lište).
    private func pictureMenu() -> UIMenu {
        let actions = PictureMode.allCases.map { mode in
            UIAction(title: mode.title, image: UIImage(systemName: mode.icon),
                     state: mode == pictureMode ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.pictureMode = mode
                PictureMode.save(mode, for: self.item.showPath)
                self.applyPictureMode()
            }
        }
        return UIMenu(title: tr("Obraz"), subtitle: pictureMode.title, image: UIImage(systemName: "aspectratio"),
                      options: .singleSelection, children: actions)
    }

    private func saveProgress(force: Bool = false) {
        guard let current = player?.currentItem else { return }
        let pos = current.currentTime().seconds
        let dur = current.duration.seconds
        guard pos.isFinite, force || abs(pos - lastSaved) >= 4 else { return }
        lastSaved = pos
        library?.record(item, position: pos, duration: dur)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed {
            closed = true
            if let bufferObserver { player?.removeTimeObserver(bufferObserver) }
            bufferObserver = nil
            itemStatusObservation = nil
            loader?.cancel()
            loader = nil
            stopServer()
            audioGuard?.stop()
            audioGuard = nil
            saveProgress(force: true)
            library?.refreshTopShelf()
            player?.pause()
            if let timeObserver { player?.removeTimeObserver(timeObserver) }
            timeObserver = nil
            statusObservation = nil
            if let jumpObserver { NotificationCenter.default.removeObserver(jumpObserver) }
            jumpObserver = nil
            stopAudioPlayer()
        }
    }

    private func metadata() -> [AVMetadataItem] {
        func meta(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let m = AVMutableMetadataItem()
            m.identifier = id
            m.value = value as NSString
            m.extendedLanguageTag = "und"
            return m.copy() as! AVMetadataItem
        }
        let show = item.showTitle.isEmpty ? "TV-archív" : item.showTitle
        return [
            meta(.commonIdentifierTitle, item.title),
            meta(.iTunesMetadataTrackSubTitle, show),
            meta(.commonIdentifierDescription, [show, item.source.name].filter { !$0.isEmpty }.joined(separator: " · "))
        ]
    }
}

enum PlayerPresenter {
    @MainActor
    static func present(item: VideoItem, url: URL, headers: [String: String], start: Double, library: Library) {
        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow })
            .first?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        let vc = VideoPlayerController(item: item, library: library)
        vc.modalPresentationStyle = .fullScreen
        top.present(vc, animated: true) {
            vc.load(url: url, headers: headers, start: start)
        }
    }
}
