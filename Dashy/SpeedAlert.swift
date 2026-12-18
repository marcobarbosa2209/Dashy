import AVFoundation
import UIKit

/// Over-the-limit alert: a short generated chime plus a haptic.
/// Fires after 2 s over the limit, at most once every 30 s on the same road. Pro only.
final class SpeedAlert {
    private var overSince: Date?
    private var lastAlert = Date.distantPast
    private var lastAlertLimit: Int?
    private var player: AVAudioPlayer?

    /// Call from the main thread with each new GPS speed (km/h) and the current road limit.
    func update(kmh: Double?, limit: Int?, now: Date = Date()) {
        let s = AppSettings.shared
        guard s.speedAlert, Entitlements.isProNow, s.speedLimitsEnabled, let kmh, let limit else { overSince = nil; return }
        // Same +2 km/h slack as the red HUD state, plus the chosen tolerance.
        // The tolerance is chosen in the displayed unit (km/h or mph).
        let tolerance = Double(s.alertTolerance.rawValue) * SpeedUnit.current.kmhPerUnit
        guard kmh > Double(limit) + tolerance + 2 else { overSince = nil; return }
        if overSince == nil { overSince = now }
        guard now.timeIntervalSince(overSince!) >= 2 else { return }
        let sameRoad = lastAlertLimit == limit
        guard !sameRoad || now.timeIntervalSince(lastAlert) >= 30 else { return }
        lastAlert = now
        lastAlertLimit = limit
        fire()
    }

    func reset() { overSince = nil; lastAlert = .distantPast; lastAlertLimit = nil }

    private func fire() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        do {
            // Plays on the existing session. Ambient / playback+mixWithOthers / call mode all mix with music.
            let p = try AVAudioPlayer(data: Self.chimeWAV)
            p.volume = 0.7
            p.prepareToPlay()
            p.play()
            player = p
        } catch { /* haptic only */ }
    }

    /// Two soft rising tones (E5 then A5) with a gentle decay, 16-bit mono WAV built in memory.
    static let chimeWAV: Data = {
        let rate = 44100.0
        func tone(_ freq: Double, _ dur: Double) -> [Int16] {
            let n = Int(rate * dur)
            return (0..<n).map { i in
                let t = Double(i) / rate
                let attack = min(1, t / 0.012)
                let decay = exp(-t * 7)
                let v = (sin(2 * .pi * freq * t) + 0.25 * sin(2 * .pi * freq * 2 * t)) / 1.25
                return Int16(max(-1, min(1, v * attack * decay * 0.5)) * Double(Int16.max))
            }
        }
        let gap = [Int16](repeating: 0, count: Int(rate * 0.03))
        let samples = tone(659.25, 0.28) + gap + tone(880, 0.4)
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let dataBytes = UInt32(samples.count * 2)
        d.append("RIFF".data(using: .ascii)!); u32(36 + dataBytes)
        d.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate) * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(dataBytes)
        for s in samples { u16(UInt16(bitPattern: s)) }
        return d
    }()
}
