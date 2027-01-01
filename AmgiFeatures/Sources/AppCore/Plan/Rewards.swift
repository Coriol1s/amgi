//
//  Rewards.swift
//  AppCore
//
//  The engine-free half of completion rewards: the settings, what was
//  already rewarded today, what was finished while the app was closed, the
//  sums behind the cards, and the sounds. The screens live in PlanFeature.
//

public import Foundation

// MARK: - Settings

public enum RewardStrength: String, Codable, Sendable, CaseIterable, Identifiable {
    case off, subtle, strong

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// Saved per device: a phone and an iPad can differ.
public struct RewardSettings: Codable, Sendable, Equatable {
    public var strength: RewardStrength
    public var sound: Bool
    public var vibration: Bool
    /// The Today's pulse card on the Plan tab.
    public var pulse: Bool
    /// The card after a study timer.
    public var timerCard: Bool
    /// The full screen for a finished day, system or subject.
    public var finale: Bool

    public init(
        strength: RewardStrength = .strong,
        sound: Bool = true,
        vibration: Bool = true,
        pulse: Bool = true,
        timerCard: Bool = true,
        finale: Bool = true
    ) {
        self.strength = strength
        self.sound = sound
        self.vibration = vibration
        self.pulse = pulse
        self.timerCard = timerCard
        self.finale = finale
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RewardSettings()
        strength = (try? c.decodeIfPresent(RewardStrength.self, forKey: .strength)) ?? d.strength
        sound = try c.decodeIfPresent(Bool.self, forKey: .sound) ?? d.sound
        vibration = try c.decodeIfPresent(Bool.self, forKey: .vibration) ?? d.vibration
        pulse = try c.decodeIfPresent(Bool.self, forKey: .pulse) ?? d.pulse
        timerCard = try c.decodeIfPresent(Bool.self, forKey: .timerCard) ?? d.timerCard
        finale = try c.decodeIfPresent(Bool.self, forKey: .finale) ?? d.finale
    }

    public var isOn: Bool { strength != .off }
    public var showsPulse: Bool { isOn && pulse }
    public var showsTimerCard: Bool { isOn && timerCard }
    public var showsFinale: Bool { isOn && finale }

    private static let key = "vitals.rewards.settings"

    public static func load() -> RewardSettings {
        guard let data = AppGroup.defaults.data(forKey: key) else { return RewardSettings() }
        return (try? JSONDecoder().decode(RewardSettings.self, from: data)) ?? RewardSettings()
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) { AppGroup.defaults.set(data, forKey: Self.key) }
    }
}

// MARK: - Once per study day

/// Names one thing that can be ticked, the same way everywhere it appears.
public enum RewardKey {
    public static let day = "day"

    public static func chapter(_ id: String, _ kind: PlanItemKind) -> String { "c|\(id)|\(kind.rawValue)" }
    public static func module(_ id: String) -> String { "m|\(id)" }
    public static func task(_ id: String) -> String { "t|\(id)" }
    public static func finished(_ level: RewardLevel, _ id: String) -> String { "f|\(level.rawValue)|\(id)" }

    public static func item(_ task: PlanTask) -> String {
        if let module = task.qbankModuleID { return self.module(module) }
        if let id = task.chapterID, let kind = task.kind { return chapter(id, kind) }
        return self.task(task.id)
    }
}

/// What was already rewarded this study day, so unticking and ticking again
/// doesn't pay out twice.
public struct RewardLedger: Codable, Sendable, Equatable {
    public private(set) var day: Date
    public private(set) var keys: Set<String>

    public init(day: Date = .distantPast, keys: Set<String> = []) {
        self.day = day
        self.keys = keys
    }

    /// True the first time `key` is claimed on `day`.
    public mutating func claim(_ key: String, on day: Date) -> Bool {
        if day != self.day {
            self.day = day
            keys = []
        }
        return keys.insert(key).inserted
    }

    private static let storageKey = "vitals.rewards.ledger"

