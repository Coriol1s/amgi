//
//  FocusAudioEngine.swift
//  PlanFeature
//
//  On-device stereo Brownian (-6 dB/oct) noise generator ("Academic Brown"
//  style) and soft completion chime for the focus timer. Uses pure safe
//  Swift PCM WAV synthesis with AVAudioPlayer so it mixes cleanly in the
//  background for QBank/Flashcards and requires zero external audio files.
//

import AppCore
import AVFoundation
import Darwin
import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

enum BrownNoiseTone: String, CaseIterable, Identifiable {
    case deep
    case classic
    case warm

    var id: String { rawValue }

    var title: String {
        switch self {
        case .deep: "Deep"
        case .classic: "Academic"
        case .warm: "Warm"
        }
    }

    var cutoffHz: Double {
        switch self {
        case .deep: 260
        case .classic: 420
        case .warm: 720
        }
    }
}

@Observable
@MainActor
final class FocusAudioPlayer {
    static let shared = FocusAudioPlayer()

    var isPlaying = false
    var tone: BrownNoiseTone {
        didSet {
            UserDefaults.standard.set(tone.rawValue, forKey: Keys.tone)
            if isPlaying {
                restartAmbient()
            }
        }
    }
    var volume: Float {
        didSet {
            let clamped = max(0, min(1, volume))
            if clamped != volume { volume = clamped; return }
            UserDefaults.standard.set(clamped, forKey: Keys.volume)
            ambientPlayer?.volume = clamped
        }
    }
    var chimeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(chimeEnabled, forKey: Keys.chimeEnabled)
        }
    }

    @ObservationIgnored private var ambientPlayer: AVAudioPlayer?
    @ObservationIgnored private var chimePlayer: AVAudioPlayer?
    @ObservationIgnored private var breakAlarmPlayer: AVAudioPlayer?
    @ObservationIgnored private var breakAlarmRepeatTask: Task<Void, Never>?
    @ObservationIgnored private var wavCache: [BrownNoiseTone: Data] = [:]
    @ObservationIgnored private var cachedChimeWAV: Data?
    @ObservationIgnored private var cachedWarmBreakChimeWAV: Data?
    @ObservationIgnored private var cachedPersistentAlarmWAV: Data?

    private enum Keys {
        static let tone = "vitals.focus.brownNoise.tone"
        static let volume = "vitals.focus.brownNoise.volume"
        static let chimeEnabled = "vitals.focus.chime.enabled"
    }

    private init() {
        let d = UserDefaults.standard
        if let rawTone = d.string(forKey: Keys.tone), let parsed = BrownNoiseTone(rawValue: rawTone) {
            self.tone = parsed
        } else {
            self.tone = .classic
        }
        if d.object(forKey: Keys.volume) != nil {
            self.volume = max(0, min(1, d.float(forKey: Keys.volume)))
        } else {
            self.volume = 0.55
        }
        if d.object(forKey: Keys.chimeEnabled) != nil {
            self.chimeEnabled = d.bool(forKey: Keys.chimeEnabled)
        } else {
            self.chimeEnabled = true
        }
    }

    func toggle() {
        if isPlaying { stop() } else { start() }
    }

    func start() {
        configureSession()
        do {
            let data = wavData(for: tone)
            let player = try AVAudioPlayer(data: data)
            player.numberOfLoops = -1
            player.volume = 0.01
            player.prepareToPlay()
            player.play()
            player.setVolume(volume, fadeDuration: 0.35)
            ambientPlayer = player
            isPlaying = true
            FocusAudioState.isAmbientPlaying = true
        } catch {
            isPlaying = false
            FocusAudioState.isAmbientPlaying = false
        }
    }

    func stop() {
        ambientPlayer?.stop()
        ambientPlayer = nil
        isPlaying = false
        FocusAudioState.isAmbientPlaying = false
        deactivateSessionIfIdle()
    }

    /// Pauses ambient sound automatically before launching a Marrow video so it
    /// doesn't talk over the lecture, while leaving QBank/Flashcards uninterrupted.
    func pauseForVideo() {
        guard isPlaying else { return }
        stop()
    }

    func playChime() {
        guard chimeEnabled else { return }
        configureSession()
        do {
            let data = chimeData()
            let player = try AVAudioPlayer(data: data)
            player.volume = max(0.35, volume)
            player.prepareToPlay()
            player.play()
            chimePlayer = player
        } catch {
            // Chime is non-fatal if audio hardware is unavailable.
        }
    }

    package func startBreakAlarm(style: BreakAlarmSoundStyle) {
        stopBreakAlarm()
        switch style {
        case .hapticsOnly:
            triggerBreakHaptic()
            breakAlarmRepeatTask = Task { @MainActor [weak self] in
                for _ in 0..<10 {
                    try? await Task.sleep(for: .seconds(3.0))
                    guard !Task.isCancelled, let self else { break }
                    self.triggerBreakHaptic()
                }
            }
        case .warmChime:
            configureSession()
            playBreakWAV(warmBreakChimeData(), volume: 0.72, loops: 0)
            triggerBreakHaptic()
            breakAlarmRepeatTask = Task { @MainActor [weak self] in
                for _ in 0..<13 {
                    try? await Task.sleep(for: .seconds(4.5))
                    guard !Task.isCancelled, let self else { break }
                    self.configureSession()
                    self.playBreakWAV(self.warmBreakChimeData(), volume: 0.72, loops: 0)
                    self.triggerBreakHaptic()
                }
                self?.deactivateSessionIfIdle()
            }
        case .persistentAlarm:
            configureSession()
            playBreakWAV(persistentAlarmData(), volume: 0.85, loops: -1)
            triggerBreakHaptic()
            breakAlarmRepeatTask = Task { @MainActor [weak self] in
                for _ in 0..<30 {
                    try? await Task.sleep(for: .seconds(2.0))
                    guard !Task.isCancelled, let self else { break }
                    self.triggerBreakHaptic()
                }
            }
        }
    }

    package func stopBreakAlarm() {
        breakAlarmRepeatTask?.cancel()
        breakAlarmRepeatTask = nil
        breakAlarmPlayer?.stop()
        breakAlarmPlayer = nil
        deactivateSessionIfIdle()
    }

    private func playBreakWAV(_ data: Data, volume: Float, loops: Int) {
        do {
            let player = try AVAudioPlayer(data: data)
            player.numberOfLoops = loops
            player.volume = volume
            player.prepareToPlay()
            player.play()
            breakAlarmPlayer = player
        } catch {
            // Non-fatal when audio hardware is unavailable (e.g., simulator/CI).
        }
    }

    private func triggerBreakHaptic() {
        #if canImport(UIKit) && !os(watchOS)
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.success)
        #endif
    }

    private func restartAmbient() {
        ambientPlayer?.stop()
        ambientPlayer = nil
        start()
    }

    private func configureSession() {
        #if canImport(UIKit)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true, options: [])
        #endif
    }

    private func deactivateSessionIfIdle() {
        #if canImport(UIKit)
        if !isPlaying,
           chimePlayer?.isPlaying != true,
           breakAlarmPlayer?.isPlaying != true,
           breakAlarmRepeatTask == nil {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
        #endif
    }

    private func wavData(for tone: BrownNoiseTone) -> Data {
        if let cached = wavCache[tone] { return cached }
        let built = Self.synthesizeBrownNoiseWAV(tone: tone)
        wavCache[tone] = built
        return built
    }

    private func chimeData() -> Data {
        if let cachedChimeWAV { return cachedChimeWAV }
        let built = Self.synthesizeChimeWAV()
        cachedChimeWAV = built
        return built
    }

    private func warmBreakChimeData() -> Data {
        if let cachedWarmBreakChimeWAV { return cachedWarmBreakChimeWAV }
        let built = Self.synthesizeWarmBreakChimeWAV()
        cachedWarmBreakChimeWAV = built
        return built
    }

    private func persistentAlarmData() -> Data {
        if let cachedPersistentAlarmWAV { return cachedPersistentAlarmWAV }
        let built = Self.synthesizePersistentAlarmWAV()
        cachedPersistentAlarmWAV = built
        return built
    }

    // MARK: - Pure Swift PCM Synthesis (no unsafe pointers)

    nonisolated static func synthesizeBrownNoiseWAV(tone: BrownNoiseTone) -> Data {
        let sampleRate = 24_000.0
        let loopFrames = 24_000 * 16
        let fadeFrames = 24_000 * 2
        let warmupFrames = 8_000
        let totalGen = warmupFrames + loopFrames + fadeFrames

        // Filter coefficients at 24 kHz.
        let leak = 0.996
        let rcHP = 1.0 / (2.0 * Double.pi * 28.0)
        let dt = 1.0 / sampleRate
        let hpAlpha = rcHP / (rcHP + dt)

        let rcLP = 1.0 / (2.0 * Double.pi * tone.cutoffHz)
        let lpAlpha = dt / (rcLP + dt)

        var brownL = 0.0
        var brownR = 0.0
        var hpInL = 0.0, hpOutL = 0.0
        var hpInR = 0.0, hpOutR = 0.0
        var lp1L = 0.0, lp2L = 0.0
        var lp1R = 0.0, lp2R = 0.0

        var rng = SplitMix64(seed: 0x5649_5441_4C53_0001 ^ UInt64(tone.cutoffHz))

        var bufL = [Double](repeating: 0, count: loopFrames + fadeFrames)
        var bufR = [Double](repeating: 0, count: loopFrames + fadeFrames)

        for i in 0..<totalGen {
            let whiteShared = rng.triangular()
            let whiteL = rng.triangular() * 0.85 + whiteShared * 0.15
            let whiteR = rng.triangular() * 0.85 + whiteShared * 0.15

            brownL = brownL * leak + whiteL * 0.045
            brownR = brownR * leak + whiteR * 0.045

            // High-pass ~28 Hz to strip DC wander.
            let hpL = hpAlpha * (hpOutL + brownL - hpInL)
            hpInL = brownL; hpOutL = hpL
            let hpR = hpAlpha * (hpOutR + brownR - hpInR)
            hpInR = brownR; hpOutR = hpR

            // 2-pole warm low-pass for smooth "Academic Brown" rolloff.
            lp1L += lpAlpha * (hpL - lp1L)
            lp2L += lpAlpha * (lp1L - lp2L)
            lp1R += lpAlpha * (hpR - lp1R)
            lp2R += lpAlpha * (lp1R - lp2R)

            if i >= warmupFrames {
                let idx = i - warmupFrames
                bufL[idx] = lp2L
                bufR[idx] = lp2R
            }
        }

        // Equal-power crossfade the trailing 2 s into the opening 2 s for zero loop seam.
        for i in 0..<fadeFrames {
            let t = Double(i) / Double(fadeFrames)
            let tailWeight = cos(t * Double.pi * 0.5)
            let headWeight = sin(t * Double.pi * 0.5)
            bufL[i] = bufL[i] * headWeight + bufL[loopFrames + i] * tailWeight
            bufR[i] = bufR[i] * headWeight + bufR[loopFrames + i] * tailWeight
        }

        // RMS normalize to comfortable rich level (~0.18 RMS) with soft limiting.
        var sumSq = 0.0
        for i in 0..<loopFrames {
            sumSq += bufL[i] * bufL[i] + bufR[i] * bufR[i]
        }
        let rms = sqrt(sumSq / Double(loopFrames * 2))
        let gain = rms > 1e-6 ? 0.18 / rms : 1.0

        var samples = [Int16](repeating: 0, count: loopFrames * 2)
        for i in 0..<loopFrames {
            samples[i * 2] = quantizeSample(tanh(bufL[i] * gain))
            samples[i * 2 + 1] = quantizeSample(tanh(bufR[i] * gain))
        }
        return encodeStereoWAV(samples: samples, sampleRate: UInt32(sampleRate))
    }

    nonisolated static func synthesizeChimeWAV() -> Data {
        let sampleRate = 24_000.0
        let duration = 1.4
        let frames = Int(sampleRate * duration)
        var samples = [Int16](repeating: 0, count: frames * 2)

        for i in 0..<frames {
            let t = Double(i) / sampleRate
            // Two soft bell tones (C5 then G5).
            let env1 = min(1.0, t / 0.015) * exp(-t * 3.2)
            let n1 = (sin(2 * .pi * 523.25 * t) * 0.72 + sin(2 * .pi * 1046.5 * t) * 0.18) * env1

            let t2 = max(0, t - 0.18)
            let env2 = t >= 0.18 ? (min(1.0, t2 / 0.015) * exp(-t2 * 3.0)) : 0.0
            let n2 = (sin(2 * .pi * 783.99 * t2) * 0.72 + sin(2 * .pi * 1567.98 * t2) * 0.16) * env2

            let val = quantizeSample((n1 + n2) * 0.38)
            samples[i * 2] = val
            samples[i * 2 + 1] = val
        }
        return encodeStereoWAV(samples: samples, sampleRate: UInt32(sampleRate))
    }

    nonisolated static func synthesizeWarmBreakChimeWAV() -> Data {
        let sampleRate = 24_000.0
        let duration = 2.6
        let frames = Int(sampleRate * duration)
        var samples = [Int16](repeating: 0, count: frames * 2)
        // Warm C-major triad shimmer: C5 -> E5 -> G5 -> C6
        let notes: [(freq: Double, onset: Double, decay: Double, amp: Double)] = [
            (523.25, 0.00, 2.2, 0.34),
            (659.25, 0.20, 2.1, 0.30),
            (783.99, 0.40, 2.0, 0.28),
            (1046.50, 0.64, 1.7, 0.22),
        ]

        for i in 0..<frames {
            let t = Double(i) / sampleRate
            var mix = 0.0
            for note in notes where t >= note.onset {
                let dt = t - note.onset
                let env = min(1.0, dt / 0.020) * exp(-dt * note.decay)
                let fundamental = sin(2 * .pi * note.freq * dt) * 0.78
                let overtone = sin(2 * .pi * note.freq * 2.0 * dt) * 0.14
                mix += (fundamental + overtone) * env * note.amp
            }
            let val = quantizeSample(mix * 0.85)
            samples[i * 2] = val
            samples[i * 2 + 1] = val
        }
        return encodeStereoWAV(samples: samples, sampleRate: UInt32(sampleRate))
    }

    nonisolated static func synthesizePersistentAlarmWAV() -> Data {
        let sampleRate = 24_000.0
        let duration = 2.0
        let frames = Int(sampleRate * duration)
        var samples = [Int16](repeating: 0, count: frames * 2)
        // Clear ascending bell pulse (E5 -> A5 -> C6), designed for seamless loop
        let notes: [(freq: Double, onset: Double)] = [
            (659.25, 0.00),
            (880.00, 0.24),
            (1046.50, 0.48),
            (880.00, 1.00),
            (1046.50, 1.24),
        ]

        for i in 0..<frames {
            let t = Double(i) / sampleRate
            var mix = 0.0
            for note in notes where t >= note.onset {
                let dt = t - note.onset
                guard dt < 0.45 else { continue }
                let env = min(1.0, dt / 0.012) * exp(-dt * 5.2)
                let tone = sin(2 * .pi * note.freq * dt) * 0.74
                    + sin(2 * .pi * note.freq * 2.0 * dt) * 0.20
                mix += tone * env * 0.36
            }
            let val = quantizeSample(mix)
            samples[i * 2] = val
            samples[i * 2 + 1] = val
        }
        return encodeStereoWAV(samples: samples, sampleRate: UInt32(sampleRate))
    }

    private nonisolated static func quantizeSample(_ x: Double) -> Int16 {
        let clamped = max(-0.98, min(0.98, x))
        return Int16((clamped * 32_767.0).rounded())
    }

    private nonisolated static func encodeStereoWAV(samples: [Int16], sampleRate: UInt32) -> Data {
        let channels: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * 2)
        let chunkSize = 36 + dataSize

        var bytes: [UInt8] = []
        bytes.reserveCapacity(44 + samples.count * 2)

        func u32(_ v: UInt32) {
            bytes.append(UInt8(v & 0xFF))
            bytes.append(UInt8((v >> 8) & 0xFF))
            bytes.append(UInt8((v >> 16) & 0xFF))
            bytes.append(UInt8((v >> 24) & 0xFF))
        }
        func u16(_ v: UInt16) {
            bytes.append(UInt8(v & 0xFF))
            bytes.append(UInt8((v >> 8) & 0xFF))
        }

        // RIFF header
        bytes.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        u32(chunkSize)
        bytes.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        // fmt chunk
        bytes.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        u32(16)
        u16(1) // PCM
        u16(channels)
        u32(sampleRate)
        u32(byteRate)
        u16(blockAlign)
        u16(bitsPerSample)
        // data chunk
        bytes.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        u32(dataSize)

        for s in samples {
            u16(UInt16(bitPattern: s))
        }
        return Data(bytes)
    }
}

private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double {
        Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }

    mutating func triangular() -> Double {
        unit() + unit() - 1.0
    }
}
