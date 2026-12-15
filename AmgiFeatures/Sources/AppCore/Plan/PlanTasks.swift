//
//  PlanTasks.swift
//  AppCore
//
//  Planner tasks: syllabus items scheduled on a day, plus the user's own
//  tasks with priority, repeat and an optional reminder time.
//

public import Foundation

public extension PlanKeys {
    static let tasks = "vitals.plan.tasks"
}

public enum PlanTaskRepeat: String, Codable, Sendable, CaseIterable, Identifiable {
    case never, daily, weekdays, weekly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .never: "Never"
        case .daily: "Every day"
        case .weekdays: "Every weekday"
        case .weekly: "Every week"
        }
    }
}

public struct PlanTask: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    /// Start of the day the task is planned for. Nil: no date (inbox).
    public var day: Date?
    /// Start time, in minutes after midnight. The reminder fires then too.
    /// (Stored under its original name so older data keeps its times.)
    public var reminderMinutes: Int?
    /// How long the task is planned to take. Nil with a start time: 30 min.
    public var durationMinutes: Int?
    /// `SubjectTag.id` the task is filed under; colours it in the calendar.
    public var subjectTagID: String?
    /// 1 (highest) to 4 (none), as in Todoist.
    public var priority: Int
    public var repeats: PlanTaskRepeat
    /// When set, this task is "do `kind` for `chapterID`", and it counts as
    /// done when the chapter's progress says so.
    public var chapterID: String?
    public var qbankModuleID: String?
    public var kind: PlanItemKind?
    /// Dedicated rest break block: excluded from study goals and never carries over.
    public var isBreak: Bool
    /// When a break was started by hand. A break without it is only a planned
    /// placeholder: it never sounds an alarm or opens a screen by itself.
    public var breakStartedAt: Date?
    /// Completion of a task that is not tied to a chapter.
    public var completedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        title: String,
        day: Date?,
        reminderMinutes: Int? = nil,
        durationMinutes: Int? = nil,
        subjectTagID: String? = nil,
        priority: Int = 4,
        repeats: PlanTaskRepeat = .never,
        chapterID: String? = nil,
        qbankModuleID: String? = nil,
        kind: PlanItemKind? = nil,
        isBreak: Bool = false,
        completedAt: Date? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.day = day
        self.reminderMinutes = reminderMinutes
        self.durationMinutes = durationMinutes
        self.subjectTagID = subjectTagID
        self.priority = priority
        self.repeats = repeats
        self.chapterID = chapterID
        self.qbankModuleID = qbankModuleID
        self.kind = kind
        self.isBreak = isBreak
        self.completedAt = completedAt
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        day = try c.decodeIfPresent(Date.self, forKey: .day)
        reminderMinutes = try c.decodeIfPresent(Int.self, forKey: .reminderMinutes)
        durationMinutes = try c.decodeIfPresent(Int.self, forKey: .durationMinutes)
        subjectTagID = try c.decodeIfPresent(String.self, forKey: .subjectTagID)
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 4
        repeats = try c.decodeIfPresent(PlanTaskRepeat.self, forKey: .repeats) ?? .never
        chapterID = try c.decodeIfPresent(String.self, forKey: .chapterID)
        qbankModuleID = try c.decodeIfPresent(String.self, forKey: .qbankModuleID)
        kind = try c.decodeIfPresent(PlanItemKind.self, forKey: .kind)
        isBreak = try c.decodeIfPresent(Bool.self, forKey: .isBreak) ?? false
        breakStartedAt = try c.decodeIfPresent(Date.self, forKey: .breakStartedAt)
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        let decodedCreated = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        createdAt = decodedCreated
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? decodedCreated
    }

    public var isChapterTask: Bool { chapterID != nil && kind != nil }

    /// A break the user has started, so its end should be announced.
    public var isBreakStarted: Bool { isBreak && breakStartedAt != nil }

    /// When the break ends. A started break runs its full length from the moment it was started;
    /// one that hasn't been started ends where the calendar block ends.
    public func breakEndDate(calendar: Calendar = .current) -> Date? {
        guard isBreak else { return nil }
        let minutes = max(5, durationMinutes ?? PlanTask.defaultDuration)
        if let breakStartedAt {
            return breakStartedAt.addingTimeInterval(TimeInterval(minutes * 60))
        }
        guard let day, let start = startMinutes else { return nil }
        return calendar.date(byAdding: .minute, value: start + minutes, to: calendar.startOfDay(for: day))
    }
    public var isQBankModuleTask: Bool { qbankModuleID != nil }

    public static let defaultDuration = 30

    /// Start time in minutes after midnight, when the task has one.
    public var startMinutes: Int? {
        get { reminderMinutes }
        set { reminderMinutes = newValue }
    }

    /// End in minutes after midnight (may pass 24 h), for timed tasks.
    public var endMinutes: Int? {
        guard let start = startMinutes else { return nil }
        return start + max(5, durationMinutes ?? Self.defaultDuration)
    }

    /// The planned start as a date, for timed tasks with a day.
    public func startDate(calendar: Calendar = .current) -> Date? {
        guard let day, let start = startMinutes else { return nil }
        return calendar.date(byAdding: .minute, value: start, to: calendar.startOfDay(for: day))
    }

    /// Done state, reading QBank module or chapter progress for syllabus tasks.
    public func isDone(in progress: PlanProgress) -> Bool {
        if let qbankModuleID { return progress[qbankModule: qbankModuleID].isDone }
        if let chapterID, let kind { return progress[chapterID].isDone(kind) }
        return completedAt != nil
    }

    /// When it was done, for "planned vs done" counts.
    public func doneDate(in progress: PlanProgress) -> Date? {
        if let qbankModuleID { return progress[qbankModule: qbankModuleID].completedAt }
        if let chapterID, let kind { return progress[chapterID].date(for: kind) }
        return completedAt
    }

    /// The next occurrence's day after `day`, for repeating tasks.
    public func nextDay(calendar: Calendar = .current) -> Date? {
        guard let day else { return nil }
        switch repeats {
        case .never:
            return nil
        case .daily:
            return calendar.date(byAdding: .day, value: 1, to: day)
        case .weekly:
            return calendar.date(byAdding: .day, value: 7, to: day)
        case .weekdays:
            var next = calendar.date(byAdding: .day, value: 1, to: day) ?? day
            while calendar.isDateInWeekend(next) {
                next = calendar.date(byAdding: .day, value: 1, to: next) ?? next
            }
            return next
        }
    }
}

public extension PlanTask {
    /// "01 Diarrhea — Video".
    static func chapterTitle(_ chapterName: String, kind: PlanItemKind) -> String {
        "\(chapterName) — \(kind.title)"
    }

    /// "General Principles of Endocrinology — QBank".
    static func qbankModuleTitle(_ moduleTitle: String) -> String {
        "\(moduleTitle) — QBank"
    }
}

public struct PlanTaskList: Codable, Sendable, Equatable {
    public var tasks: [PlanTask]

    public init(tasks: [PlanTask] = []) {
        self.tasks = tasks
    }

    /// Merges another device's list: per task, the newer edit wins.
    public func merged(with other: PlanTaskList) -> PlanTaskList {
        var byID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        for task in other.tasks {
            if let mine = byID[task.id], mine.updatedAt >= task.updatedAt { continue }
            byID[task.id] = task
        }
        return PlanTaskList(tasks: byID.values.sorted { $0.createdAt < $1.createdAt })
    }
}

/// Whether the optional daily planning reminder invites planning Today or Tomorrow.
public enum PlanReminderTargetDay: String, Codable, Sendable, CaseIterable, Identifiable {
    case today
    case tomorrow

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .today: "Plan Today"
        case .tomorrow: "Plan Tomorrow"
        }
    }
}

/// Settings for the planner's notifications. Synced via `PlanRepository`
/// into local AppGroup defaults so each device schedules cleanly.
public struct PlanReminderSettings: Codable, Sendable, Equatable {
    public var morningEnabled: Bool
    public var morningMinutes: Int
    public var eveningEnabled: Bool
    public var eveningMinutes: Int
    public var planPromptEnabled: Bool
    public var planPromptMinutes: Int
    public var planPromptTarget: PlanReminderTargetDay
    public var autoSync: Bool