    public static func load() -> RewardLedger {
        guard let data = AppGroup.defaults.data(forKey: storageKey) else { return RewardLedger() }
        return (try? JSONDecoder().decode(RewardLedger.self, from: data)) ?? RewardLedger()
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) { AppGroup.defaults.set(data, forKey: Self.storageKey) }
    }
}

// MARK: - Finished while the app was closed

/// Something ticked on a widget, the Lock Screen or a notification. Its card
/// waits until Vitals is next opened.
public struct PendingReward: Codable, Sendable, Equatable {
    public var title: String
    public var date: Date
    public var taskID: String?
    public var chapterID: String?
    public var kind: PlanItemKind?
    public var moduleID: String?
    public var subjectName: String?
    public var colorHex: String?
    /// Set when a study timer was finished there.
    public var sessionSeconds: TimeInterval?
    public var plannedSeconds: TimeInterval?

    public init(
        title: String,
        date: Date = Date(),
        taskID: String? = nil,
        chapterID: String? = nil,
        kind: PlanItemKind? = nil,
        moduleID: String? = nil,
        subjectName: String? = nil,
        colorHex: String? = nil,
        sessionSeconds: TimeInterval? = nil,
        plannedSeconds: TimeInterval? = nil
    ) {
        self.title = title
        self.date = date
        self.taskID = taskID
        self.chapterID = chapterID
        self.kind = kind
        self.moduleID = moduleID
        self.subjectName = subjectName
        self.colorHex = colorHex
        self.sessionSeconds = sessionSeconds
        self.plannedSeconds = plannedSeconds
    }

    public init(focus: ActiveFocus, seconds: TimeInterval, date: Date = Date()) {
        self.init(
            title: focus.title,
            date: date,
            taskID: focus.taskID,
            chapterID: focus.chapterID,
            kind: focus.kind,
            subjectName: focus.subjectName,
            colorHex: focus.colorHex,
            sessionSeconds: seconds,
            plannedSeconds: focus.plannedSeconds
        )
    }

    public var key: String {
        if let moduleID { return RewardKey.module(moduleID) }
        if let chapterID, let kind { return RewardKey.chapter(chapterID, kind) }
        return RewardKey.task(taskID ?? title)
    }
}

public enum PendingRewards {
    private static let key = "vitals.rewards.pending"
    /// A card for something finished longer ago than this is old news.
    public static let maxAge: TimeInterval = 12 * 3600

    public static func load() -> [PendingReward] {
        guard let data = AppGroup.defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([PendingReward].self, from: data)) ?? []
    }

    public static func append(_ reward: PendingReward) {
        guard RewardSettings.load().isOn else { return }
        let all = load() + [reward]
        if let data = try? JSONEncoder().encode(Array(all.suffix(40))) { AppGroup.defaults.set(data, forKey: key) }
    }

    /// Returns the waiting rewards that are still recent, and clears them all.
    public static func take(now: Date = Date()) -> [PendingReward] {
        let all = load()
        AppGroup.defaults.removeObject(forKey: key)
        return all.filter { now.timeIntervalSince($0.date) < maxAge }
    }
}

// MARK: - Sums

public enum RewardLevel: String, Codable, Sendable {
    case chapter, system, subject
}

public enum RewardMath {
    /// A chapter is done once its video and QBank are. In a subject with its own QBank list the
    /// chapter rows only carry a video, so that alone finishes it.
    public static func isChapterDone(_ id: String, in subject: PlanSubject, progress: PlanProgress) -> Bool {
        let p = progress[id]
        return subject.usesIndependentQBank ? p.video != nil : p.isComplete
    }

    public static func systemTally(_ system: PlanSystem, in subject: PlanSubject, progress: PlanProgress) -> (done: Int, total: Int) {
        (system.chapters.filter { isChapterDone($0.id, in: subject, progress: progress) }.count, system.chapters.count)
    }

    public static func isSubjectDone(_ subject: PlanSubject, progress: PlanProgress) -> Bool {
        let chapters = subject.chapters
        guard !chapters.isEmpty, chapters.allSatisfy({ isChapterDone($0.id, in: subject, progress: progress) }) else { return false }
        guard subject.usesIndependentQBank else { return true }
        let qbanks = PlanMath.qbankTally(for: subject, progress: progress)
        return qbanks.modulesDone == qbanks.modulesTotal
    }

