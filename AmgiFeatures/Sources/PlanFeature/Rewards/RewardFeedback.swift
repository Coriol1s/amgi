//
//  RewardFeedback.swift
//  PlanFeature
//
//  What a completion sounds and feels like. Sounds play as system sounds, so
//  they follow the silent switch and mix with the focus noise or a lecture
//  without touching the app's audio session.
//

import AppCore
import AudioToolbox
import CoreHaptics
import Foundation

@MainActor
final class RewardFeedback {
    /// False on iPad, which has no haptic motor.
    let supportsVibration = CHHapticEngine.capabilitiesForHardware().supportsHaptics

    private var engine: CHHapticEngine?
    private var soundIDs: [String: SystemSoundID] = [:]

    func play(_ sound: RewardSound, settings: RewardSettings) {
        guard settings.isOn else { return }
        let strong = settings.strength == .strong
        if settings.sound { playSound(sound, strong: strong) }
        if settings.vibration { vibrate(beats(for: sound, strong: strong)) }
    }

    // MARK: Sound

    private func playSound(_ sound: RewardSound, strong: Bool) {
        let name = "vitals-reward-\(sound.name)-\(strong ? "strong" : "subtle")-1"
        if let id = soundIDs[name] {
            AudioServicesPlaySystemSound(id)
            return
        }
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let url = folder.appendingPathComponent(name + ".wav")
        if !FileManager.default.fileExists(atPath: url.path) {
            guard (try? sound.wav(gain: strong ? 0.55 : 0.22).write(to: url, options: .atomic)) != nil else { return }
        }
        var id: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(url as CFURL, &id) == kAudioServicesNoError else { return }
        soundIDs[name] = id
        AudioServicesPlaySystemSound(id)
    }

    // MARK: Vibration

    private struct Beat {
        var time: TimeInterval
        var intensity: Float
        var sharpness: Float = 0.35
    }

    /// Everything is built from one "lub-dub": a hard tap and a softer one 130 ms later.
    private func beats(for sound: RewardSound, strong: Bool) -> [Beat] {
        func lubDub(at time: TimeInterval, _ intensity: Float) -> [Beat] {
            [Beat(time: time, intensity: intensity, sharpness: 0.45), Beat(time: time + 0.13, intensity: intensity * 0.65)]
        }
        guard strong else { return [Beat(time: 0, intensity: 0.5)] }
        switch sound {
        case .tick: return lubDub(at: 0, 1)
        case .timer: return [Beat(time: 0, intensity: 0.6), Beat(time: 0.1, intensity: 0.8)] + lubDub(at: 0.22, 1)
        case .chapter: return lubDub(at: 0, 0.8) + lubDub(at: 0.42, 1)
        case .finale: return lubDub(at: 0, 0.7) + lubDub(at: 0.42, 0.85) + lubDub(at: 0.84, 1)
        }
    }

    private func vibrate(_ beats: [Beat]) {
        guard supportsVibration else { return }
        // The system stops the engine whenever the app leaves the foreground; a fresh one
        // covers the case where the old one won't start again.
        for _ in 0..<2 {
            do {
                let engine = try self.engine ?? makeEngine()
                self.engine = engine
                try engine.start()
                let events = beats.map { beat in
                    CHHapticEvent(
                        eventType: .hapticTransient,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: beat.intensity),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: beat.sharpness),
                        ],
                        relativeTime: beat.time
                    )
                }
                let player = try engine.makePlayer(with: CHHapticPattern(events: events, parameters: []))
                try player.start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                engine = nil
            }
        }
    }

    private func makeEngine() throws -> CHHapticEngine {
        let engine = try CHHapticEngine()
        engine.playsHapticsOnly = true
        engine.isAutoShutdownEnabled = true
        return engine
    }
}
