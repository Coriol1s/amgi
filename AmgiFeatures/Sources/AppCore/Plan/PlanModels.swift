//
//  PlanModels.swift
//  AppCore
//
//  Study-plan data: the syllabus tree, per-chapter progress and settings.
//  Engine-free so the widget and intents can read the same types. Stored as
//  JSON in the Anki collection config by `PlanRepository` (AppShared).
//

public import Foundation

/// Collection-config keys. Stable: changing one orphans synced data.
public enum PlanKeys {
    public static let settings = "vitals.plan.settings"
    public static let syllabus = "vitals.plan.syllabus"
    public static let progress = "vitals.plan.progress"
    public static let reminders = "vitals.plan.reminders"
    public static let ringSettings = "vitals.plan.rings"
    public static let videoDurations = "vitals.plan.videoDurations"

    /// Progress is kept per round: round 1 under the original key.
    public static func progress(round: Int) -> String {
        round <= 1 ? progress : "\(progress).r\(round)"
    }
}

public enum BreakAlarmSoundStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case warmChime = "warm_chime"
    case persistentAlarm = "persistent_alarm"
    case hapticsOnly = "haptics_only"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .warmChime: "Warm Chime"
        case .persistentAlarm: "Persistent Alarm"
        case .hapticsOnly: "Haptics Only"
        }
    }
}

public struct PlanSettings: Codable, Sendable, Equatable {
    public var examName: String
    public var examDate: Date?
    /// When the first pass through the syllabus should be finished. Nil means
    /// 30 days before the exam, leaving a month for revision.
    public var syllabusTargetDate: Date?
    public var dailyVideoGoal: Int
    public var dailyQBankGoal: Int
    /// Daily study-hour goal in minutes (default 6h = 360 min).
    public var dailyStudyMinutes: Int
    /// Earliest minute of the day to place rescheduled tasks (default 8:00 AM = 480).
    public var studyStartMinutes: Int
    /// Latest minute of the study day for placing rescheduled tasks (default 12:00 AM = 1440;
    /// values above 1440 extend into the next calendar morning, e.g. 1560 = 2:00 AM).
    public var studyEndMinutes: Int
    /// Whole subjects pinned by the user to show their next task in Up Next.
    public var trackedSubjectIDs: [String]
    /// Systems explicitly pinned by the user to show in Up Next.
    public var trackedSystemIDs: [String]
    /// Systems hidden from Up Next.
    public var hiddenSystemIDs: [String]
    /// Usual lecture playback speed used to estimate task duration (default 1.5x).
    public var videoPlaybackSpeed: Double
    /// Extra time percentage added for pauses/notes (default 25%).
    public var videoNotesBufferPercent: Int
    /// Rounding step in minutes for suggested video task duration (default 5 min).
    public var videoRoundMinutes: Int
    /// Unsuspend a chapter's cards when its video is marked watched.
    public var unsuspendOnWatched: Bool
    /// 1 = first pass, 2 = Revision 1, 3 = Revision 2…
    public var currentRound: Int
    /// Show a celebration when a chapter, system or subject is finished.
    public var celebrations: Bool
    /// Planned study days per week (1...7, default 7) used in Pace & Timeframe calculations.
    public var studyDaysPerWeek: Int
    /// Whether Pace & Timeframe estimates include remaining QBank work.
    public var calculatorIncludeQBank: Bool
    /// Whether Pace & Timeframe estimates reserve daily flashcard time.
    public var calculatorIncludeFlashcards: Bool
    /// Estimated minutes per chapter QBank in Pace & Timeframe calculations.
    public var calculatorQBankMinutesPerChapter: Int
    /// Daily minutes reserved for flashcards in Pace & Timeframe calculations.
    public var calculatorFlashcardsMinutesPerDay: Int
    /// Intervals in days after chapter completion for spaced revision reminders (empty = off).
    public var spacedRevisionIntervals: [Int]
    /// Default break block length (minutes) inserted manually or automatically when tasks reach 90+ min.
    public var defaultBreakMinutes: Int
    /// Sound style used by the Break-End Alarm screen.
    public var breakAlarmSoundStyle: BreakAlarmSoundStyle