    public init(
        morningEnabled: Bool = true,
        morningMinutes: Int = 7 * 60,
        eveningEnabled: Bool = true,
        eveningMinutes: Int = 20 * 60 + 30,
        planPromptEnabled: Bool = false,
        planPromptMinutes: Int = 21 * 60,
        planPromptTarget: PlanReminderTargetDay = .tomorrow,
        autoSync: Bool = true
    ) {
        self.morningEnabled = morningEnabled
        self.morningMinutes = morningMinutes
        self.eveningEnabled = eveningEnabled
        self.eveningMinutes = eveningMinutes
        self.planPromptEnabled = planPromptEnabled
        self.planPromptMinutes = planPromptMinutes
        self.planPromptTarget = planPromptTarget
        self.autoSync = autoSync
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PlanReminderSettings()
        morningEnabled = try c.decodeIfPresent(Bool.self, forKey: .morningEnabled) ?? d.morningEnabled
        morningMinutes = try c.decodeIfPresent(Int.self, forKey: .morningMinutes) ?? d.morningMinutes
        eveningEnabled = try c.decodeIfPresent(Bool.self, forKey: .eveningEnabled) ?? d.eveningEnabled
        eveningMinutes = try c.decodeIfPresent(Int.self, forKey: .eveningMinutes) ?? d.eveningMinutes
        planPromptEnabled = try c.decodeIfPresent(Bool.self, forKey: .planPromptEnabled) ?? d.planPromptEnabled
        planPromptMinutes = try c.decodeIfPresent(Int.self, forKey: .planPromptMinutes) ?? d.planPromptMinutes
        planPromptTarget = try c.decodeIfPresent(PlanReminderTargetDay.self, forKey: .planPromptTarget) ?? d.planPromptTarget
        autoSync = try c.decodeIfPresent(Bool.self, forKey: .autoSync) ?? d.autoSync
    }

    private static let key = "vitals.plan.reminders"

    public static func load() -> PlanReminderSettings {
        guard let data = AppGroup.defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(PlanReminderSettings.self, from: data)
        else { return PlanReminderSettings() }
        return value
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            AppGroup.defaults.set(data, forKey: Self.key)
        }
    }
}

/// Where a timed task sits on the day's timeline.
public struct TimelineSlot: Equatable, Sendable {
    public var taskID: String
    /// Minutes after midnight.
    public var start: Int
    public var end: Int
    /// Side-by-side position among overlapping tasks.
    public var column: Int
    public var columns: Int
}

