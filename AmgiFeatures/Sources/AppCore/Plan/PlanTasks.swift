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
    /// Minutes after midnight for a reminder, if any.
    public var reminderMinutes: Int?
    /// 1 (highest) to 4 (none), as in Todoist.
    public var priority: Int
    public var repeats: PlanTaskRepeat
    /// When set, this task is "do `kind` for `chapterID`", and it counts as
    /// done when the chapter's progress says so.
    public var chapterID: String?
    public var kind: PlanItemKind?
    /// Completion of a task that is not tied to a chapter.
    public var completedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        title: String,
        day: Date?,
        reminderMinutes: Int? = nil,
        priority: Int = 4,
        repeats: PlanTaskRepeat = .never,
        chapterID: String? = nil,
        kind: PlanItemKind? = nil,
        completedAt: Date? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.day = day
        self.reminderMinutes = reminderMinutes
        self.priority = priority
        self.repeats = repeats
        self.chapterID = chapterID
        self.kind = kind
        self.completedAt = completedAt
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    public var isChapterTask: Bool { chapterID != nil && kind != nil }

    /// Done state, reading chapter progress for syllabus tasks.
    public func isDone(in progress: PlanProgress) -> Bool {
        if let chapterID, let kind { return progress[chapterID].isDone(kind) }
        return completedAt != nil
    }

    /// When it was done, for "planned vs done" counts.
    public func doneDate(in progress: PlanProgress) -> Date? {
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

/// Settings for the planner's notifications. Device-local: each device
/// schedules its own.
public struct PlanReminderSettings: Codable, Sendable, Equatable {
    public var morningEnabled: Bool
    public var morningMinutes: Int
    public var eveningEnabled: Bool
    public var eveningMinutes: Int
    public var autoSync: Bool

    public init(morningEnabled: Bool = true, morningMinutes: Int = 7 * 60, eveningEnabled: Bool = true, eveningMinutes: Int = 20 * 60 + 30, autoSync: Bool = true) {
        self.morningEnabled = morningEnabled
        self.morningMinutes = morningMinutes
        self.eveningEnabled = eveningEnabled
        self.eveningMinutes = eveningMinutes
        self.autoSync = autoSync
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
            if target == today, taskDay < today, !task.isDone(in: progress) { return true }
            return false
        }
        .sorted { a, b in
            let ad = a.isDone(in: progress), bd = b.isDone(in: progress)
            if ad != bd { return !ad }
            if a.priority != b.priority { return a.priority < b.priority }
            return (a.reminderMinutes ?? 24 * 60) < (b.reminderMinutes ?? 24 * 60)
        }
    }

    public static func isOverdue(_ task: PlanTask, progress: PlanProgress, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let day = task.day, !task.isDone(in: progress) else { return false }
        return calendar.startOfDay(for: day) < calendar.startOfDay(for: now)
    }

    /// Monday-based week containing `date`.
    public static func week(containing date: Date, calendar: Calendar = .current) -> [Date] {
        var cal = calendar
        cal.firstWeekday = 2
        let start = cal.dateInterval(of: .weekOfYear, for: date)?.start ?? cal.startOfDay(for: date)
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
    }

    /// Planned vs done for the tasks dated within `days`.
    public static func plannedVersusDone(_ days: [Date], list: PlanTaskList, progress: PlanProgress, calendar: Calendar = .current) -> (planned: Int, done: Int) {
        let set = Set(days.map { calendar.startOfDay(for: $0) })
        let inRange = list.tasks.filter { $0.day.map { set.contains(calendar.startOfDay(for: $0)) } ?? false }
        return (inRange.count, inRange.filter { $0.isDone(in: progress) }.count)
    }

    /// Spreads the next `count` syllabus items (video, then its QBank) over
    /// `days`, skipping items already planned and days already full.
    public static func autoPlan(
        _ state: PlanState,
        list: PlanTaskList,
        days: [Date],
        count: Int,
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
            PlanTask(
                title: "\(chapter.name) — \(kind == .video ? "video" : "QBank")",
                day: dayFor[chapter.id],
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