    public init(
        examName: String = "NEET PG",
        examDate: Date? = nil,
        syllabusTargetDate: Date? = nil,
        dailyVideoGoal: Int = 2,
        dailyQBankGoal: Int = 1,
        dailyStudyMinutes: Int = 360,
        studyStartMinutes: Int = 8 * 60,
        studyEndMinutes: Int = 24 * 60,
        trackedSubjectIDs: [String] = [],
        trackedSystemIDs: [String] = [],
        hiddenSystemIDs: [String] = [],
        videoPlaybackSpeed: Double = 1.5,
        videoNotesBufferPercent: Int = 25,
        videoRoundMinutes: Int = 5,
        unsuspendOnWatched: Bool = false,
        currentRound: Int = 1,
        celebrations: Bool = true,
        studyDaysPerWeek: Int = 7,
        calculatorIncludeQBank: Bool = true,
        calculatorIncludeFlashcards: Bool = true,
        calculatorQBankMinutesPerChapter: Int = 25,
        calculatorFlashcardsMinutesPerDay: Int = 30,
        spacedRevisionIntervals: [Int] = [7, 21, 45],
        defaultBreakMinutes: Int = 15,
        breakAlarmSoundStyle: BreakAlarmSoundStyle = .warmChime
    ) {
        self.examName = examName
        self.examDate = examDate
        self.syllabusTargetDate = syllabusTargetDate
        self.dailyVideoGoal = dailyVideoGoal
        self.dailyQBankGoal = dailyQBankGoal
        self.dailyStudyMinutes = dailyStudyMinutes
        self.studyStartMinutes = studyStartMinutes
        self.studyEndMinutes = studyEndMinutes
        self.trackedSubjectIDs = trackedSubjectIDs
        self.trackedSystemIDs = trackedSystemIDs
        self.hiddenSystemIDs = hiddenSystemIDs
        self.videoPlaybackSpeed = videoPlaybackSpeed
        self.videoNotesBufferPercent = videoNotesBufferPercent
        self.videoRoundMinutes = videoRoundMinutes
        self.unsuspendOnWatched = unsuspendOnWatched
        self.currentRound = currentRound
        self.celebrations = celebrations
        self.studyDaysPerWeek = max(1, min(7, studyDaysPerWeek))
        self.calculatorIncludeQBank = calculatorIncludeQBank
        self.calculatorIncludeFlashcards = calculatorIncludeFlashcards
        self.calculatorQBankMinutesPerChapter = max(5, min(120, calculatorQBankMinutesPerChapter))
        self.calculatorFlashcardsMinutesPerDay = max(0, min(240, calculatorFlashcardsMinutesPerDay))
        self.spacedRevisionIntervals = spacedRevisionIntervals
        self.defaultBreakMinutes = max(5, min(60, defaultBreakMinutes))
        self.breakAlarmSoundStyle = breakAlarmSoundStyle
    }

