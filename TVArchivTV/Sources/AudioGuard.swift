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
                        while i < n { if abs(d[i]) > 0.00001 { hasSound = true; break }; i += 8 }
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

/// Stráži zvuk: pri tichu hneď urobí krátku pauzu a play; navyše to robí preventívne v nastavenom intervale.
@MainActor
final class AudioGuard {
    static let intervalKey = "audio.refreshMinutes"
    /// Interval preventívnej obnovy v minútach (0 = vypnuté), predvolene 2.
    static var minutes: Int {
        get { UserDefaults.standard.object(forKey: intervalKey) as? Int ?? 2 }
        set { UserDefaults.standard.set(newValue, forKey: intervalKey) }
    }

    private weak var player: AVPlayer?
    private let meter: AudioMeter
    /// Zvuk z druhého prehrávača (posun pri HLS) má vlastnú kontrolu – strážca vtedy nezasahuje.
    private let isBusy: () -> Bool
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var playingSince: TimeInterval?
    private var lastRefresh = ProcessInfo.processInfo.systemUptime
    private var refreshing = false
    private var failures = 0

    init(player: AVPlayer, meter: AudioMeter, isBusy: @escaping () -> Bool) {
        self.player = player
        self.meter = meter
        self.isBusy = isBusy
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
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
        guard let player, !refreshing, !isBusy() else { playingSince = nil; return }
        let now = ProcessInfo.processInfo.systemUptime
        guard player.timeControlStatus == .playing else { playingSince = nil; return }
        guard let since = playingSince else { playingSince = now; return }

        let last = meter.last
        if last.callback > 0, now - since > 5 {
            let noFlow = now - last.callback, noSound = now - max(last.sound, since)
            if noFlow > 2.5 || noSound > 4 {
                // po 3 neúspešných pokusoch minútu počkať (v zázname môže byť naozaj ticho)
                if failures >= 3 {
                    if now - lastRefresh > 60 { failures = 0 }
                    return
                }
                failures += 1
                refresh(noFlow > 2.5 ? "Zvuk prestal tiecť – obnovujem" : "Zvuk je ticho – obnovujem")
                return
            }
            failures = 0
        }
        let m = AudioGuard.minutes
        if m > 0, now - lastRefresh >= Double(m) * 60 { refresh(nil) }
    }

    /// Krátka pauza a play (0,1 s) – to isté, čo pomáha ručne na ovládači.
    func refresh(_ reason: String?) {
        guard let player, player.timeControlStatus == .playing, !refreshing else { return }
        if let reason {
            PlaybackLog.add("\(reason) (čas videa \(Int(player.currentTime().seconds) / 60) min, \(AudioGuard.outputs))")
        }
        refreshing = true
        lastRefresh = ProcessInfo.processInfo.systemUptime
        let rate = player.rate
        player.pause()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            MainActor.assumeIsolated {
                self?.player?.rate = rate
                self?.refreshing = false
                self?.playingSince = nil
            }
        }
    }
}

private extension AVAudioSessionPortDescription {
    func sampleRate() -> String { "\(Int(AVAudioSession.sharedInstance().sampleRate)) Hz" }
}
