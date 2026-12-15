//
//  Focus.swift
//  AppCore
//
//  The study timer: the running timer and the sessions it logs. Kept as
//  timestamps rather than a ticking counter, so it survives the app being
//  suspended or killed, and stored in the collection config so it follows
//  sync to the other device. Engine-free: the widget's Live Activity and its
//  Pause button read the same types from the app group.
//

public import Foundation

public extension PlanKeys {
    /// The running timer, as an `ActiveFocusRecord`.
    static let focusActive = "vitals.focus.active"
    /// Set of `yyyy-MM-dd` day keys that have logged focus sessions.
    static let focusDays = "vitals.focus.days"

    /// Logged sessions that started on `day`, as `[FocusSession]`.
    static func focusSessions(day: Date, calendar: Calendar = .current) -> String {
        "vitals.focus.sessions.\(FocusDay.key(day, calendar: calendar))"
    }

    static func focusSessions(dayKey: String) -> String {
        "vitals.focus.sessions.\(dayKey)"
    }
}

public enum FocusDay {
    /// `yyyy-MM-dd` in the local calendar.
    public static func key(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let y = c.year ?? 0, m = c.month ?? 0, d = c.day ?? 0
        return "\(y)-\(m < 10 ? "0" : "")\(m)-\(d < 10 ? "0" : "")\(d)"
    }
}

/// Tracks whether the timer's ambient brown noise is playing so flashcard
/// review doesn't mute or deactivate its background audio session.
@MainActor
public enum FocusAudioState {
    public static var isAmbientPlaying = false
}

/// Completed timer study time grouped by subject.
public struct SubjectStudyTime: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var colorHex: String?
    public var seconds: TimeInterval

    public init(id: String, name: String, colorHex: String?, seconds: TimeInterval) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.seconds = seconds
    }
}

/// Timer time studied across completed, non-deleted tasks.
public struct FocusStudyTotals: Equatable, Sendable {
    public var totalSeconds: TimeInterval
    public var todaySeconds: TimeInterval
    public var weekSeconds: TimeInterval
    public var bySubject: [SubjectStudyTime]

    public static let zero = FocusStudyTotals(totalSeconds: 0, todaySeconds: 0, weekSeconds: 0, bySubject: [])

    public init(
        totalSeconds: TimeInterval,
        todaySeconds: TimeInterval,
        weekSeconds: TimeInterval,
        bySubject: [SubjectStudyTime] = []
    ) {
        self.totalSeconds = totalSeconds
        self.todaySeconds = todaySeconds
        self.weekSeconds = weekSeconds
        self.bySubject = bySubject
    }