    // Decodes settings saved by older versions, which lack newer keys.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PlanSettings()
        examName = try c.decodeIfPresent(String.self, forKey: .examName) ?? d.examName
        examDate = try c.decodeIfPresent(Date.self, forKey: .examDate)
        syllabusTargetDate = try c.decodeIfPresent(Date.self, forKey: .syllabusTargetDate)
        dailyVideoGoal = try c.decodeIfPresent(Int.self, forKey: .dailyVideoGoal) ?? d.dailyVideoGoal
        dailyQBankGoal = try c.decodeIfPresent(Int.self, forKey: .dailyQBankGoal) ?? d.dailyQBankGoal
        dailyStudyMinutes = try c.decodeIfPresent(Int.self, forKey: .dailyStudyMinutes) ?? d.dailyStudyMinutes
        studyStartMinutes = try c.decodeIfPresent(Int.self, forKey: .studyStartMinutes) ?? d.studyStartMinutes
        studyEndMinutes = try c.decodeIfPresent(Int.self, forKey: .studyEndMinutes) ?? d.studyEndMinutes
        trackedSubjectIDs = try c.decodeIfPresent([String].self, forKey: .trackedSubjectIDs) ?? d.trackedSubjectIDs
        trackedSystemIDs = try c.decodeIfPresent([String].self, forKey: .trackedSystemIDs) ?? d.trackedSystemIDs
        hiddenSystemIDs = try c.decodeIfPresent([String].self, forKey: .hiddenSystemIDs) ?? d.hiddenSystemIDs
        let speed = try c.decodeIfPresent(Double.self, forKey: .videoPlaybackSpeed) ?? d.videoPlaybackSpeed
        videoPlaybackSpeed = max(0.5, min(3.0, speed))
        let buffer = try c.decodeIfPresent(Int.self, forKey: .videoNotesBufferPercent) ?? d.videoNotesBufferPercent
        videoNotesBufferPercent = max(0, min(200, buffer))
        let roundMin = try c.decodeIfPresent(Int.self, forKey: .videoRoundMinutes) ?? d.videoRoundMinutes
        videoRoundMinutes = max(1, min(60, roundMin))
        unsuspendOnWatched = try c.decodeIfPresent(Bool.self, forKey: .unsuspendOnWatched) ?? d.unsuspendOnWatched
        currentRound = max(1, try c.decodeIfPresent(Int.self, forKey: .currentRound) ?? 1)
        celebrations = try c.decodeIfPresent(Bool.self, forKey: .celebrations) ?? d.celebrations
        let days = try c.decodeIfPresent(Int.self, forKey: .studyDaysPerWeek) ?? d.studyDaysPerWeek
        studyDaysPerWeek = max(1, min(7, days))
        calculatorIncludeQBank = try c.decodeIfPresent(Bool.self, forKey: .calculatorIncludeQBank) ?? d.calculatorIncludeQBank
        calculatorIncludeFlashcards = try c.decodeIfPresent(Bool.self, forKey: .calculatorIncludeFlashcards) ?? d.calculatorIncludeFlashcards
        let qMins = try c.decodeIfPresent(Int.self, forKey: .calculatorQBankMinutesPerChapter) ?? d.calculatorQBankMinutesPerChapter
        calculatorQBankMinutesPerChapter = max(5, min(120, qMins))
        let fMins = try c.decodeIfPresent(Int.self, forKey: .calculatorFlashcardsMinutesPerDay) ?? d.calculatorFlashcardsMinutesPerDay
        calculatorFlashcardsMinutesPerDay = max(0, min(240, fMins))
        spacedRevisionIntervals = (try c.decodeIfPresent([Int].self, forKey: .spacedRevisionIntervals) ?? d.spacedRevisionIntervals).filter { $0 > 0 }
        let brk = try c.decodeIfPresent(Int.self, forKey: .defaultBreakMinutes) ?? d.defaultBreakMinutes
        defaultBreakMinutes = max(5, min(60, brk))
        breakAlarmSoundStyle = try c.decodeIfPresent(BreakAlarmSoundStyle.self, forKey: .breakAlarmSoundStyle) ?? d.breakAlarmSoundStyle
    }

    /// Converts a raw lecture length (minutes) into a suggested study task duration
    /// using the configured playback speed, notes buffer, and rounding increment.
    public func suggestedVideoMinutes(forRawMinutes rawMinutes: Int) -> Int {
        let raw = Double(max(1, rawMinutes))
        let speed = max(0.5, videoPlaybackSpeed)
        let multiplier = 1.0 + Double(max(0, videoNotesBufferPercent)) / 100.0
        let estimated = (raw / speed) * multiplier
        let step = max(1, videoRoundMinutes)
        let rounded = Int((estimated / Double(step)).rounded(.up)) * step
        return max(5, min(12 * 60, rounded))
    }

    /// Formats a study-window minute offset (0…1680) for display.
    public static func formatStudyMinute(_ minutes: Int, calendar: Calendar = .current) -> String {
        let wrapped = ((minutes % 1440) + 1440) % 1440
        let hour = wrapped / 60
        let minute = wrapped % 60
        let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
        let timeText = date.formatted(date: .omitted, time: .shortened)
        if minutes > 1440 {
            return "\(timeText) (next day)"
        }
        return timeText
    }

    /// The date the syllabus pace is measured against.
    public var effectiveTargetDate: Date? {
        if let syllabusTargetDate { return syllabusTargetDate }
        guard let examDate else { return nil }
        return Calendar.current.date(byAdding: .day, value: -30, to: examDate)
    }

    public static func roundName(_ round: Int) -> String {
        round <= 1 ? "Round 1" : "Revision \(round - 1)"
    }

    public var roundName: String { Self.roundName(currentRound) }
}

public struct PlanChapter: Codable, Sendable, Hashable, Identifiable {
    /// Stable chapter id (previously derived from tag or manual uuid).
    public var id: String
    public var name: String
    /// Primary Anki tag whose cards belong to this chapter, kept for legacy callers.
    public var tag: String?
    /// Independent Anki tags attached to this lecture (0, 1, or multiple).
    public var linkedTags: [String]

