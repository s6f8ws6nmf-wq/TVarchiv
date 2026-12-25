import AVFoundation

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

/// Iba zapisuje problémy do diagnostiky, do prehrávania NIKDY nezasahuje.
/// (Meranie odberu vzoriek sa pri AirPlay nedá použiť: zvuk sa odoberá vo veľkých dávkach dopredu,
/// takže pravidelne hlásilo výpadok, ktorý nebol.)
@MainActor
final class AudioGuard {
    private weak var player: AVPlayer?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var waitingSince: TimeInterval?
    private var waitingReason = ""

    init(player: AVPlayer) {
        self.player = player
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
    }
}

private extension AVAudioSessionPortDescription {
    func sampleRate() -> String { "\(Int(AVAudioSession.sharedInstance().sampleRate)) Hz" }
}