    /// Counts only timer sessions whose task still exists in `tasks` (not
    /// deleted) and is marked completed (`isDone(in: progress)`).
    public static func compute(
        sessions: [FocusSession],
        tasks: PlanTaskList,
        progress: PlanProgress,
        syllabus: PlanSyllabus = PlanSyllabus(),
        tags: SubjectTagList = SubjectTagList(),
        now: Date = Date(),
        window: Range<Date>? = nil,
        calendar: Calendar = .current
    ) -> FocusStudyTotals {
        let completedTasks = Dictionary(
            tasks.tasks.filter { $0.isDone(in: progress) }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        guard !completedTasks.isEmpty else { return .zero }

        let deduped = FocusSession.union([], sessions)
        let weekDays = Set(PlanSchedule.week(containing: now, calendar: calendar).map { calendar.startOfDay(for: $0) })

        var total: TimeInterval = 0
        var today: TimeInterval = 0
        var week: TimeInterval = 0
        var subjectBuckets: [String: SubjectStudyTime] = [:]

        for session in deduped {
            guard let task = completedTasks[session.taskID] else { continue }
            let secs = max(0, session.activeSeconds)
            total += secs
            if window?.contains(session.startedAt) ?? calendar.isDate(session.startedAt, inSameDayAs: now) {
                today += secs
            }
            if weekDays.contains(calendar.startOfDay(for: session.startedAt)) {
                week += secs
            }

            let loc = task.chapterID.flatMap { syllabus.location(of: $0) }
            let tag = tags[task.subjectTagID] ?? loc.flatMap { tags.tag(forSubjectName: $0.subject.name) }
            let subjectID = tag?.id ?? loc?.subject.id ?? "__other"
            let subjectName = tag?.name ?? loc?.subject.name ?? "Other"
            var entry = subjectBuckets[subjectID] ?? SubjectStudyTime(
                id: subjectID,
                name: subjectName,
                colorHex: tag?.colorHex,
                seconds: 0
            )
            entry.seconds += secs
            subjectBuckets[subjectID] = entry
        }

        let sortedSubjects = subjectBuckets.values
            .filter { $0.seconds > 0 }
            .sorted { ($0.seconds, $1.name) > ($1.seconds, $0.name) }

        return FocusStudyTotals(
            totalSeconds: total,
            todaySeconds: today,
            weekSeconds: week,
            bySubject: sortedSubjects
        )
    }
}

// MARK: - Running timer

/// A timer that is running or paused. Elapsed time is `accumulated` plus the
/// time since `segmentStart`; a paused timer has no `segmentStart`.
public struct ActiveFocus: Codable, Sendable, Equatable, Identifiable {
    /// The session id this run will be logged under.
    public var id: String
    public var taskID: String
    /// The day the task was planned for, when it has one.
    public var taskDay: Date?
    public var title: String
    public var subjectName: String?
    /// `#RRGGBB` of the task's subject tag.
    public var colorHex: String?
    public var kind: PlanItemKind?
    public var chapterID: String?
    public var subjectTagID: String?
    /// When the timer was first started.
    public var startedAt: Date
    /// Start of the current running stretch; nil while paused.
    public var segmentStart: Date?
    /// Seconds run before `segmentStart`.
    public var accumulated: TimeInterval
    /// When it was last paused, so a session paused for an hour doesn't end
    /// an hour late on the calendar.
    public var pausedAt: Date?
    public var plannedSeconds: TimeInterval

    /// A timer stops counting at this multiple of the planned time, so one
    /// left running by mistake can't log a whole day.
    public static let capMultiplier: Double = 2

    public init(
        id: String = UUID().uuidString,
        taskID: String,
        taskDay: Date?,
        title: String,
        subjectName: String?,
        colorHex: String?,
        kind: PlanItemKind?,
        chapterID: String?,
        subjectTagID: String?,
        plannedSeconds: TimeInterval,
        now: Date = Date()
    ) {
        self.id = id
        self.taskID = taskID
        self.taskDay = taskDay
        self.title = title
        self.subjectName = subjectName
        self.colorHex = colorHex
        self.kind = kind
        self.chapterID = chapterID
        self.subjectTagID = subjectTagID
        self.startedAt = now
        self.segmentStart = now
        self.accumulated = 0
        self.pausedAt = nil
        self.plannedSeconds = max(60, plannedSeconds)
    }

    public var isPaused: Bool { segmentStart == nil }

    /// Most seconds this timer will count.
    public var cap: TimeInterval { plannedSeconds * Self.capMultiplier }

    /// Elapsed seconds without the cap.
    public func rawElapsed(at now: Date = Date()) -> TimeInterval {
        guard let segmentStart else { return accumulated }
        return accumulated + max(0, now.timeIntervalSince(segmentStart))
    }

    /// Elapsed seconds, stopping at the cap.
    public func elapsed(at now: Date = Date()) -> TimeInterval {
        min(cap, rawElapsed(at: now))
    }

    /// Ran into the cap and stopped counting.
    public func hitCap(at now: Date = Date()) -> Bool {
        rawElapsed(at: now) >= cap
    }

    /// Paused by hand or by the cap.
    public func isStopped(at now: Date = Date()) -> Bool {
        isPaused || hitCap(at: now)
    }