    public init(id: String, name: String, tag: String? = nil, linkedTags: [String] = []) {
        self.id = id
        self.name = name
        var seen = Set<String>()
        var combined: [String] = []
        if let tag, !tag.isEmpty, seen.insert(tag).inserted { combined.append(tag) }
        for t in linkedTags where !t.isEmpty && seen.insert(t).inserted { combined.append(t) }
        self.tag = combined.first
        self.linkedTags = combined
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let name = try c.decode(String.self, forKey: .name)
        let rawTag = try c.decodeIfPresent(String.self, forKey: .tag)
        let rawLinked = try c.decodeIfPresent([String].self, forKey: .linkedTags) ?? []
        self.init(id: id, name: name, tag: rawTag, linkedTags: rawLinked)
    }

    public var allTags: [String] {
        var seen = Set<String>()
        var out: [String] = []
        if let tag, !tag.isEmpty, seen.insert(tag).inserted { out.append(tag) }
        for t in linkedTags where !t.isEmpty && seen.insert(t).inserted { out.append(t) }
        return out
    }

    public var cardQuery: String? {
        let tags = allTags
        guard !tags.isEmpty else { return nil }
        if tags.count == 1 { return "\"tag:\(tags[0])\"" }
        return "(" + tags.map { "\"tag:\($0)\"" }.joined(separator: " OR ") + ")"
    }

    public mutating func setLinkedTags(_ tags: [String]) {
        var seen = Set<String>()
        let cleaned = tags.filter { !$0.isEmpty && seen.insert($0).inserted }
        self.linkedTags = cleaned
        self.tag = cleaned.first
    }
}

public struct PlanQBankModule: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var number: Int?
    public var title: String
    public var systemName: String?
    /// Mapped lecture system id inside the subject (auto-matched by synonym or pinned by user).
    public var systemID: String?
    public var questionCount: Int
    /// Optional Schema topics extracted from the Marrow module page.
    public var schemaTopics: [String]
    /// Lectures (0, 1, or multiple) associated with this QBank module.
    public var linkedChapterIDs: [String]

    public init(
        id: String = "qbank::\(UUID().uuidString)",
        number: Int? = nil,
        title: String,
        systemName: String? = nil,
        systemID: String? = nil,
        questionCount: Int = 0,
        schemaTopics: [String] = [],
        linkedChapterIDs: [String] = []
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.systemName = systemName
        self.systemID = systemID
        self.questionCount = max(0, questionCount)
        self.schemaTopics = schemaTopics
        self.linkedChapterIDs = linkedChapterIDs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let number = try c.decodeIfPresent(Int.self, forKey: .number)
        let title = try c.decode(String.self, forKey: .title)
        let systemName = try c.decodeIfPresent(String.self, forKey: .systemName)
        let systemID = try c.decodeIfPresent(String.self, forKey: .systemID)
        let questionCount = max(0, try c.decodeIfPresent(Int.self, forKey: .questionCount) ?? 0)
        let schemaTopics = try c.decodeIfPresent([String].self, forKey: .schemaTopics) ?? []
        let linkedChapterIDs = try c.decodeIfPresent([String].self, forKey: .linkedChapterIDs) ?? []
        self.init(
            id: id,
            number: number,
            title: title,
            systemName: systemName,
            systemID: systemID,
            questionCount: questionCount,
            schemaTopics: schemaTopics,
            linkedChapterIDs: linkedChapterIDs
        )
    }
}

public struct PlanSystem: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var chapters: [PlanChapter]

    public init(id: String, name: String, chapters: [PlanChapter]) {
        self.id = id
        self.name = name
        self.chapters = chapters
    }
}

public struct PlanSubject: Codable, Sendable, Hashable, Identifiable {
    public enum Source: String, Codable, Sendable {
        /// Built from `<prefix>::<Subject>::<System>::<NN_Chapter>` tags.
        case tags
        /// Pasted or typed by the user.
        case manual
    }

    public var id: String
    public var name: String
    public var source: Source
    public var systems: [PlanSystem]
    /// Independent QBank module list imported from screen recordings or added manually.
    public var qbankModules: [PlanQBankModule]
    /// When true, Anki tag refreshes will not inject or overwrite lecture chapters.
    public var customEdited: Bool