public enum PlanSchedule {
    /// Tasks for `day`: those planned on it, plus (for today) undone tasks
    /// from earlier days, which roll forward as overdue.
    public static func tasks(
        on day: Date,
        in list: PlanTaskList,
        progress: PlanProgress,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [PlanTask] {
        let target = calendar.startOfDay(for: day)
        let today = calendar.startOfDay(for: now)
        return list.tasks.filter { task in
            guard let taskDay = task.day.map(calendar.startOfDay(for:)) else { return false }
            if taskDay == target { return true }
            if target == today, taskDay < today, !task.isBreak, !task.isDone(in: progress) { return true }
            return false
        }
        .sorted { a, b in
            let ad = a.isDone(in: progress), bd = b.isDone(in: progress)
            if ad != bd { return !ad }
            let at = a.reminderMinutes ?? 24 * 60, bt = b.reminderMinutes ?? 24 * 60
            if at != bt { return at < bt }
            return a.priority < b.priority
        }
    }

    /// Tasks planned on exactly `day`, timed ones by start, then untimed.
    public static func planned(on day: Date, in list: PlanTaskList, calendar: Calendar = .current) -> [PlanTask] {
        let target = calendar.startOfDay(for: day)
        return list.tasks
            .filter { $0.day.map(calendar.startOfDay(for:)) == target }
            .sorted { ($0.startMinutes ?? Int.max, $0.priority, $0.createdAt) < ($1.startMinutes ?? Int.max, $1.priority, $1.createdAt) }
    }

    /// Undone tasks from days before today, oldest first.
    public static func overdue(in list: PlanTaskList, progress: PlanProgress, now: Date = Date(), calendar: Calendar = .current) -> [PlanTask] {
        list.tasks
            .filter { isOverdue($0, progress: progress, now: now, calendar: calendar) }
            .sorted { ($0.day ?? .distantPast, $0.startMinutes ?? 0) < ($1.day ?? .distantPast, $1.startMinutes ?? 0) }
    }

    /// Places timed tasks side by side where they overlap, as calendars do.
    ///
    /// Overlap is judged on what is drawn, not just the planned times: a
    /// block is drawn at least `minimumMinutes` tall, and `extents` adds
    /// minutes a task also draws (the blocks of what was studied), so
    /// neighbours never sit on top of each other. A slot's `start` and `end`
    /// stay the planned times.
    public static func timeline(
        _ tasks: [PlanTask],
        minimumMinutes: Int = 0,
        extents: [String: ClosedRange<Int>] = [:]
    ) -> [TimelineSlot] {
        struct Item {
            var slot: TimelineSlot
            var drawStart: Int
            var drawEnd: Int
        }
        let timed = tasks.compactMap { task -> Item? in
            guard let start = task.startMinutes, let end = task.endMinutes else { return nil }
            var drawStart = start
            var drawEnd = max(end, start + minimumMinutes)
            if let extra = extents[task.id] {
                drawStart = min(drawStart, extra.lowerBound)
                drawEnd = max(drawEnd, extra.upperBound)
            }
            return Item(
                slot: TimelineSlot(taskID: task.id, start: start, end: end, column: 0, columns: 1),
                drawStart: drawStart,
                drawEnd: drawEnd
            )
        }
        .sorted { ($0.drawStart, -$0.drawEnd) < ($1.drawStart, -$1.drawEnd) }

        var result: [TimelineSlot] = []
        var cluster: [Item] = []
        var clusterEnd = Int.min
        func closeCluster() {
            let columns = (cluster.map(\.slot.column).max() ?? 0) + 1
            result.append(contentsOf: cluster.map { var s = $0.slot; s.columns = columns; return s })
            cluster = []
        }
        for var item in timed {
            if !cluster.isEmpty, item.drawStart >= clusterEnd {
                closeCluster()
                clusterEnd = Int.min
            }
            // First column whose last block has ended.
            var column = 0
            while cluster.contains(where: { $0.slot.column == column && $0.drawEnd > item.drawStart }) { column += 1 }
            item.slot.column = column
            cluster.append(item)
            clusterEnd = max(clusterEnd, item.drawEnd)
        }
        if !cluster.isEmpty { closeCluster() }
        return result
    }

    public static func isOverdue(_ task: PlanTask, progress: PlanProgress, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let day = task.day, !task.isBreak, !task.isDone(in: progress) else { return false }
        return calendar.startOfDay(for: day) < calendar.startOfDay(for: now)
    }

    /// A day and start minute representing an open slot on the calendar.
    public struct FreeSlot: Equatable, Sendable {
        public var day: Date
        public var startMinutes: Int
        public var durationMinutes: Int

        public init(day: Date, startMinutes: Int, durationMinutes: Int) {
            self.day = day
            self.startMinutes = startMinutes
            self.durationMinutes = durationMinutes
        }
    }

    /// Undone timed tasks scheduled for today whose end time is already in the past.
    public static func missedToday(
        in list: PlanTaskList,
        progress: PlanProgress,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [PlanTask] {
        let today = calendar.startOfDay(for: now)
        return list.tasks
            .filter { task in
                guard !task.isBreak,
                      !task.isDone(in: progress),
                      let day = task.day,
                      calendar.isDate(day, inSameDayAs: today),
                      let startDate = task.startDate(calendar: calendar)
                else { return false }
                let duration = max(5, task.durationMinutes ?? PlanTask.defaultDuration)
                let endDate = startDate.addingTimeInterval(TimeInterval(duration * 60))
                return endDate < now
            }
            .sorted { ($0.startMinutes ?? 0, $0.createdAt) < ($1.startMinutes ?? 0, $1.createdAt) }
    }

    /// Scheduling grid granularity (5 minutes).
    public static let gridStepMinutes = 5

    /// Rounds a minute value to the nearest `step`-minute mark (5 minutes by default).
    public static func snapToGrid(_ minutes: Int, step: Int = gridStepMinutes) -> Int {
        guard step > 1 else { return minutes }
        return Int((Double(minutes) / Double(step)).rounded()) * step
    }

    /// Rounds a minute value up to the next `step`-minute mark (5 minutes by default).
    public static func ceilToGrid(_ minutes: Int, step: Int = gridStepMinutes) -> Int {
        guard step > 1, minutes > 0 else { return max(0, minutes) }
        return ((minutes + step - 1) / step) * step
    }

    /// Rounds seconds into a day up to the next `step`-minute mark in minutes.
    public static func ceilSecondsToGridMinutes(_ seconds: Int, step: Int = gridStepMinutes) -> Int {
        guard seconds > 0 else { return 0 }
        let safeStep = max(1, step)
        let unit = safeStep * 60
        return ((seconds + unit - 1) / unit) * safeStep
    }

    public struct CalendarTimeChange: Equatable, Sendable {
        public var taskID: String
        public var day: Date?
        public var startMinutes: Int
        public var durationMinutes: Int

        public init(taskID: String, day: Date? = nil, startMinutes: Int, durationMinutes: Int) {
            self.taskID = taskID
            self.day = day
            self.startMinutes = startMinutes
            self.durationMinutes = durationMinutes
        }
    }

    /// Finds the earliest non-overlapping slot within `[studyStartMinutes, studyEndMinutes]`
    /// starting at `now` (rounded up to 5-minute increments).
    public static func nextFreeSlot(
        durationMinutes: Int,
        existing: [PlanTask],
        studyStartMinutes: Int = 8 * 60,
        studyEndMinutes: Int = 24 * 60,
        after now: Date = Date(),
        calendar: Calendar = .current
    ) -> FreeSlot {
        let probe = PlanTask(title: "", day: now, durationMinutes: durationMinutes)
        return rescheduleToFreeTime(
            [probe],
            allTasks: existing,
            studyStartMinutes: studyStartMinutes,
            studyEndMinutes: studyEndMinutes,
            now: now,
            calendar: calendar
        )[probe.id] ?? FreeSlot(day: calendar.startOfDay(for: now), startMinutes: studyStartMinutes, durationMinutes: durationMinutes)
    }

    /// Assigns each target task to the earliest consecutive non-overlapping open slot
    /// relative to `now`, within the user's configured `[studyStartMinutes, studyEndMinutes]`
    /// window (default 8:00 AM – 12:00 AM). Rolls into subsequent days if today is full.
    public static func rescheduleToFreeTime(
        _ targets: [PlanTask],
        allTasks: [PlanTask],
        studyStartMinutes: Int = 8 * 60,
        studyEndMinutes: Int = 24 * 60,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [String: FreeSlot] {
        guard !targets.isEmpty else { return [:] }
        let startMin = max(0, min(23 * 60 + 55, studyStartMinutes))
        let endMin = max(startMin + 30, min(28 * 60, studyEndMinutes))

        // Round `now` up to the next 5-minute boundary.
        let todayStart = calendar.startOfDay(for: now)
        let secondsIntoDay = max(0, Int(now.timeIntervalSince(todayStart)))
        let roundedGridMin = ceilSecondsToGridMinutes(secondsIntoDay)
        let earliestStart = todayStart.addingTimeInterval(TimeInterval(roundedGridMin * 60))

        let targetIDs = Set(targets.map(\.id))
        var occupied: [(start: Date, end: Date)] = allTasks.compactMap { task in
            guard !targetIDs.contains(task.id),
                  let start = task.startDate(calendar: calendar)
            else { return nil }
            let duration = max(5, task.durationMinutes ?? PlanTask.defaultDuration)
            return (start, start.addingTimeInterval(TimeInterval(duration * 60)))
        }
        occupied.sort { $0.start < $1.start }

        let orderedTargets = targets.sorted {
            ($0.day ?? .distantPast, $0.startMinutes ?? Int.max, $0.priority, $0.createdAt)
                < ($1.day ?? .distantPast, $1.startMinutes ?? Int.max, $1.priority, $1.createdAt)
        }

        var assignments: [String: FreeSlot] = [:]

        for task in orderedTargets {
            let durationMin = max(5, task.durationMinutes ?? PlanTask.defaultDuration)
            let durationSec = TimeInterval(durationMin * 60)
            var placed: FreeSlot?

            // Include dayOffset -1 in case `studyEndMinutes > 1440` and `now` is after midnight.
            for dayOffset in -1...14 {
                guard let baseDay = calendar.date(byAdding: .day, value: dayOffset, to: todayStart) else { continue }
                let windowStart = baseDay.addingTimeInterval(TimeInterval(startMin * 60))
                let windowEnd = baseDay.addingTimeInterval(TimeInterval(endMin * 60))
                guard windowEnd > earliestStart else { continue }

                var cursor = max(windowStart, earliestStart)
                // If duration exceeds the whole window, allow starting at windowStart when empty.
                let effectiveDuration = min(durationSec, windowEnd.timeIntervalSince(windowStart))

                while cursor.addingTimeInterval(effectiveDuration) <= windowEnd {
                    let candidateEnd = cursor.addingTimeInterval(durationSec)
                    if let blocker = occupied.first(where: { $0.start < candidateEnd && $0.end > cursor }) {
                        // Advance past blocker rounded up to the next 5-minute mark.
                        let nextDay = calendar.startOfDay(for: blocker.end)
                        let secs = max(0, Int(blocker.end.timeIntervalSince(nextDay).rounded(.up)))
                        let min5 = ceilSecondsToGridMinutes(secs)
                        let nextCursor = nextDay.addingTimeInterval(TimeInterval(min5 * 60))
                        cursor = max(nextCursor, cursor.addingTimeInterval(5 * 60))
                    } else {
                        let slotDay = calendar.startOfDay(for: cursor)
                        let startMinute = Int((cursor.timeIntervalSince(slotDay) / 60).rounded())
                        placed = FreeSlot(day: slotDay, startMinutes: startMinute, durationMinutes: durationMin)
                        occupied.append((cursor, candidateEnd))
                        occupied.sort { $0.start < $1.start }
                        break
                    }
                }
                if placed != nil { break }
            }

            if let placed {
                assignments[task.id] = placed
            } else {
                let tomorrow = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart
                let fallbackStart = tomorrow.addingTimeInterval(TimeInterval(startMin * 60))
                occupied.append((fallbackStart, fallbackStart.addingTimeInterval(durationSec)))
                assignments[task.id] = FreeSlot(day: tomorrow, startMinutes: startMin, durationMinutes: durationMin)
            }
        }

        return assignments
    }

    /// Assigns `targets` into non-overlapping free slots starting on `day` (or rolling forward
    /// if `day` is full). When `day` is today, slots never begin before `now`.
    public static func rescheduleToDay(
        _ targets: [PlanTask],
        day: Date,
        allTasks: [PlanTask],
        studyStartMinutes: Int = 8 * 60,
        studyEndMinutes: Int = 24 * 60,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [String: FreeSlot] {
        let startOfTarget = calendar.startOfDay(for: day)
        let startMin = max(0, min(23 * 60 + 55, studyStartMinutes))
        let dayStartBoundary = startOfTarget.addingTimeInterval(TimeInterval(startMin * 60))
        let effectiveNow = calendar.isDate(startOfTarget, inSameDayAs: now)
            ? max(now, dayStartBoundary)
            : dayStartBoundary
        return rescheduleToFreeTime(
            targets,
            allTasks: allTasks,
            studyStartMinutes: studyStartMinutes,
            studyEndMinutes: studyEndMinutes,
            now: effectiveNow,
            calendar: calendar
        )
    }

    private static func splitMidnight(
        _ minuteOffset: Int,
        baseDay: Date,
        calendar: Calendar
    ) -> (day: Date?, startMinutes: Int) {
        if minuteOffset < 24 * 60 {
            return (nil, max(0, minuteOffset))
        }
        let dayOffset = minuteOffset / (24 * 60)
        let wrappedStart = minuteOffset % (24 * 60)
        let wrappedDay = calendar.date(byAdding: .day, value: dayOffset, to: baseDay) ?? baseDay
        return (wrappedDay, wrappedStart)
    }

    private static func completedAnchors(
        startingOn targetDay: Date,
        excludingTaskID: String,
        allTasks: [PlanTask],
        progress: PlanProgress,
        calendar: Calendar
    ) -> [(start: Int, end: Int)] {
        let nextDay = calendar.date(byAdding: .day, value: 1, to: targetDay) ?? targetDay
        return allTasks
            .compactMap { task -> (start: Int, end: Int)? in
                guard task.id != excludingTaskID,
                      task.isDone(in: progress),
                      let taskDay = task.day,
                      let start = task.startMinutes
                else { return nil }
                let offset: Int
                if calendar.isDate(taskDay, inSameDayAs: targetDay) {
                    offset = 0
                } else if calendar.isDate(taskDay, inSameDayAs: nextDay) {
                    offset = 24 * 60
                } else {
                    return nil
                }
                let dur = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
                return (start + offset, start + offset + dur)
            }
            .sorted { $0.start < $1.start }
    }

    private static func advancePastAnchors(
        _ candidate: Int,
        duration: Int,
        anchors: [(start: Int, end: Int)]
    ) -> Int {
        var cur = max(0, candidate)
        let maxStart = max(0, 48 * 60 - duration)
        var didAdvance = true
        while didAdvance {
            didAdvance = false
            for anchor in anchors where cur < anchor.end && (cur + duration) > anchor.start {
                cur = ceilToGrid(anchor.end)
                didAdvance = true
                break
            }
        }
        return min(maxStart, cur)
    }

    private static func retreatBeforeAnchors(
        _ candidate: Int,
        duration: Int,
        anchors: [(start: Int, end: Int)]
    ) -> Int {
        var cur = max(0, candidate)
        var didRetreat = true
        while didRetreat {
            didRetreat = false
            for anchor in anchors.reversed() where cur < anchor.end && (cur + duration) > anchor.start {
                let raw = anchor.start - duration
                if raw >= 0 {
                    cur = (raw / gridStepMinutes) * gridStepMinutes
                    didRetreat = true
                    break
                } else {
                    return advancePastAnchors(ceilToGrid(anchor.end), duration: duration, anchors: anchors)
                }
            }
        }
        return max(0, cur)
    }

    /// Dynamically reflows timed undone tasks and breaks on `day` after moving or resizing `editedTaskID`.
    /// Ignores study hours (8 AM – 12 AM) so items adjust seamlessly across the full clock (including midnight).
    /// - Following undone tasks & breaks cascade by the edited item's end-time delta so they close gaps
    ///   when moved/resized earlier and shift down without overlap when moved/resized later.
    /// - Earlier undone tasks & breaks stay put unless pushed earlier to prevent overlap, except when
    ///   `allowReorder` is enabled and the dragged item crosses a neighbor's midpoint (reordering
    ///   and packing with zero gap).
    /// - Completed items remain anchored at their existing times.
    private static func reflowAfterEditCore(
        editedTaskID: String,
        oldStartMinutes: Int,
        oldDurationMinutes: Int,
        newStartMinutes: Int,
        newDurationMinutes: Int,
        day: Date,
        allTasks: [PlanTask],
        progress: PlanProgress,
        allowReorder: Bool = false,
        calendar: Calendar = .current
    ) -> [String: CalendarTimeChange] {
        let oldDur = max(gridStepMinutes, oldDurationMinutes)
        let oldEnd = oldStartMinutes + oldDur
        let newDur = max(gridStepMinutes, snapToGrid(newDurationMinutes))
        let clampedNewStart = max(0, min(24 * 60 - gridStepMinutes, snapToGrid(newStartMinutes)))
        let newEnd = clampedNewStart + newDur

        let targetDay = calendar.startOfDay(for: day)
        let editedOriginal = allTasks.first(where: { $0.id == editedTaskID })
        let editedPriority = editedOriginal?.priority ?? 4
        let editedCreated = editedOriginal?.createdAt ?? .distantPast

        let anchors = completedAnchors(
            startingOn: targetDay,
            excludingTaskID: editedTaskID,
            allTasks: allTasks,
            progress: progress,
            calendar: calendar
        )

        let others = allTasks
            .filter { task in
                guard task.id != editedTaskID,
                      !task.isDone(in: progress),
                      let taskDay = task.day,
                      calendar.isDate(taskDay, inSameDayAs: targetDay),
                      task.startMinutes != nil
                else { return false }
                return true
            }
            .sorted { a, b in
                let asStart = a.startMinutes ?? 0
                let bsStart = b.startMinutes ?? 0
                if asStart != bsStart { return asStart < bsStart }
                if a.priority != b.priority { return a.priority < b.priority }
                if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                return a.id < b.id
            }

        var before: [PlanTask] = []
        var after: [PlanTask] = []
        for task in others {
            let s = task.startMinutes ?? 0
            let isBefore: Bool
            if s != oldStartMinutes {
                isBefore = s < oldStartMinutes
            } else if task.priority != editedPriority {
                isBefore = task.priority < editedPriority
            } else if task.createdAt != editedCreated {
                isBefore = task.createdAt < editedCreated
            } else {
                isBefore = task.id < editedTaskID
            }
            if isBefore {
                before.append(task)
            } else {
                after.append(task)
            }
        }

        var changes: [String: CalendarTimeChange] = [:]

        // Reorder branch: direct drag past a neighbor's midpoint swaps order and packs tightly.
        if allowReorder && clampedNewStart != oldStartMinutes {
            if clampedNewStart > oldStartMinutes {
                var passedCount = 0
                for task in after {
                    let s = task.startMinutes ?? 0
                    let d = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
                    if clampedNewStart >= s + d / 2 {
                        passedCount += 1
                    } else {
                        break
                    }
                }
                if passedCount > 0 {
                    let passedAfter = Array(after.prefix(passedCount))
                    let remainingAfter = Array(after.dropFirst(passedCount))
                    let lastPassed = passedAfter[passedAfter.count - 1]
                    let lastPassedEnd = (lastPassed.startMinutes ?? 0) + max(gridStepMinutes, lastPassed.durationMinutes ?? PlanTask.defaultDuration)

                    var cursor = max(0, oldStartMinutes)
                    for task in passedAfter {
                        let tStart = task.startMinutes ?? 0
                        let d = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
                        let placed = advancePastAnchors(cursor, duration: d, anchors: anchors)
                        let split = splitMidnight(placed, baseDay: targetDay, calendar: calendar)
                        if split.day != nil || split.startMinutes != tStart {
                            changes[task.id] = CalendarTimeChange(taskID: task.id, day: split.day, startMinutes: split.startMinutes, durationMinutes: d)
                        }
                        cursor = placed + d
                    }

                    let rawEditedStart = (remainingAfter.isEmpty && clampedNewStart > lastPassedEnd)
                        ? max(cursor, clampedNewStart)
                        : cursor
                    let placedEdited = advancePastAnchors(rawEditedStart, duration: newDur, anchors: anchors)
                    let editedSplit = splitMidnight(placedEdited, baseDay: targetDay, calendar: calendar)
                    changes[editedTaskID] = CalendarTimeChange(taskID: editedTaskID, day: editedSplit.day, startMinutes: editedSplit.startMinutes, durationMinutes: newDur)
                    cursor = placedEdited + newDur

                    let spanDelta = cursor - lastPassedEnd
                    for task in remainingAfter {
                        let tStart = task.startMinutes ?? 0
                        let tDur = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
                        let shifted = max(0, snapToGrid(tStart + spanDelta))
                        let placed = advancePastAnchors(max(shifted, cursor), duration: tDur, anchors: anchors)
                        let split = splitMidnight(placed, baseDay: targetDay, calendar: calendar)
                        if split.day != nil || split.startMinutes != tStart {
                            changes[task.id] = CalendarTimeChange(taskID: task.id, day: split.day, startMinutes: split.startMinutes, durationMinutes: tDur)
                        }
                        cursor = placed + tDur
                    }
                    return changes
                }
            } else {
                if let idx = before.firstIndex(where: { task in
                    let s = task.startMinutes ?? 0
                    let d = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
                    return clampedNewStart < s + d / 2
                }) {
                    let crossedBefore = Array(before[idx...])
                    let firstCrossedStart = crossedBefore[0].startMinutes ?? 0

                    if idx == 0 && clampedNewStart + newDur <= firstCrossedStart {
                        let editedStart = retreatBeforeAnchors(clampedNewStart, duration: newDur, anchors: anchors)
                        changes[editedTaskID] = CalendarTimeChange(taskID: editedTaskID, startMinutes: editedStart, durationMinutes: newDur)
                        let beforeEnd = before.last.map { ($0.startMinutes ?? 0) + max(gridStepMinutes, $0.durationMinutes ?? PlanTask.defaultDuration) } ?? 0
                        var cursor = max(beforeEnd, editedStart + newDur)
                        for task in after {
                            let tStart = task.startMinutes ?? 0
                            let tDur = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
                            let shifted = max(0, snapToGrid(tStart - oldDur))
                            let placed = advancePastAnchors(max(shifted, cursor), duration: tDur, anchors: anchors)
                            let split = splitMidnight(placed, baseDay: targetDay, calendar: calendar)
                            if split.day != nil || split.startMinutes != tStart {
                                changes[task.id] = CalendarTimeChange(taskID: task.id, day: split.day, startMinutes: split.startMinutes, durationMinutes: tDur)
                            }
                            cursor = placed + tDur
                        }
                        return changes
                    } else {
                        let placedEdited = advancePastAnchors(firstCrossedStart, duration: newDur, anchors: anchors)
                        let editedSplit = splitMidnight(placedEdited, baseDay: targetDay, calendar: calendar)
                        changes[editedTaskID] = CalendarTimeChange(taskID: editedTaskID, day: editedSplit.day, startMinutes: editedSplit.startMinutes, durationMinutes: newDur)
                        var cursor = placedEdited + newDur
                        for task in crossedBefore {
                            let tStart = task.startMinutes ?? 0
                            let tDur = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
                            let placed = advancePastAnchors(cursor, duration: tDur, anchors: anchors)
                            let split = splitMidnight(placed, baseDay: targetDay, calendar: calendar)
                            if split.day != nil || split.startMinutes != tStart {
                                changes[task.id] = CalendarTimeChange(taskID: task.id, day: split.day, startMinutes: split.startMinutes, durationMinutes: tDur)
                            }
                            cursor = placed + tDur
                        }
                        let spanDelta = cursor - oldEnd
                        for task in after {
                            let tStart = task.startMinutes ?? 0
                            let tDur = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
                            let shifted = max(0, snapToGrid(tStart + spanDelta))
                            let placed = advancePastAnchors(max(shifted, cursor), duration: tDur, anchors: anchors)
                            let split = splitMidnight(placed, baseDay: targetDay, calendar: calendar)
                            if split.day != nil || split.startMinutes != tStart {
                                changes[task.id] = CalendarTimeChange(taskID: task.id, day: split.day, startMinutes: split.startMinutes, durationMinutes: tDur)
                            }
                            cursor = placed + tDur
                        }
                        return changes
                    }
                }
            }
        }

        // Shift / Cascade branch: edited item moves/resizes cleanly; following tasks & breaks shift by end delta
        // and earlier items push up only if overlapped.
        changes[editedTaskID] = CalendarTimeChange(
            taskID: editedTaskID,
            startMinutes: clampedNewStart,
            durationMinutes: newDur
        )

        let deltaStart = clampedNewStart - oldStartMinutes
        let deltaEnd = newEnd - oldEnd

        var prevEnd = newEnd
        for task in after {
            let tStart = task.startMinutes ?? 0
            let tDur = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
            let shifted = max(0, snapToGrid(tStart + deltaEnd))
            let placed = advancePastAnchors(max(shifted, prevEnd), duration: tDur, anchors: anchors)
            let split = splitMidnight(placed, baseDay: targetDay, calendar: calendar)
            if split.day != nil || split.startMinutes != tStart {
                changes[task.id] = CalendarTimeChange(taskID: task.id, day: split.day, startMinutes: split.startMinutes, durationMinutes: tDur)
            }
            prevEnd = placed + tDur
        }

        if deltaStart < 0 {
            var nextStart = clampedNewStart
            for task in before.reversed() {
                let tStart = task.startMinutes ?? 0
                let tDur = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
                let tEnd = tStart + tDur
                guard tEnd > nextStart else { break }
                let placed = retreatBeforeAnchors(max(0, nextStart - tDur), duration: tDur, anchors: anchors)
                let split = splitMidnight(placed, baseDay: targetDay, calendar: calendar)
                if split.day != nil || split.startMinutes != tStart {
                    changes[task.id] = CalendarTimeChange(taskID: task.id, day: split.day, startMinutes: split.startMinutes, durationMinutes: tDur)
                }
                nextStart = placed
            }
        }

        return changes
    }

    /// Dynamically pushes colliding/following undone tasks & breaks down when a new item is inserted
    /// on the fly at `[startMinutes, startMinutes + durationMinutes)`, ignoring study hours.
    private static func reflowAfterInsertCore(
        insertedTaskID: String,
        startMinutes: Int,
        durationMinutes: Int,
        day: Date,
        allTasks: [PlanTask],
        progress: PlanProgress,
        calendar: Calendar = .current
    ) -> [String: CalendarTimeChange] {
        let targetDay = calendar.startOfDay(for: day)
        let newDur = max(gridStepMinutes, ceilToGrid(durationMinutes))
        let insertedStart = max(0, min(24 * 60 - gridStepMinutes, snapToGrid(startMinutes)))

        var changes: [String: CalendarTimeChange] = [
            insertedTaskID: CalendarTimeChange(
                taskID: insertedTaskID,
                day: nil,
                startMinutes: insertedStart,
                durationMinutes: newDur
            )
        ]

        let anchors = completedAnchors(
            startingOn: targetDay,
            excludingTaskID: insertedTaskID,
            allTasks: allTasks,
            progress: progress,
            calendar: calendar
        )

        let undone = allTasks
            .filter { task in
                guard task.id != insertedTaskID,
                      !task.isDone(in: progress),
                      let taskDay = task.day,
                      calendar.isDate(taskDay, inSameDayAs: targetDay),
                      task.startMinutes != nil
                else { return false }
                return true
            }
            .sorted { a, b in
                let asStart = a.startMinutes ?? 0
                let bsStart = b.startMinutes ?? 0
                if asStart != bsStart { return asStart < bsStart }
                if a.priority != b.priority { return a.priority < b.priority }
                if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                return a.id < b.id
            }

        var cursor = insertedStart + newDur
        for task in undone {
            let tStart = task.startMinutes ?? 0
            let tDur = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
            let tEnd = tStart + tDur
            if tEnd <= insertedStart {
                continue
            }
            if tStart < cursor {
                let placed = advancePastAnchors(cursor, duration: tDur, anchors: anchors)
                let split = splitMidnight(placed, baseDay: targetDay, calendar: calendar)
                if split.day != nil || split.startMinutes != tStart {
                    changes[task.id] = CalendarTimeChange(
                        taskID: task.id,
                        day: split.day,
                        startMinutes: split.startMinutes,
                        durationMinutes: tDur
                    )
                }
                cursor = placed + tDur
            } else {
                cursor = max(cursor, tEnd)
            }
        }

        return changes
    }

    /// Dynamically adjusts following undone tasks & breaks when `taskID` finishes earlier or later
    /// than planned (`actualEndMinutes`), updating its duration and cascading the delta across the
    /// full clock (ignoring study hours 8 AM – 12 AM; completed items stay anchored).
    private static func reflowAfterActualEndCore(
        taskID: String,
        actualEndMinutes: Int,
        actualStartMinutes: Int? = nil,
        day: Date,
        allTasks: [PlanTask],
        progress: PlanProgress,
        calendar: Calendar = .current
    ) -> [String: CalendarTimeChange] {
        let targetDay = calendar.startOfDay(for: day)
        guard let targetTask = allTasks.first(where: { task in
            task.id == taskID
                && task.day.map { calendar.isDate($0, inSameDayAs: targetDay) } == true
        }),
        let oldStart = targetTask.startMinutes else {
            return [:]
        }

        let oldDur = max(gridStepMinutes, targetTask.durationMinutes ?? PlanTask.defaultDuration)
        let oldEnd = oldStart + oldDur
        let newStart = actualStartMinutes.map { max(0, min(24 * 60 - gridStepMinutes, snapToGrid($0))) } ?? oldStart
        let snappedEnd = max(newStart + gridStepMinutes, ceilToGrid(actualEndMinutes))
        let newDur = max(gridStepMinutes, snappedEnd - newStart)
        let deltaEnd = snappedEnd - oldEnd

        if newStart == oldStart && newDur == oldDur {
            return [:]
        }

        let anchors = completedAnchors(
            startingOn: targetDay,
            excludingTaskID: taskID,
            allTasks: allTasks,
            progress: progress,
            calendar: calendar
        )

        let targetPriority = targetTask.priority
        let targetCreated = targetTask.createdAt
        let after = allTasks
            .filter { task in
                guard task.id != taskID,
                      !task.isDone(in: progress),
                      let taskDay = task.day,
                      calendar.isDate(taskDay, inSameDayAs: targetDay),
                      let s = task.startMinutes
                else { return false }
                if s != oldStart { return s > oldStart }
                if task.priority != targetPriority { return task.priority > targetPriority }
                if task.createdAt != targetCreated { return task.createdAt > targetCreated }
                return task.id > taskID
            }
            .sorted { a, b in
                let asStart = a.startMinutes ?? 0
                let bsStart = b.startMinutes ?? 0
                if asStart != bsStart { return asStart < bsStart }
                if a.priority != b.priority { return a.priority < b.priority }
                if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                return a.id < b.id
            }

        var changes: [String: CalendarTimeChange] = [
            taskID: CalendarTimeChange(
                taskID: taskID,
                day: nil,
                startMinutes: newStart,
                durationMinutes: newDur
            )
        ]

        var prevEnd = snappedEnd
        for other in after {
            let tStart = other.startMinutes ?? 0
            let tDur = max(gridStepMinutes, other.durationMinutes ?? PlanTask.defaultDuration)
            let shifted = max(0, snapToGrid(tStart + deltaEnd))
            let placed = advancePastAnchors(max(shifted, prevEnd), duration: tDur, anchors: anchors)
            let split = splitMidnight(placed, baseDay: targetDay, calendar: calendar)
            if split.day != nil || split.startMinutes != tStart {
                changes[other.id] = CalendarTimeChange(
                    taskID: other.id,
                    day: split.day,
                    startMinutes: split.startMinutes,
                    durationMinutes: tDur
                )
            }
            prevEnd = placed + tDur
        }

        return changes
    }


    // MARK: Cross-midnight cascade and completion reflow

    /// Dynamically moves the following undone items when `editedTaskID` is moved or resized,
    /// carrying the shift into the next days' tasks as well (see `cascadeAcrossDays`).
    public static func reflowAfterEdit(
        editedTaskID: String,
        oldStartMinutes: Int,
        oldDurationMinutes: Int,
        newStartMinutes: Int,
        newDurationMinutes: Int,
        day: Date,
        allTasks: [PlanTask],
        progress: PlanProgress,
        allowReorder: Bool = false,
        calendar: Calendar = .current
    ) -> [String: CalendarTimeChange] {
        let core = reflowAfterEditCore(
            editedTaskID: editedTaskID,
            oldStartMinutes: oldStartMinutes,
            oldDurationMinutes: oldDurationMinutes,
            newStartMinutes: newStartMinutes,
            newDurationMinutes: newDurationMinutes,
            day: day,
            allTasks: allTasks,
            progress: progress,
            allowReorder: allowReorder,
            calendar: calendar
        )
        return cascadeAcrossDays(
            core, startDay: day, allTasks: allTasks, progress: progress,
            includingIDs: [editedTaskID], calendar: calendar
        )
    }

    /// Like the core insert reflow, plus the carry into following days.
    public static func reflowAfterInsert(
        insertedTaskID: String,
        startMinutes: Int,
        durationMinutes: Int,
        day: Date,
        allTasks: [PlanTask],
        progress: PlanProgress,
        calendar: Calendar = .current
    ) -> [String: CalendarTimeChange] {
        let core = reflowAfterInsertCore(
            insertedTaskID: insertedTaskID,
            startMinutes: startMinutes,
            durationMinutes: durationMinutes,
            day: day,
            allTasks: allTasks,
            progress: progress,
            calendar: calendar
        )
        return cascadeAcrossDays(
            core, startDay: day, allTasks: allTasks, progress: progress,
            includingIDs: [insertedTaskID], calendar: calendar
        )
    }

    /// Like the core actual-end reflow, plus the carry into following days.
    public static func reflowAfterActualEnd(
        taskID: String,
        actualEndMinutes: Int,
        actualStartMinutes: Int? = nil,
        day: Date,
        allTasks: [PlanTask],
        progress: PlanProgress,
        calendar: Calendar = .current
    ) -> [String: CalendarTimeChange] {
        let core = reflowAfterActualEndCore(
            taskID: taskID,
            actualEndMinutes: actualEndMinutes,
            actualStartMinutes: actualStartMinutes,
            day: day,
            allTasks: allTasks,
            progress: progress,
            calendar: calendar
        )
        return cascadeAcrossDays(
            core, startDay: day, allTasks: allTasks, progress: progress,
            includingIDs: [taskID], calendar: calendar
        )
    }

    /// The reflow functions only know one day. After one of them has moved the tail of `startDay`,
    /// this carries the same shift into the undone tasks on the days after it:
    /// - the tail got later (or spilled past midnight): later-day tasks that now overlap move down;
    /// - the tail got earlier: later-day tasks packed right behind it (gaps of 10 minutes or less)
    ///   follow it up, and the chain stops at the first real gap.
    public static func cascadeAcrossDays(
        _ changes: [String: CalendarTimeChange],
        startDay: Date,
        allTasks: [PlanTask],
        progress: PlanProgress,
        includingIDs: Set<String>,
        calendar: Calendar = .current
    ) -> [String: CalendarTimeChange] {
        guard !changes.isEmpty else { return changes }
        let base = calendar.startOfDay(for: startDay)
        func dayIndex(_ date: Date) -> Int {
            calendar.dateComponents([.day], from: base, to: calendar.startOfDay(for: date)).day ?? 0
        }

        var oldTailEnd = Int.min
        var newTailEnd = Int.min
        var later: [(task: PlanTask, start: Int, duration: Int)] = []
        for task in allTasks {
            guard let day = task.day, let start = task.startMinutes else { continue }
            let index = dayIndex(day)
            let duration = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
            if index == 0 {
                guard includingIDs.contains(task.id) || !task.isDone(in: progress) else { continue }
                oldTailEnd = max(oldTailEnd, start + duration)
                if let change = changes[task.id] {
                    let changedIndex = change.day.map(dayIndex) ?? 0
                    newTailEnd = max(newTailEnd, changedIndex * 24 * 60 + change.startMinutes + change.durationMinutes)
                } else {
                    newTailEnd = max(newTailEnd, start + duration)
                }
            } else if index > 0, !task.isDone(in: progress), !includingIDs.contains(task.id), changes[task.id] == nil {
                later.append((task, index * 24 * 60 + start, duration))
            }
        }
        guard oldTailEnd != Int.min, !later.isEmpty else { return changes }
        guard max(oldTailEnd, newTailEnd) >= 24 * 60 - 10 else { return changes }
        let delta = newTailEnd - oldTailEnd
        guard delta != 0 else { return changes }

        later.sort {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.task.priority != $1.task.priority { return $0.task.priority < $1.task.priority }
            if $0.task.createdAt != $1.task.createdAt { return $0.task.createdAt < $1.task.createdAt }
            return $0.task.id < $1.task.id
        }

        var result = changes
        var previousOldEnd = oldTailEnd
        var previousNewEnd = newTailEnd
        var chained = true
        for item in later {
            let gap = item.start - previousOldEnd
            var newStart = item.start
            if delta < 0 {
                if chained, gap <= 10 {
                    newStart = min(item.start, previousNewEnd + max(0, gap))
                } else {
                    chained = false
                    newStart = max(item.start, previousNewEnd)
                }
            } else {
                newStart = max(item.start, previousNewEnd)
            }
            newStart = max(0, ceilToGrid(newStart))
            if newStart != item.start {
                let dayOffset = newStart / (24 * 60)
                result[item.task.id] = CalendarTimeChange(
                    taskID: item.task.id,
                    day: calendar.date(byAdding: .day, value: dayOffset, to: base),
                    startMinutes: newStart % (24 * 60),
                    durationMinutes: item.duration
                )
            }
            previousOldEnd = item.start + item.duration
            previousNewEnd = newStart + item.duration
        }
        return result
    }

    /// A task was finished at `actualEnd` (having been worked on since `actualStart`).
    ///
    /// - Finished before its planned start: its block moves to when it really happened, and every
    ///   undone task planned after the old slot moves up by the slot's length (never before now).
    /// - Finished early inside its slot: the block shrinks to the real end and the rest move up.
    /// - Finished late: the block grows to the real end and the rest move down.
    ///
    /// Works in minutes from the start of today so it follows tasks across days.
    public static func reflowAfterCompletion(
        taskID: String,
        actualStart: Date,
        actualEnd: Date,
        allTasks: [PlanTask],
        progress: PlanProgress,
        now: Date = Date(),
        keepDuration: Bool = false,
        calendar: Calendar = .current
    ) -> [String: CalendarTimeChange] {
        let base = calendar.startOfDay(for: now)
        func dayIndex(_ date: Date) -> Int {
            calendar.dateComponents([.day], from: base, to: calendar.startOfDay(for: date)).day ?? 0
        }
        func minutes(_ date: Date) -> Int { Int((date.timeIntervalSince(base) / 60).rounded(.down)) }
        func floorGrid(_ value: Int) -> Int {
            Int((Double(value) / Double(gridStepMinutes)).rounded(.down)) * gridStepMinutes
        }
        func ceilGrid(_ value: Int) -> Int {
            Int((Double(value) / Double(gridStepMinutes)).rounded(.up)) * gridStepMinutes
        }
        func place(_ absolute: Int) -> (day: Date?, start: Int) {
            let offset = Int((Double(absolute) / Double(24 * 60)).rounded(.down))
            let start = absolute - offset * 24 * 60
            return (calendar.date(byAdding: .day, value: offset, to: base), start)
        }

        guard let target = allTasks.first(where: { $0.id == taskID }),
              let targetDay = target.day,
              let targetStart = target.startMinutes
        else { return [:] }

        let oldStart = dayIndex(targetDay) * 24 * 60 + targetStart
        let oldDuration = max(gridStepMinutes, target.durationMinutes ?? PlanTask.defaultDuration)
        let oldEnd = oldStart + oldDuration
        let rawEnd = minutes(actualEnd)
        let finishedEarlierThanPlanned = rawEnd < oldStart

        let newStart: Int
        let newEnd: Int
        if keepDuration {
            // No timer ran: the block keeps its planned length and ends when it was ticked.
            newEnd = max(oldDuration, ceilGrid(rawEnd))
            newStart = newEnd - oldDuration
        } else {
            newStart = finishedEarlierThanPlanned
                ? min(floorGrid(minutes(actualStart)), floorGrid(rawEnd) - gridStepMinutes)
                : oldStart
            newEnd = max(newStart + gridStepMinutes, ceilGrid(rawEnd))
        }
        let newDuration = newEnd - newStart
        let vacated = newEnd <= oldStart
        let shift = vacated ? -oldDuration : newEnd - oldEnd
        if !vacated, newStart == oldStart, newDuration == oldDuration { return [:] }

        let placed = place(newStart)
        var changes: [String: CalendarTimeChange] = [
            taskID: CalendarTimeChange(
                taskID: taskID,
                day: placed.day,
                startMinutes: placed.start,
                durationMinutes: newDuration
            )
        ]

        struct Item { var task: PlanTask; var start: Int; var duration: Int }
        var before: [Item] = []
        var after: [Item] = []
        for task in allTasks {
            guard task.id != taskID,
                  !task.isDone(in: progress),
                  let day = task.day,
                  let start = task.startMinutes
            else { continue }
            let item = Item(
                task: task,
                start: dayIndex(day) * 24 * 60 + start,
                duration: max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
            )
            if item.start > oldStart || (item.start == oldStart && task.id > taskID) {
                after.append(item)
            } else {
                before.append(item)
            }
        }
        after.sort {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.task.priority != $1.task.priority { return $0.task.priority < $1.task.priority }
            if $0.task.createdAt != $1.task.createdAt { return $0.task.createdAt < $1.task.createdAt }
            return $0.task.id < $1.task.id
        }

        let nowCeil = ceilGrid(minutes(now))
        var previousEnd = max(nowCeil, newEnd)
        for item in before where item.start + item.duration > nowCeil {
            previousEnd = max(previousEnd, item.start + item.duration)
        }
        for item in after {
            let landing = max(ceilGrid(item.start + shift), previousEnd)
            if landing != item.start {
                let spot = place(landing)
                changes[item.task.id] = CalendarTimeChange(
                    taskID: item.task.id,
                    day: spot.day,
                    startMinutes: spot.start,
                    durationMinutes: item.duration
                )
            }
            previousEnd = landing + item.duration
        }
        return changes
    }

    /// Dynamically extends a running task when its duration increases past its planned end (overtime
    /// or timer extension) and shifts following undone tasks & breaks down, ignoring study hours.
    public static func reflowForOvertime(
        taskID: String,
        newDurationMinutes: Int,
        day: Date,
        allTasks: [PlanTask],
        progress: PlanProgress,
        calendar: Calendar = .current
    ) -> [String: CalendarTimeChange] {
        let targetDay = calendar.startOfDay(for: day)
        guard let task = allTasks.first(where: { item in
            item.id == taskID
                && item.day.map { calendar.isDate($0, inSameDayAs: targetDay) } == true
        }),
        let oldStart = task.startMinutes else {
            return [:]
        }
        let oldDur = max(gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
        let targetDur = max(oldDur, ceilToGrid(newDurationMinutes))
        guard targetDur > oldDur else { return [:] }
        return reflowAfterEdit(
            editedTaskID: taskID,
            oldStartMinutes: oldStart,
            oldDurationMinutes: oldDur,
            newStartMinutes: oldStart,
            newDurationMinutes: targetDur,
            day: day,
            allTasks: allTasks,
            progress: progress,
            allowReorder: false,
            calendar: calendar
        )
    }

    /// Cascades all undone timed tasks and breaks scheduled for today into non-overlapping free slots
    /// starting from `now`. Set `ignoreStudyHours: true` to adjust dynamically across the full
    /// 24-hour clock regardless of `8 AM – 12 AM` bounds.
    public static func rebalanceToday(
        in list: PlanTaskList,
        progress: PlanProgress,
        studyStartMinutes: Int = 8 * 60,
        studyEndMinutes: Int = 24 * 60,
        ignoreStudyHours: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [String: FreeSlot] {
        let today = calendar.startOfDay(for: now)
        let targets = list.tasks
            .filter { task in
                guard !task.isDone(in: progress),
                      !task.isBreakStarted,
                      let day = task.day,
                      calendar.isDate(day, inSameDayAs: today),
                      task.startMinutes != nil
                else { return false }
                return true
            }
            .sorted {
                ($0.startMinutes ?? 0, $0.priority, $0.createdAt)
                    < ($1.startMinutes ?? 0, $1.priority, $1.createdAt)
            }
        guard !targets.isEmpty else { return [:] }
        return rescheduleToFreeTime(
            targets,
            allTasks: list.tasks,
            studyStartMinutes: ignoreStudyHours ? 0 : studyStartMinutes,
            studyEndMinutes: ignoreStudyHours ? 24 * 60 : studyEndMinutes,
            now: now,
            calendar: calendar
        )
    }

    /// Study minutes in a row after which a rest break is due.
    public static let restBreakThresholdMinutes = 90

    /// The breaks the 90-minute rule asks for in a rebalanced day. `slots` is
    /// where each of `targets` lands. One break goes right after the item that
    /// takes a run of study to `thresholdMinutes` or more, when more study
    /// follows it. Study already done just before the first slot counts toward
    /// the first run, and a gap of 10 minutes or more counts as a rest.
    ///
    /// Each returned break carries its predecessor's day and start plus one
    /// minute, so a second `rescheduleToFreeTime` pass over `targets + breaks`
    /// places it directly after that item.
    public static func restBreaks(
        for targets: [PlanTask],
        slots: [String: FreeSlot],
        allTasks: [PlanTask],
        progress: PlanProgress,
        breakMinutes: Int,
        thresholdMinutes: Int = restBreakThresholdMinutes,
        calendar: Calendar = .current
    ) -> [PlanTask] {
        let length = max(gridStepMinutes, min(60, breakMinutes))
        let targetIDs = Set(targets.map(\.id))
        var placed: [(task: PlanTask, slot: FreeSlot)] = []
        for task in targets {
            if let slot = slots[task.id] { placed.append((task, slot)) }
        }
        let byDay = Dictionary(grouping: placed) { calendar.startOfDay(for: $0.slot.day) }

        var result: [PlanTask] = []
        for day in byDay.keys.sorted() {
            let items = (byDay[day] ?? []).sorted { $0.slot.startMinutes < $1.slot.startMinutes }
            guard let first = items.first else { continue }
            var run = studyRun(
                endingAt: first.slot.startMinutes,
                on: day,
                in: allTasks,
                excluding: targetIDs,
                progress: progress,
                calendar: calendar
            )
            var previousEnd = first.slot.startMinutes
            for (index, item) in items.enumerated() {
                let start = item.slot.startMinutes
                if start - previousEnd >= 10 { run = 0 }
                previousEnd = start + item.slot.durationMinutes
                if item.task.isBreak {
                    run = 0
                    continue
                }
                run += item.slot.durationMinutes
                guard run >= thresholdMinutes,
                      index + 1 < items.count,
                      !items[index + 1].task.isBreak
                else { continue }
                let oldStart = item.task.startMinutes ?? start
                result.append(
                    PlanTask(
                        title: "Break",
                        day: item.task.day ?? day,
                        reminderMinutes: oldStart + 1,
                        durationMinutes: length,
                        isBreak: true
                    )
                )
                run = 0
            }
        }
        return result
    }

    /// Minutes of unbroken study finished just before `minute` on `day`:
    /// done tasks chained back from it with gaps under 5 minutes, stopping at
    /// a break.
    private static func studyRun(
        endingAt minute: Int,
        on day: Date,
        in allTasks: [PlanTask],
        excluding ids: Set<String>,
        progress: PlanProgress,
        calendar: Calendar
    ) -> Int {
        let earlier = allTasks
            .filter { task in
                guard !ids.contains(task.id),
                      task.isDone(in: progress) || task.isBreakStarted,
                      let taskDay = task.day,
                      calendar.isDate(taskDay, inSameDayAs: day),
                      let start = task.startMinutes,
                      let end = task.endMinutes
                else { return false }
                return start < minute && end <= minute + 5
            }
            .sorted { ($0.endMinutes ?? 0) > ($1.endMinutes ?? 0) }

        var boundary = minute
        var run = 0
        for task in earlier {
            guard let start = task.startMinutes, let end = task.endMinutes, boundary - end <= 5 else { break }
            if task.isBreak { break }
            run += end - start
            boundary = start
        }
        return run
    }

    public struct PlanDaySlotInput: Sendable, Equatable, Identifiable {
        public var id: String
        public var durationMinutes: Int
        public var pinnedStartMinutes: Int?

        public init(id: String, durationMinutes: Int, pinnedStartMinutes: Int? = nil) {
            self.id = id
            self.durationMinutes = durationMinutes
            self.pinnedStartMinutes = pinnedStartMinutes
        }
    }

    /// Places Plan Day draft items on `day` respecting user-edited durations, pinned
    /// clock times, and exact list order for Auto items around existing calendar blockers.
    public static func slotPlanDayItems(
        _ items: [PlanDaySlotInput],
        day: Date,
        existingTasks: [PlanTask],
        excludingTaskIDs: Set<String> = [],
        studyStartMinutes: Int = 8 * 60,
        studyEndMinutes: Int = 24 * 60,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [String: FreeSlot] {
        guard !items.isEmpty else { return [:] }
        let targetStart = calendar.startOfDay(for: day)
        let startMin = max(0, min(23 * 60 + 55, studyStartMinutes))
        let endMin = max(startMin + 30, min(28 * 60, studyEndMinutes))

        let dayStartBoundary = targetStart.addingTimeInterval(TimeInterval(startMin * 60))
        let effectiveNow = calendar.isDate(targetStart, inSameDayAs: now)
            ? max(now, dayStartBoundary)
            : dayStartBoundary
        let secsIntoDay = max(0, Int(effectiveNow.timeIntervalSince(targetStart)))
        let roundedGridMin = ceilSecondsToGridMinutes(secsIntoDay)
        let earliestAutoStart = targetStart.addingTimeInterval(TimeInterval(roundedGridMin * 60))

        var occupied: [(start: Date, end: Date)] = existingTasks.compactMap { task in
            guard !excludingTaskIDs.contains(task.id),
                  let start = task.startDate(calendar: calendar)
            else { return nil }
            let dur = max(5, task.durationMinutes ?? PlanTask.defaultDuration)
            return (start, start.addingTimeInterval(TimeInterval(dur * 60)))
        }

        var assignments: [String: FreeSlot] = [:]

        // Pass 1: Reserve explicitly pinned times first.
        for item in items {
            guard let pinned = item.pinnedStartMinutes else { continue }
            let clamped = max(0, min(28 * 60 - 5, pinned))
            let dur = max(5, item.durationMinutes)
            let slotStart = targetStart.addingTimeInterval(TimeInterval(clamped * 60))
            let slotEnd = slotStart.addingTimeInterval(TimeInterval(dur * 60))
            assignments[item.id] = FreeSlot(day: targetStart, startMinutes: clamped, durationMinutes: dur)
            occupied.append((slotStart, slotEnd))
        }
        occupied.sort { $0.start < $1.start }

        // Pass 2: Place Auto items in strict list order around occupied windows and after prior pinned items.
        var flowCursor = earliestAutoStart
        for item in items {
            if item.pinnedStartMinutes != nil {
                if let pinnedSlot = assignments[item.id] {
                    let pinnedEnd = pinnedSlot.day.addingTimeInterval(TimeInterval((pinnedSlot.startMinutes + pinnedSlot.durationMinutes) * 60))
                    flowCursor = max(flowCursor, pinnedEnd)
                }
                continue
            }
            let durMin = max(5, item.durationMinutes)
            let durSec = TimeInterval(durMin * 60)
            var placed: FreeSlot?

            for dayOffset in 0...14 {
                guard let baseDay = calendar.date(byAdding: .day, value: dayOffset, to: targetStart) else { continue }
                let windowStart = baseDay.addingTimeInterval(TimeInterval(startMin * 60))
                let windowEnd = baseDay.addingTimeInterval(TimeInterval(endMin * 60))
                guard windowEnd > flowCursor else { continue }

                var cursor = max(windowStart, flowCursor)
                let effDur = min(durSec, windowEnd.timeIntervalSince(windowStart))

                while cursor.addingTimeInterval(effDur) <= windowEnd {
                    let candidateEnd = cursor.addingTimeInterval(durSec)
                    if let blocker = occupied.first(where: { $0.start < candidateEnd && $0.end > cursor }) {
                        let blockerDay = calendar.startOfDay(for: blocker.end)
                        let secs = max(0, Int(blocker.end.timeIntervalSince(blockerDay).rounded(.up)))
                        let min5 = ((secs + 5 * 60 - 1) / (5 * 60)) * 5
                        let nextCursor = blockerDay.addingTimeInterval(TimeInterval(min5 * 60))
                        cursor = max(nextCursor, cursor.addingTimeInterval(5 * 60))
                    } else {
                        let slotDay = calendar.startOfDay(for: cursor)
                        let startMinute = Int((cursor.timeIntervalSince(slotDay) / 60).rounded())
                        placed = FreeSlot(day: slotDay, startMinutes: startMinute, durationMinutes: durMin)
                        occupied.append((cursor, candidateEnd))
                        occupied.sort { $0.start < $1.start }
                        flowCursor = candidateEnd
                        break
                    }
                }
                if placed != nil { break }
            }

            if let placed {
                assignments[item.id] = placed
            } else {
                let fallbackDay = calendar.date(byAdding: .day, value: 15, to: targetStart) ?? targetStart
                let fallbackStart = max(flowCursor, fallbackDay.addingTimeInterval(TimeInterval(startMin * 60)))
                let slotDay = calendar.startOfDay(for: fallbackStart)
                let startMinute = Int((fallbackStart.timeIntervalSince(slotDay) / 60).rounded())
                assignments[item.id] = FreeSlot(day: slotDay, startMinutes: startMinute, durationMinutes: durMin)
                flowCursor = fallbackStart.addingTimeInterval(durSec)
            }
        }

        return assignments
    }

    /// Monday-based week containing `date`.
    public static func week(containing date: Date, calendar: Calendar = .current) -> [Date] {
        var cal = calendar
        cal.firstWeekday = 2
        let start = cal.dateInterval(of: .weekOfYear, for: date)?.start ?? cal.startOfDay(for: date)
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
    }

    /// Planned vs done for the non-break study tasks dated within `days`.
    public static func plannedVersusDone(_ days: [Date], list: PlanTaskList, progress: PlanProgress, calendar: Calendar = .current) -> (planned: Int, done: Int) {
        let set = Set(days.map { calendar.startOfDay(for: $0) })
        let inRange = list.tasks.filter { !$0.isBreak && ($0.day.map { set.contains(calendar.startOfDay(for: $0)) } ?? false) }
        return (inRange.count, inRange.filter { $0.isDone(in: progress) }.count)
    }

    /// Spreads the next `count` syllabus items (video, then its QBank) over
    /// `days`, skipping items already planned and days already full.
    public static func autoPlan(
        _ state: PlanState,
        list: PlanTaskList,
        days: [Date],
        count: Int,
        tags: SubjectTagList = SubjectTagList(),
        calendar: Calendar = .current
    ) -> [PlanTask] {
        guard !days.isEmpty, count > 0 else { return [] }
        let planned = Set(list.tasks.compactMap { t -> String? in
            guard let c = t.chapterID, let k = t.kind else { return nil }
            return "\(c)|\(k.rawValue)"
        })
        // Next chapters in syllabus order whose video or QBank isn't done.
        var items: [(PlanChapter, PlanItemKind)] = []
        outer: for subject in state.syllabus.subjects {
            for system in subject.systems {
                for chapter in system.chapters {
                    let p = state.progress[chapter.id]
                    for kind in [PlanItemKind.video, .qbank] where !p.isDone(kind) {
                        if planned.contains("\(chapter.id)|\(kind.rawValue)") { continue }
                        items.append((chapter, kind))
                    }
                    if items.count >= count * 2 { break outer }
                }
            }
        }
        // `count` is chapters; each chapter contributes up to two items.
        var chaptersTaken = Set<String>()
        var chosen: [(PlanChapter, PlanItemKind)] = []
        for item in items {
            if !chaptersTaken.contains(item.0.id) {
                guard chaptersTaken.count < count else { continue }
                chaptersTaken.insert(item.0.id)
            }
            chosen.append(item)
        }
        // A chapter's video and QBank go on the same day, chapters spread evenly.
        let chapterIDs = chosen.map { $0.0.id }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        var dayFor: [String: Date] = [:]
        for (index, id) in chapterIDs.enumerated() {
            let slot = Int((Double(index) * Double(days.count) / Double(max(1, chapterIDs.count))).rounded(.down))
            dayFor[id] = calendar.startOfDay(for: days[min(slot, days.count - 1)])
        }
        return chosen.map { chapter, kind in
            let subject = state.syllabus.location(of: chapter.id)?.subject.name
            return PlanTask(
                title: PlanTask.chapterTitle(chapter.name, kind: kind),
                day: dayFor[chapter.id],
                subjectTagID: subject.flatMap { tags.tag(forSubjectName: $0)?.id },
                chapterID: chapter.id,
                kind: kind
            )
        }
    }
}

/// Turns phrases like "Renal 05 QBank tomorrow" into a title and a day.
public enum QuickAddParser {
    public static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> (title: String, day: Date?) {
        var words = text.split(separator: " ").map(String.init)
        let today = calendar.startOfDay(for: now)
        func strip(_ count: Int) { words.removeLast(count) }

        guard let last = words.last?.lowercased() else { return (text, nil) }
        var day: Date?
        if last == "today" { day = today; strip(1) }
        else if last == "tomorrow" || last == "tmrw" { day = calendar.date(byAdding: .day, value: 1, to: today); strip(1) }
        else if let weekday = weekdayNumber(last) {
            let current = calendar.component(.weekday, from: today)
            var delta = (weekday - current + 7) % 7
            if delta == 0 { delta = 7 }
            if words.count >= 2, words[words.count - 2].lowercased() == "on" { strip(2) } else { strip(1) }
            day = calendar.date(byAdding: .day, value: delta, to: today)
        } else if words.count >= 3, words[words.count - 3].lowercased() == "in",
                  let n = Int(words[words.count - 2]), last.hasPrefix("day") {
            day = calendar.date(byAdding: .day, value: n, to: today); strip(3)
        } else if words.count >= 2, words[words.count - 2].lowercased() == "next", last == "week" {
            day = calendar.date(byAdding: .day, value: 7, to: today); strip(2)
        }
        let title = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return (title.isEmpty ? text : title, day)
    }

    static func weekdayNumber(_ word: String) -> Int? {
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let shorts = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        if let i = names.firstIndex(of: word) { return i + 1 }
        if let i = shorts.firstIndex(of: word) { return i + 1 }
        return nil
    }
}