    /// Elapsed against planned, 0…1.
    public func fraction(at now: Date = Date()) -> Double {
        min(1, elapsed(at: now) / plannedSeconds)
    }

    /// When a count-up from zero would show the current elapsed time; what a
    /// self-updating `Text(timerInterval:)` counts from. Nil while paused.
    public var countStart: Date? {
        segmentStart.map { $0.addingTimeInterval(-accumulated) }
    }

    /// When the running timer reaches the cap. Nil while paused.
    public var capDate: Date? {
        countStart.map { $0.addingTimeInterval(cap) }
    }

    /// When the running timer reaches the planned time. Nil while paused or
    /// once that's passed.
    public func plannedEndDate(at now: Date = Date()) -> Date? {
        guard let start = countStart else { return nil }
        let end = start.addingTimeInterval(plannedSeconds)
        return end > now ? end : nil
    }

    public func paused(at now: Date = Date()) -> ActiveFocus {
        guard !isPaused else { return self }
        var copy = self
        let capped = hitCap(at: now)
        copy.accumulated = elapsed(at: now)
        copy.pausedAt = capped ? (capDate ?? now) : now
        copy.segmentStart = nil
        return copy
    }

    /// Running again; a timer already at its cap stays paused.
    public func resumed(at now: Date = Date()) -> ActiveFocus {
        guard isPaused, accumulated < cap else { return self }
        var copy = self
        copy.segmentStart = now
        copy.pausedAt = nil
        return copy
    }

    /// Paused at the cap when it ran past it, else unchanged.
    public func settled(at now: Date = Date()) -> ActiveFocus {
        !isPaused && hitCap(at: now) ? paused(at: now) : self
    }

    /// The session this run logs if it's finished at `now`.
    public func session(endingAt now: Date = Date(), device: String = FocusDevice.id) -> FocusSession {
        let stopped = settled(at: now)
        let end = stopped.isPaused ? (stopped.pausedAt ?? now) : now
        return FocusSession(
            id: id,
            taskID: taskID,
            title: title,
            kind: kind,
            chapterID: chapterID,
            subjectTagID: subjectTagID,
            startedAt: startedAt,
            endedAt: max(startedAt, end),
            activeSeconds: stopped.elapsed(at: now),
            device: device
        )
    }
}

/// The running timer as stored, with when it last changed. A finished timer
/// is stored as `active: nil` with the time it finished, so a device still
/// showing it learns that it stopped.
public struct ActiveFocusRecord: Codable, Sendable, Equatable {
    public var active: ActiveFocus?
    public var updatedAt: Date

    public init(active: ActiveFocus?, updatedAt: Date = Date()) {
        self.active = active
        self.updatedAt = updatedAt
    }

    /// The most recently changed of the two; the last change wins.
    public static func newest(_ a: ActiveFocusRecord?, _ b: ActiveFocusRecord?) -> ActiveFocusRecord? {
        switch (a, b) {
        case let (a?, b?): b.updatedAt > a.updatedAt ? b : a
        case let (a?, nil): a
        case let (nil, b?): b
        case (nil, nil): nil
        }
    }
}

// MARK: - Logged sessions

/// One finished run of the timer.
public struct FocusSession: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var taskID: String
    public var title: String
    public var kind: PlanItemKind?
    public var chapterID: String?
    public var subjectTagID: String?
    public var startedAt: Date
    public var endedAt: Date
    /// Time actually studied: pauses left out.
    public var activeSeconds: TimeInterval
    /// Which device logged it.
    public var device: String
    /// When it was last edited or deleted. Older sessions have none.
    public var updatedAt: Date?
    /// Set when it was deleted, so the deletion syncs instead of the
    /// session coming back from another device or the journal.
    public var isDeleted: Bool?

    /// The device name for time added by hand.
    public static let manualDevice = "manual"

    public var isManual: Bool { device == Self.manualDevice }