    public init(
        id: String,
        name: String,
        source: Source,
        systems: [PlanSystem],
        qbankModules: [PlanQBankModule] = [],
        customEdited: Bool = false
    ) {
        self.id = id
        self.name = name
        self.source = source
        self.systems = systems
        self.qbankModules = qbankModules
        self.customEdited = customEdited
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let name = try c.decode(String.self, forKey: .name)
        let source = try c.decode(Source.self, forKey: .source)
        let systems = try c.decode([PlanSystem].self, forKey: .systems)
        let qbankModules = try c.decodeIfPresent([PlanQBankModule].self, forKey: .qbankModules) ?? []
        let customEdited = try c.decodeIfPresent(Bool.self, forKey: .customEdited) ?? false
        self.init(
            id: id,
            name: name,
            source: source,
            systems: systems,
            qbankModules: qbankModules,
            customEdited: customEdited
        )
    }

    public var chapters: [PlanChapter] { systems.flatMap(\.chapters) }

    /// True once independent QBank modules have been imported or added for this subject.
    public var usesIndependentQBank: Bool { !qbankModules.isEmpty }

    /// Resolves the matching `PlanSystem.id` for `module` from explicit mapping, QBank section name,
    /// or module-title inference when under a broad section like `"General"`.
    public func resolvedSystemID(for module: PlanQBankModule) -> String? {
        if let sid = module.systemID, systems.contains(where: { $0.id == sid }) {
            return sid
        }
        return SyllabusBuilder.matchSystemID(
            forModuleTitle: module.title,
            qbankSystemName: module.systemName,
            in: self
        )
    }

    /// Anki search for every card in this subject, derived from linked chapter tags.
    public var cardQuery: String? {
        let tags = chapters.flatMap(\.allTags)
        guard let first = tags.first else { return nil }
        let parts = first.components(separatedBy: "::")
        guard parts.count >= 2 else { return nil }
        return "\"tag:\(parts[0])::\(parts[1])::*\""
    }
}

public struct PlanSyllabus: Codable, Sendable, Equatable {
    public var subjects: [PlanSubject]

    public init(subjects: [PlanSubject] = []) {
        self.subjects = subjects
    }

    public var allChapters: [PlanChapter] { subjects.flatMap(\.chapters) }

    public func location(of chapterID: String) -> (subject: PlanSubject, system: PlanSystem, chapter: PlanChapter)? {
        for subject in subjects {
            for system in subject.systems {
                if let chapter = system.chapters.first(where: { $0.id == chapterID }) {
                    return (subject, system, chapter)
                }
            }
        }
        return nil
    }

    public func qbankLocation(of moduleID: String) -> (subject: PlanSubject, module: PlanQBankModule)? {
        for subject in subjects {
            if let module = subject.qbankModules.first(where: { $0.id == moduleID }) {
                return (subject, module)
            }
        }
        return nil
    }
}

public enum PlanItemKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case video
    case qbank
    case notes
    /// Revising the chapter's flashcards. Not part of chapter completion.
    case flashcards

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .video: "Video"
        case .qbank: "QBank"
        case .notes: "Notes"
        case .flashcards: "Flashcards"
        }
    }

    /// The kinds a planner task can be about.
    public static let taskKinds: [PlanItemKind] = [.video, .qbank, .flashcards]

    public var symbol: String {
        switch self {
        case .video: "play.rectangle"
        case .qbank: "list.bullet.clipboard"
        case .notes: "doc.text"
        case .flashcards: "rectangle.stack"
        }
    }
}

public struct QBankResult: Codable, Sendable, Equatable {
    public var correct: Int
    public var total: Int

    public init(correct: Int, total: Int) {
        self.correct = correct
        self.total = total
    }

    public var fraction: Double { total > 0 ? Double(correct) / Double(total) : 0 }
}

public struct ChapterProgress: Codable, Sendable, Equatable {
    public var video: Date?
    public var qbank: Date?
    public var qbankResult: QBankResult?
    public var notes: Date?
    /// Last time the chapter's flashcards were revised as a planned task.
    public var flashcards: Date?
    public var revisionCount: Int
    public var lastRevisedAt: Date?
    public var updatedAt: Date