    /// The biggest thing finishing chapter `id` completed, or nil when the chapter was already
    /// done before or still isn't.
    public static func finished(chapterID id: String, before: PlanProgress, after: PlanProgress, in syllabus: PlanSyllabus) -> RewardLevel? {
        guard let location = syllabus.location(of: id),
              !isChapterDone(id, in: location.subject, progress: before),
              isChapterDone(id, in: location.subject, progress: after)
        else { return nil }
        if isSubjectDone(location.subject, progress: after) { return .subject }
        let tally = systemTally(location.system, in: location.subject, progress: after)
        // A one-chapter system is just a chapter.
        return tally.total > 1 && tally.done == tally.total ? .system : .chapter
    }

    /// The only undone chapter of a system, when there's more than one in it.
    public static func lastChapterID(of system: PlanSystem, in subject: PlanSubject, progress: PlanProgress) -> String? {
        guard system.chapters.count > 1 else { return nil }
        let left = system.chapters.filter { !isChapterDone($0.id, in: subject, progress: progress) }
        return left.count == 1 ? left[0].id : nil
    }

    /// When a task was finished, whichever way it is tracked.
    public static func finishedAt(_ task: PlanTask, progress: PlanProgress) -> Date? {
        if let module = task.qbankModuleID, let date = progress[qbankModule: module].completedAt { return date }
        if let id = task.chapterID, let kind = task.kind { return progress[id].date(for: kind) }
        return task.completedAt
    }

    /// What finishing something did for the exam: the subject's percentage when it moved, else
    /// how far ahead of the target the current pace is. Never anything discouraging.
    public static func payoff(subjectID: String, before: PlanProgress, state: PlanState, now: Date = Date()) -> String? {
        if let subject = state.syllabus.subjects.first(where: { $0.id == subjectID }) {
            let old = percent(PlanMath.subjectFraction(subject, progress: before))
            let new = percent(PlanMath.subjectFraction(subject, progress: state.progress))
            if new > old { return "\(subject.name) \(old)% → \(new)%" }
        }
        guard let days = daysAhead(PlanMath.pace(state, now: now)) else { return nil }
        return "\(days) day\(days == 1 ? "" : "s") ahead of your target"
    }

    /// Days to spare at the last week's pace; nil when there are none.
    public static func daysAhead(_ pace: PlanPace) -> Int? {
        guard let left = pace.daysToTarget, pace.recentPerDay > 0, pace.remainingChapters > 0 else { return nil }
        let needed = Int((Double(pace.remainingChapters) / pace.recentPerDay).rounded(.up))
        return left > needed ? left - needed : nil
    }

    /// Whole minutes a session ended before its plan; nil under one minute.
    public static func minutesEarly(planned: TimeInterval?, studied: TimeInterval) -> Int? {
        guard let planned else { return nil }
        let minutes = Int((planned - studied) / 60)
        return minutes >= 1 ? minutes : nil
    }

    private static func percent(_ fraction: Double) -> Int { Int((fraction * 100).rounded()) }

    // MARK: Today's pulse

    public static func mood(done: Int, total: Int) -> String {
        guard total > 0 else { return "Plan a task to start the day." }
        if done == 0 { return "One tick starts it." }
        if done >= total { return "Day complete." }
        if total - done == 1 { return "One to go." }
        return done * 2 >= total ? "Strong and steady." : "It's beating."
    }

    /// One heartbeat across a slot of width 1: a small P wave, a tall QRS, a T wave.
    private static let beat: [(x: Double, y: Double)] = [
        (0, 0), (0.24, 0), (0.31, 0.12), (0.38, 0), (0.45, -0.1), (0.52, 1),
        (0.59, -0.28), (0.65, 0), (0.76, 0.18), (0.86, 0), (1, 0),
    ]

