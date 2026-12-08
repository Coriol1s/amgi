//
//  PlanWidgetData.swift
//  AppCore
//
//  The task, timeline and subject data the Vitals widgets show, the pure
//  functions that build it from the plan, and tasks ticked from a widget
//  waiting for the app to save them.
//

public import Foundation

// MARK: - Tasks

/// A planner task as the Tasks and Timeline widgets draw it.
public struct PlanWidgetTask: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    /// Start of the day it is planned for.
    public var day: Date?
    /// Minutes after midnight, for timed tasks.
    public var startMinutes: Int?
    public var endMinutes: Int?
    /// The subject tag's colour, `#RRGGBB`.
    public var colorHex: String?
    public var subjectName: String?
    public var done: Bool
    public var chapterID: String?
    public var kind: PlanItemKind?
    public var priority: Int

    public init(
        id: String,
        title: String,
        day: Date?,
        startMinutes: Int?,
        endMinutes: Int?,
        colorHex: String?,
        subjectName: String?,
        done: Bool,
        chapterID: String?,
        kind: PlanItemKind?,
        priority: Int
    ) {
        self.id = id
        self.title = title
        self.day = day
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
        self.colorHex = colorHex
        self.subjectName = subjectName
        self.done = done
        self.chapterID = chapterID
        self.kind = kind
        self.priority = priority
    }

    public var isTimed: Bool { startMinutes != nil }

    /// Undone and planned before `date`'s day.
    public func isOverdue(on date: Date, calendar: Calendar = .current) -> Bool {
        guard !done, let day else { return false }
        return calendar.startOfDay(for: day) < calendar.startOfDay(for: date)
    }
}

public extension Array where Element == PlanWidgetTask {
    /// Tasks for `date`'s day: those planned on it plus undone ones rolled
    /// forward from earlier days. Undone first, then by time, then priority.
    func forDay(_ date: Date, calendar: Calendar = .current) -> [PlanWidgetTask] {
        let target = calendar.startOfDay(for: date)
        return filter { task in
            guard let day = task.day.map(calendar.startOfDay(for:)) else { return false }
            return day == target || (day < target && !task.done)
        }
        .sorted { a, b in
            if a.done != b.done { return !a.done }
            let at = a.startMinutes ?? Int.max, bt = b.startMinutes ?? Int.max
            if at != bt { return at < bt }
            return a.priority < b.priority
        }
    }
}

// MARK: - Subjects

/// Flashcard counts for one subject's tag.
public struct PlanWidgetCards: Codable, Sendable, Equatable {
    public var total: Int
    /// Not new: studied at least once.
    public var seen: Int
    /// Graduated to review.
    public var review: Int

    public init(total: Int, seen: Int, review: Int) {
        self.total = total
        self.seen = seen
        self.review = review
    }
}

/// One subject's progress, for the rings and Plan Progress widgets.
public struct PlanWidgetSubject: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var colorHex: String?
    public var chapters: Int
    public var videosDone: Int
    public var qbanksDone: Int
    public var qbankTotal: Int?
    /// Nil when the subject has no flashcards; the widget then draws no
    /// flashcard ring.
    public var cards: PlanWidgetCards?

    public init(id: String, name: String, colorHex: String?, chapters: Int, videosDone: Int, qbanksDone: Int, qbankTotal: Int? = nil, cards: PlanWidgetCards?) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.chapters = chapters
        self.videosDone = videosDone
        self.qbanksDone = qbanksDone
        self.qbankTotal = qbankTotal
        self.cards = cards
    }

    public var resolvedQBankTotal: Int { qbankTotal ?? chapters }
    public var videoFraction: Double { chapters > 0 ? Double(videosDone) / Double(chapters) : 0 }
    public var qbankFraction: Double { resolvedQBankTotal > 0 ? Double(qbanksDone) / Double(resolvedQBankTotal) : 0 }

    /// Video and QBank each count for half of subject progress.
    public var fraction: Double {
        if chapters > 0 && resolvedQBankTotal > 0 {
            return (videoFraction + qbankFraction) / 2.0
        }
        if chapters > 0 { return videoFraction }
        return qbankFraction
    }

    public var hasCards: Bool { (cards?.total ?? 0) > 0 }

    public func cardFraction(_ measure: PlanRingSettings.CardMeasure) -> Double {
        guard let cards, cards.total > 0 else { return 0 }
        let done = measure == .seen ? cards.seen : cards.review
        return Double(done) / Double(cards.total)
    }
}

/// Pace against the syllabus target date, for the Plan Progress widget.
public struct PlanWidgetPace: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable {
        case noTarget, done, onTrack, slightlyBehind, behind
    }

    public var status: Status
    public var targetDate: Date?
    public var neededPerDay: Double?
    public var recentPerDay: Double

    public init(status: Status, targetDate: Date?, neededPerDay: Double?, recentPerDay: Double) {
        self.status = status
        self.targetDate = targetDate
        self.neededPerDay = neededPerDay
        self.recentPerDay = recentPerDay
    }

    public var label: String {
        switch status {
        case .noTarget: "No target date"
        case .done: "Syllabus done"
        case .onTrack: "On track"
        case .slightlyBehind: "Slightly behind"
        case .behind: "Behind"
        }
    }
}