    public init(
        video: Date? = nil,
        qbank: Date? = nil,
        qbankResult: QBankResult? = nil,
        notes: Date? = nil,
        flashcards: Date? = nil,
        revisionCount: Int = 0,
        lastRevisedAt: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.video = video
        self.qbank = qbank
        self.qbankResult = qbankResult
        self.notes = notes
        self.flashcards = flashcards
        self.revisionCount = max(0, revisionCount)
        self.lastRevisedAt = lastRevisedAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        video = try c.decodeIfPresent(Date.self, forKey: .video)
        qbank = try c.decodeIfPresent(Date.self, forKey: .qbank)
        qbankResult = try c.decodeIfPresent(QBankResult.self, forKey: .qbankResult)
        notes = try c.decodeIfPresent(Date.self, forKey: .notes)
        flashcards = try c.decodeIfPresent(Date.self, forKey: .flashcards)
        revisionCount = max(0, try c.decodeIfPresent(Int.self, forKey: .revisionCount) ?? 0)
        lastRevisedAt = try c.decodeIfPresent(Date.self, forKey: .lastRevisedAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }

    public func date(for kind: PlanItemKind) -> Date? {
        switch kind {
        case .video: video
        case .qbank: qbank
        case .notes: notes
        case .flashcards: flashcards
        }
    }

    public func isDone(_ kind: PlanItemKind) -> Bool { date(for: kind) != nil }

    public mutating func set(_ kind: PlanItemKind, done: Bool, at date: Date = Date()) {
        let value = done ? date : nil
        switch kind {
        case .video: video = value
        case .qbank:
            qbank = value
            if !done { qbankResult = nil }
        case .notes: notes = value
        case .flashcards: flashcards = value
        }
        updatedAt = date
    }

    public mutating func markRevised(at date: Date = Date()) {
        revisionCount += 1
        lastRevisedAt = date
        notes = date
        updatedAt = date
    }

    /// A chapter counts as complete once its video and QBank are done.
    public var isComplete: Bool { video != nil && qbank != nil }

    /// When the chapter became complete: the later of video and QBank.
    public var completedAt: Date? {
        guard let video, let qbank else { return nil }
        return max(video, qbank)
    }

    public var isEmpty: Bool {
        video == nil && qbank == nil && notes == nil && flashcards == nil && lastRevisedAt == nil && revisionCount == 0
    }
}

public struct QBankModuleProgress: Codable, Sendable, Equatable {
    public var completedAt: Date?
    public var result: QBankResult?
    public var updatedAt: Date

    public init(completedAt: Date? = nil, result: QBankResult? = nil, updatedAt: Date = Date()) {
        self.completedAt = completedAt
        self.result = result
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        result = try c.decodeIfPresent(QBankResult.self, forKey: .result)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }

    public var isDone: Bool { completedAt != nil }
    public var isEmpty: Bool { completedAt == nil && result == nil }
}

public struct PlanProgress: Codable, Sendable, Equatable {
    public var chapters: [String: ChapterProgress]
    public var qbankModules: [String: QBankModuleProgress]

    public init(
        chapters: [String: ChapterProgress] = [:],
        qbankModules: [String: QBankModuleProgress] = [:]
    ) {
        self.chapters = chapters
        self.qbankModules = qbankModules
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chapters = try c.decodeIfPresent([String: ChapterProgress].self, forKey: .chapters) ?? [:]
        qbankModules = try c.decodeIfPresent([String: QBankModuleProgress].self, forKey: .qbankModules) ?? [:]
    }

    public subscript(chapterID: String) -> ChapterProgress {
        get { chapters[chapterID] ?? ChapterProgress(updatedAt: .distantPast) }
        set { chapters[chapterID] = newValue.isEmpty ? nil : newValue }
    }

    public subscript(qbankModule moduleID: String) -> QBankModuleProgress {
        get { qbankModules[moduleID] ?? QBankModuleProgress(updatedAt: .distantPast) }
        set { qbankModules[moduleID] = newValue.isEmpty ? nil : newValue }
    }

    /// Merges another device's progress: per chapter and QBank module, the newer edit wins.
    public func merged(with other: PlanProgress) -> PlanProgress {
        var result = self
        for (id, theirs) in other.chapters {
            if let mine = result.chapters[id], mine.updatedAt >= theirs.updatedAt { continue }
            result.chapters[id] = theirs
        }
        for (id, theirs) in other.qbankModules {
            if let mine = result.qbankModules[id], mine.updatedAt >= theirs.updatedAt { continue }
            result.qbankModules[id] = theirs
        }
        return result
    }
}

/// Everything the Plan tab needs, loaded together.
public struct PlanState: Sendable, Equatable {
    public var settings: PlanSettings
    public var syllabus: PlanSyllabus
    public var progress: PlanProgress
    public var videoDurations: [String: Int]

    public init(
        settings: PlanSettings = PlanSettings(),
        syllabus: PlanSyllabus = PlanSyllabus(),
        progress: PlanProgress = PlanProgress(),
        videoDurations: [String: Int] = [:]
    ) {
        self.settings = settings
        self.syllabus = syllabus
        self.progress = progress
        self.videoDurations = videoDurations
    }
}