    public init(
        id: String,
        taskID: String,
        title: String,
        kind: PlanItemKind?,
        chapterID: String?,
        subjectTagID: String?,
        startedAt: Date,
        endedAt: Date,
        activeSeconds: TimeInterval,
        device: String,
        updatedAt: Date? = nil,
        isDeleted: Bool? = nil
    ) {
        self.id = id
        self.taskID = taskID
        self.title = title
        self.kind = kind
        self.chapterID = chapterID
        self.subjectTagID = subjectTagID
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.activeSeconds = activeSeconds
        self.device = device
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }

    /// Both lists together, one entry per id, oldest first. When both have
    /// a session, the most recently edited one wins. Deleted sessions are
    /// kept (see `live`) so a deletion can't be undone by a stale copy.
    public static func union(_ a: [FocusSession], _ b: [FocusSession]) -> [FocusSession] {
        var byID: [String: FocusSession] = [:]
        for s in a + b {
            if let existing = byID[s.id],
               (existing.updatedAt ?? .distantPast) > (s.updatedAt ?? .distantPast) {
                continue
            }
            byID[s.id] = s
        }
        return byID.values.sorted { $0.startedAt < $1.startedAt }
    }

    /// Without the deleted ones.
    public static func live(_ sessions: [FocusSession]) -> [FocusSession] {
        sessions.filter { $0.isDeleted != true }
    }

    /// A deleted copy of this session.
    public func tombstone(now: Date = Date()) -> FocusSession {
        var copy = self
        copy.isDeleted = true
        copy.updatedAt = now
        return copy
    }

    /// A session added by hand for a task done without the timer.
    public static func manual(
        for task: PlanTask,
        kind: PlanItemKind?,
        chapterID: String?,
        startedAt: Date,
        seconds: TimeInterval,
        now: Date = Date()
    ) -> FocusSession {
        FocusSession(
            id: UUID().uuidString,
            taskID: task.id,
            title: task.title,
            kind: kind,
            chapterID: chapterID,
            subjectTagID: task.subjectTagID,
            startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(seconds),
            activeSeconds: seconds,
            device: manualDevice,
            updatedAt: now
        )
    }
}

// MARK: - This device

public enum FocusDevice {
    private static let key = "vitals.focus.deviceID"

    /// A stable id for this install, to tell devices' sessions apart.
    public static var id: String {
        let defaults = AppGroup.defaults
        if let existing = defaults.string(forKey: key) { return existing }
        let new = UUID().uuidString
        defaults.set(new, forKey: key)
        return new
    }
}

/// This device's copy of the timer, in the app group: what the Live
/// Activity's Pause button changes, and what the app reconciles with the
/// synced copy. Also a journal of the sessions logged here, merged back into
/// the synced lists so a sync that lost one can't drop it for good.
public enum FocusLocalStore {
    private static let recordKey = "vitals.focus.local.active"
    private static let journalKey = "vitals.focus.local.journal"
    /// Journal entries older than this are dropped.
    private static let journalDays = 30

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public static func loadRecord() -> ActiveFocusRecord? {
        guard let data = AppGroup.defaults.data(forKey: recordKey) else { return nil }
        return try? decoder().decode(ActiveFocusRecord.self, from: data)
    }

    public static func saveRecord(_ record: ActiveFocusRecord) {
        guard let data = try? encoder().encode(record) else { return }
        AppGroup.defaults.set(data, forKey: recordKey)
    }

    public static func journal() -> [FocusSession] {
        guard let data = AppGroup.defaults.data(forKey: journalKey) else { return [] }
        return (try? decoder().decode([FocusSession].self, from: data)) ?? []
    }

