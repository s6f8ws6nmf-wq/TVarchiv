import AVFoundation
import MediaToolbox

/// Záznam udalostí prehrávania (Nastavenia → Diagnostika prehrávania). Ostáva len v zariadení.
@MainActor
enum PlaybackLog {
    private static let key = "playback.log.v1"
    static var lines: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func add(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "d.M. HH:mm:ss"
        var l = lines
        l.insert(f.string(from: Date()) + "  " + text, at: 0)
        UserDefaults.standard.set(Array(l.prefix(40)), forKey: key)
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

/// Meria, či zvuk naozaj tečie: zvuková jednotka cez ňu berie vzorky, my si len zapíšeme kedy a či neboli nulové.
/// Funguje pri súboroch MP4 (pri HLS to systém neumožňuje).
final class AudioMeter {
    private let lock = NSLock()
    private var callback: TimeInterval = 0
    private var sound: TimeInterval = 0
    fileprivate var isFloat = false

    /// Čas posledného odberu vzoriek a posledného nenulového zvuku (0 = ešte nebol).
    var last: (callback: TimeInterval, sound: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        return (callback, sound)
    }

    fileprivate func note(hasSound: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        callback = now
        if hasSound { sound = now }
    }

    /// Pripojí merač k zvukovej stope položky.
    func attach(to item: AVPlayerItem) async {
        guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first,
              let tap = makeTap(MTAudioProcessingTapCreate) else { return }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = AudioMeter.unwrap(tap)
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        item.audioMix = mix
    }

    // Typ výsledku sa medzi verziami SDK líši (Unmanaged<…> alebo priamo …), preto generika.
    private static func unwrap(_ t: Unmanaged<MTAudioProcessingTap>) -> MTAudioProcessingTap { t.takeRetainedValue() }
    private static func unwrap(_ t: MTAudioProcessingTap) -> MTAudioProcessingTap { t }

    private func makeTap<T>(_ create: (CFAllocator?, UnsafePointer<MTAudioProcessingTapCallbacks>,
                                       MTAudioProcessingTapCreationFlags, UnsafeMutablePointer<T?>) -> OSStatus) -> T? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(self).toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { tap in
                Unmanaged<AudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let m = Unmanaged<AudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                m.isFloat = format.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.pointee.mBitsPerChannel == 32
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
                let m = Unmanaged<AudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                var hasSound = !m.isFloat   // neznámy formát: ticho nevieme posúdiť
                if m.isFloat {
                    for b in UnsafeMutableAudioBufferListPointer(buffers) {
                        guard let d = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                        let n = Int(b.mDataByteSize) / 4
                        var i = 0
                        while i < n {
                            if abs(d[i]) > 0.00001 { hasSound = true; break }
                            i += 8
                        }
                        if hasSound { break }
                    }
                }
                m.note(hasSound: hasSound)
            })
        var tap: T?
        let status = create(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        return status == noErr ? tap : nil
    }
}

/// Sleduje prehrávanie a zapisuje problémy do diagnostiky. Obraz NIKDY nezastavuje: automatická pauza a play
/// nútila prehrávač znova čakať na zásobu, čo robilo dlhé prestávky.
/// Ak zvuk preukázateľne stojí, vypne a zapne sa len zvuková stopa.
@MainActor
final class AudioGuard {
    private weak var player: AVPlayer?
    private let meter: AudioMeter
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var playingSince: TimeInterval?
    private var waitingSince: TimeInterval?
    private var waitingReason = ""
    private var lastRestart: TimeInterval = 0

    init(player: AVPlayer, meter: AudioMeter) {
        self.player = player
        self.meter = meter
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        observe(.AVPlayerItemPlaybackStalled) { _ in "Prerušenie streamu (stall)" }
        observe(.AVPlayerItemNewErrorLogEntry) { n in
            let e = (n.object as? AVPlayerItem)?.errorLog()?.events.last
            return "Chyba streamu \(e?.errorStatusCode ?? 0) \(e?.errorComment ?? "")"
        }
        observe(AVAudioSession.routeChangeNotification) { n in
            let r = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            return "Zmena zvukového výstupu (dôvod \(r)): \(AudioGuard.outputs)"
        }
        observe(AVAudioSession.interruptionNotification) { n in
            let t = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            return t == 1 ? "Systém prerušil zvuk" : "Systém uvoľnil zvuk"
        }
        observe(AVAudioSession.mediaServicesWereResetNotification) { _ in "Reštart zvukového systému" }
    }

    static var outputs: String {
        AVAudioSession.sharedInstance().currentRoute.outputs
            .map { "\($0.portType.rawValue) \($0.sampleRate())" }.joined(separator: ", ")
    }

    private func observe(_ name: Notification.Name, _ text: @escaping (Notification) -> String) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { n in
            let line = text(n)
            MainActor.assumeIsolated { PlaybackLog.add(line) }
        })
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }

    private func tick() {
        guard let player else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // ako dlho a prečo obraz čakal
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            if waitingSince == nil {
                waitingSince = now
                waitingReason = player.reasonForWaitingToPlay?.rawValue ?? "?"
            }
        } else if let w = waitingSince {
            waitingSince = nil
            if now - w > 0.7 { PlaybackLog.add(String(format: "Obraz čakal %.1f s (%@)", now - w, waitingReason)) }
        }
        guard player.timeControlStatus == .playing else { playingSince = nil; return }
        guard let since = playingSince else { playingSince = now; return }
        // zvuková jednotka odoberá vzorky aj v dávkach dopredu, preto až po 10 s bez odberu
        let last = meter.last
        if last.callback > 0, now - since > 15, now - last.callback > 10, now - lastRestart > 60 {
            lastRestart = now
            PlaybackLog.add("Zvuk prestal tiecť – zapínam zvukovú stopu znova (\(AudioGuard.outputs))")
            restartAudioTrack()
        }
    }

    private func restartAudioTrack() {
        let tracks = player?.currentItem?.tracks.filter { $0.assetTrack?.mediaType == .audio } ?? []
        tracks.forEach { $0.isEnabled = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { tracks.forEach { $0.isEnabled = true } }
    }
}

private extension AVAudioSessionPortDescription {
    func sampleRate() -> String { "\(Int(AVAudioSession.sharedInstance().sampleRate)) Hz" }
}