    /// The trace for `beats` finished tasks out of `total`, as points with x in 0…1 and y from
    /// -0.28 to 1. A part beat is a trace still being drawn. Each beat is a little taller.
    public static func trace(beats: Double, total: Int) -> [(x: Double, y: Double)] {
        let slots = max(1, total)
        let end = max(0, min(Double(slots), beats))
        var points: [(x: Double, y: Double)] = [(0, 0)]
        for i in 0..<Int(end.rounded(.up)) {
            let height = slots > 1 ? 0.62 + 0.38 * Double(i) / Double(slots - 1) : 1
            for p in beat.dropFirst() {
                let next = (x: Double(i) + p.x, y: p.y * height)
                guard next.x > end else {
                    points.append((next.x / Double(slots), next.y))
                    continue
                }
                if let last = points.last {
                    let from = last.x * Double(slots)
                    let t = next.x > from ? (end - from) / (next.x - from) : 0
                    points.append((end / Double(slots), last.y + (next.y - last.y) * t))
                }
                return points
            }
        }
        return points
    }
}

// MARK: - Sounds

/// The reward sounds, made in code so there are no audio files to ship.
public enum RewardSound: Hashable, Sendable {
    /// A short note that climbs with each task of the day, starting at 0.
    case tick(Int)
    case timer, chapter, finale

    public var name: String {
        switch self {
        case .tick(let step): "tick\(Self.clamp(step))"
        case .timer: "timer"
        case .chapter: "chapter"
        case .finale: "finale"
        }
    }

    struct Note {
        var semitone: Double
        var start: Double
        var length: Double
    }

    /// A major pentatonic scale from C5: any two of its notes sound right together.
    private static let scale: [Double] = [0, 2, 4, 7, 9, 12, 14, 16, 19, 21, 24]

    private static func clamp(_ step: Int) -> Int { max(0, min(scale.count - 1, step)) }

    var notes: [Note] {
        switch self {
        case .tick(let step):
            [Note(semitone: Self.scale[Self.clamp(step)], start: 0, length: 0.45)]
        case .timer:
            [Note(semitone: 0, start: 0, length: 0.6), Note(semitone: 4, start: 0.1, length: 0.6), Note(semitone: 7, start: 0.2, length: 0.8)]
        case .chapter:
            [Note(semitone: 7, start: 0, length: 0.5), Note(semitone: 12, start: 0.13, length: 0.8)]
        case .finale:
            [
                Note(semitone: 0, start: 0, length: 1.2), Note(semitone: 4, start: 0.12, length: 1.2),
                Note(semitone: 7, start: 0.24, length: 1.2), Note(semitone: 12, start: 0.36, length: 1.8),
                Note(semitone: 16, start: 0.36, length: 1.8), Note(semitone: 19, start: 0.36, length: 1.8),
            ]
        }
    }

    /// 16-bit mono WAV. `gain` is the loudest sample, 0…1.
    public func wav(gain: Double, sampleRate: Int = 44_100) -> Data {
        let rate = Double(sampleRate)
        let seconds = notes.map { $0.start + $0.length }.max() ?? 0
        var mix = [Double](repeating: 0, count: Int(seconds * rate))
        for note in notes {
            let step = 2 * Double.pi * 523.25 * pow(2, note.semitone / 12) / rate
            let first = Int(note.start * rate)
            let count = Int(note.length * rate)
            for i in 0..<count where first + i < mix.count {
                let t = Double(i) / rate
                // A bell: quick attack, long fade, silent by the end.
                let envelope = min(1, t / 0.004) * exp(-5 * t / note.length) * (1 - Double(i) / Double(count))
                let phase = step * Double(i)
                mix[first + i] += envelope * (sin(phase) + 0.3 * sin(2 * phase) + 0.1 * sin(3 * phase))
            }
        }
        let peak = mix.reduce(0) { max($0, abs($1)) }
        let scale = peak > 0 ? max(0, min(1, gain)) / peak * 32_767 : 0

        var data = Data()
        func put(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(mix.count * 2)
        put("RIFF"); put(36 + bytes); put("WAVE")
        put("fmt "); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(sampleRate)); put(UInt32(sampleRate * 2)); put(UInt16(2)); put(UInt16(16))
        put("data"); put(bytes)
        for sample in mix { put(Int16((sample * scale).rounded())) }
        return data
    }
}