    public static func addToJournal(_ session: FocusSession, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(journalDays) * 86_400)
        let kept = FocusSession.union(journal(), [session]).filter { $0.startedAt >= cutoff }
        guard let data = try? encoder().encode(kept) else { return }
        AppGroup.defaults.set(data, forKey: journalKey)
    }

    private static let askKey = "vitals.focus.local.marrowAsk"

    /// The session whose "Closed Marrow? Did you finish?" is waiting for an
    /// answer. The Live Activity shows the question while it's set, and the
    /// app asks it on opening.
    public static var pendingAsk: String? {
        get { AppGroup.defaults.string(forKey: askKey) }
        set {
            if let newValue { AppGroup.defaults.set(newValue, forKey: askKey) } else { AppGroup.defaults.removeObject(forKey: askKey) }
        }
    }

    /// Finishes this device's timer without the engine: journals the
    /// session (the app adds it to the synced day on its next read), clears
    /// the timer, and, when `markDone`, queues the chapter mark and task tick
    /// for the app to save. What the Live Activity's buttons do.
    @discardableResult
    public static func finishLocally(markDone: Bool, now: Date = Date()) -> ActiveFocus? {
        guard let active = loadRecord()?.active else { return nil }
        addToJournal(active.session(endingAt: now))
        saveRecord(ActiveFocusRecord(active: nil, updatedAt: now))
        pendingAsk = nil
        if markDone {
            if let chapterID = active.chapterID, let kind = active.kind {
                PlanPendingMarks.append(PlanPendingMark(chapterID: chapterID, kind: kind, date: now))
            }
            PlanPendingTasks.append(PlanPendingTaskDone(taskID: active.taskID, date: now))
        }
        return active
    }

    /// Journal sessions that started on `day`.
    public static func journal(on day: Date, calendar: Calendar = .current) -> [FocusSession] {
        journal().filter { calendar.isDate($0.startedAt, inSameDayAs: day) }
    }

    public static func clearAll() {
        let defaults = AppGroup.defaults
        defaults.removeObject(forKey: recordKey)
        defaults.removeObject(forKey: journalKey)
        defaults.removeObject(forKey: askKey)
    }
}

// MARK: - Formatting and links

public enum FocusFormat {
    /// `24:15`, or `1:04:15` from an hour.
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        let mm = m < 10 ? "0\(m)" : "\(m)", ss = s < 10 ? "0\(s)" : "\(s)"
        return h > 0 ? "\(h):\(mm):\(ss)" : "\(mm):\(ss)"
    }

    /// `2h 00m`, `45m`, or `0m`.
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(0, Int((seconds / 60).rounded(.down)))
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return "\(h)h \(m < 10 ? "0" : "")\(m)m"
    }
}

/// `amgi://focus/…` links: the Live Activity, notifications and the
/// close-Marrow automation open the app with these.
public enum FocusLink {
    public static let scheme = PlanLink.scheme
    public static let host = "focus"

    public static var open: URL? { URL(string: "\(scheme)://\(host)") }
    public static var finish: URL? { URL(string: "\(scheme)://\(host)/finish") }
    public static var marrowClosed: URL? { URL(string: "\(scheme)://\(host)/marrow-closed") }

    public static var logScore: URL? { URL(string: "\(scheme)://\(host)/log-score") }

    public enum Action: Sendable, Equatable {
        case open, finish, marrowClosed, logScore
    }

    public static func parse(_ url: URL) -> Action? {
        guard url.scheme == scheme, url.host == host else { return nil }
        switch url.path {
        case "/finish": return .finish
        case "/marrow-closed": return .marrowClosed
        case "/log-score": return .logScore
        default: return .open
        }
    }
}

/// Lets code that can't see the engine (the Live Activity's Pause button)
/// ask the app to save and sync a change it made to the local timer.
@MainActor
public enum FocusHooks {
    public static var localChange: (@MainActor () async -> Void)?

    public static func runLocalChange() async {
        await localChange?()
    }
}

/// Lets the flashcard reviewer notify the plan & focus timer when a review
/// session closes, without `ReviewFeature` depending on `PlanFeature`.
@MainActor
public enum ReviewCompletionHook {
    public static var onDismiss: (@MainActor (_ deckId: Int64, _ deckName: String, _ didFinish: Bool, _ reviewedCount: Int) -> Void)?
}