// MARK: - Building

public enum PlanWidgetBuilder {
    /// The tag a task is coloured by: the one it was filed under, else its
    /// chapter's or QBank module's subject. Matches the Calendar tab.
    public static func tag(for task: PlanTask, syllabus: PlanSyllabus, tags: SubjectTagList) -> SubjectTag? {
        if let tag = tags[task.subjectTagID] { return tag }
        if let qid = task.qbankModuleID, let subject = syllabus.qbankLocation(of: qid)?.subject {
            return tags.tag(forSubjectName: subject.name)
        }
        if let chapterID = task.chapterID, let subject = syllabus.location(of: chapterID)?.subject {
            return tags.tag(forSubjectName: subject.name)
        }
        return nil
    }

    /// Today's tasks (with overdue ones rolled forward) and tomorrow's, so the
    /// widget can turn the day over at midnight without the app.
    public static func tasks(
        _ list: PlanTaskList,
        state: PlanState,
        tags: SubjectTagList,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [PlanWidgetTask] {
        let today = PlanSchedule.tasks(on: now, in: list, progress: state.progress, now: now, calendar: calendar)
        let tomorrowDate = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let tomorrow = PlanSchedule.planned(on: tomorrowDate, in: list, calendar: calendar)
        var seen = Set<String>()
        return (today + tomorrow).compactMap { task in
            guard seen.insert(task.id).inserted else { return nil }
            let tag = tag(for: task, syllabus: state.syllabus, tags: tags)
            return PlanWidgetTask(
                id: task.id,
                title: task.title,
                day: task.day.map(calendar.startOfDay(for:)),
                startMinutes: task.startMinutes,
                endMinutes: task.endMinutes,
                colorHex: tag?.colorHex,
                subjectName: tag?.name,
                done: task.isDone(in: state.progress),
                chapterID: task.chapterID,
                kind: task.kind,
                priority: task.priority
            )
        }
    }

    /// Every subject's video and QBank counts, with `cards` (keyed by subject
    /// id) filled in where known.
    public static func subjects(
        _ state: PlanState,
        tags: SubjectTagList?,
        cards: [String: PlanWidgetCards],
        previousColors: [String: String] = [:]
    ) -> [PlanWidgetSubject] {
        state.syllabus.subjects.map { subject in
            let tally = PlanMath.tally(subject.chapters, progress: state.progress)
            let qbTally = PlanMath.qbankTally(for: subject, progress: state.progress)
            let color = tags?.tag(forSubjectName: subject.name)?.colorHex ?? previousColors[subject.id]
            return PlanWidgetSubject(
                id: subject.id,
                name: subject.name,
                colorHex: color,
                chapters: tally.chapters,
                videosDone: tally.videos,
                qbanksDone: qbTally.modulesDone,
                qbankTotal: qbTally.usesIndependentModules ? qbTally.modulesTotal : nil,
                cards: cards[subject.id]
            )
        }
    }

    public static func pace(_ state: PlanState, now: Date = Date()) -> PlanWidgetPace {
        let pace = PlanMath.pace(state, now: now)
        let status: PlanWidgetPace.Status = switch pace.status {
        case .noTarget: .noTarget
        case .done: .done
        case .onTrack: .onTrack
        case .slightlyBehind: .slightlyBehind
        case .behind: .behind
        }
        return PlanWidgetPace(
            status: status,
            targetDate: state.settings.effectiveTargetDate,
            neededPerDay: pace.neededPerDay,
            recentPerDay: pace.recentPerDay
        )
    }
}

// MARK: - Ticked from a widget

/// A custom (non-syllabus) task ticked from a widget. Syllabus tasks go
/// through `PlanPendingMarks` instead.
public struct PlanPendingTaskDone: Codable, Sendable, Equatable {
    public var taskID: String
    public var date: Date

    public init(taskID: String, date: Date = Date()) {
        self.taskID = taskID
        self.date = date
    }
}

public enum PlanPendingTasks {
    private static let key = "vitals.plan.pendingTasks"

    public static func load() -> [PlanPendingTaskDone] {
        guard let data = AppGroup.defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([PlanPendingTaskDone].self, from: data)) ?? []
    }

    public static func append(_ item: PlanPendingTaskDone) {
        var items = load()
        guard !items.contains(where: { $0.taskID == item.taskID }) else { return }
        items.append(item)
        if let data = try? JSONEncoder().encode(items) { AppGroup.defaults.set(data, forKey: key) }
    }

    public static func remove(_ settled: [PlanPendingTaskDone]) {
        let ids = Set(settled.map(\.taskID))
        let remaining = load().filter { !ids.contains($0.taskID) }
        if remaining.isEmpty {
            clear()
        } else if let data = try? JSONEncoder().encode(remaining) {
            AppGroup.defaults.set(data, forKey: key)
        }
    }

    public static func clear() {
        AppGroup.defaults.removeObject(forKey: key)
    }
}
