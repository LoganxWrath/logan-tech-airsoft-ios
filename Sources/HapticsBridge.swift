import AudioToolbox
import CoreHaptics
import Foundation
import UIKit

final class HapticsBridge {
    static let shared = HapticsBridge()

    private var engine: CHHapticEngine?
    private let supportsHaptics: Bool

    private init() {
        supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        if supportsHaptics {
            prepareEngine()
        }
    }

    private func prepareEngine() {
        do {
            let eng = try CHHapticEngine()
            eng.isAutoShutdownEnabled = true
            eng.resetHandler = { [weak self] in
                try? self?.engine?.start()
            }
            self.engine = eng
        } catch {
            self.engine = nil
        }
    }

    /// Plays an Android/W3C vibration pattern `[vibrateMs, pauseMs, vibrateMs, ...]` using Core Haptics.
    func vibrate(patternMs: [Int]) {
        let cleaned = patternMs.map { max(0, min($0, 3000)) }
        guard !cleaned.isEmpty else { return }

        // Short single tap (e.g. button feedback 25 ms): crisp UIImpactFeedbackGenerator
        if cleaned.count == 1 && cleaned[0] <= 45 {
            DispatchQueue.main.async {
                let gen = UIImpactFeedbackGenerator(style: .medium)
                gen.impactOccurred()
            }
            return
        }

        guard supportsHaptics else {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
            return
        }

        if engine == nil {
            prepareEngine()
        }

        var events: [CHHapticEvent] = []
        var cursorSec: TimeInterval = 0.0

        for (index, durationMs) in cleaned.enumerated() {
            let durSec = Double(durationMs) / 1000.0
            if index % 2 == 0 && durationMs > 0 {
                let intensity = CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0)
                let sharpness = CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.75)
                if durationMs <= 50 {
                    events.append(
                        CHHapticEvent(
                            eventType: .hapticTransient,
                            parameters: [intensity, sharpness],
                            relativeTime: cursorSec
                        )
                    )
                } else {
                    events.append(
                        CHHapticEvent(
                            eventType: .hapticContinuous,
                            parameters: [intensity, sharpness],
                            relativeTime: cursorSec,
                            duration: durSec
                        )
                    )
                }
            }
            cursorSec += durSec
        }

        guard !events.isEmpty else { return }

        do {
            try engine?.start()
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine?.makePlayer(with: pattern)
            try player?.start(atTime: CHHapticTimeImmediate)
        } catch {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
    }
}
