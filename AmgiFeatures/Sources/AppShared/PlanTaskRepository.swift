//
//  PlanTaskRepository.swift
//  AppShared
//
//  Planner tasks in the collection config, plus the local notifications that
//  go with them (morning plan, evening nudge, per-task reminders).
//

public import AppCore
import AnkiClients
import Dependencies
public import Foundation
import OSLog
import UserNotifications

public enum PlanTaskRepository {
    private static var log: Logger { Log.plan }

    public static func load() async throws -> PlanTaskList {
        @Dependency(\.planDataClient) var client
        guard let data = try await client.load(PlanKeys.tasks) else { return PlanTaskList() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(PlanTaskList.self, from: data)) ?? PlanTaskList()
    }

    private static func save(_ list: PlanTaskList) async throws {
        @Dependency(\.planDataClient) var client
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try await client.save(PlanKeys.tasks, try encoder.encode(list))
    }

    /// Re-reads the stored list, applies `change`, saves and returns it.
    @discardableResult
    public static func update(_ change: @Sendable (inout PlanTaskList) -> Void) async throws -> PlanTaskList {
        try await PlanWriteGate.run {
            var list = try await load()
            let before = Set(list.tasks.map { LiveKind.taskID($0.id) })
            change(&list)
            try await save(list)
            LivePlanStore.recordChange(from: before, to: Set(list.tasks.map { LiveKind.taskID($0.id) }))
            return list
        }
    }

    /// Saves tasks from another device, keyed by task id.
    static func applyLive(_ items: [String: LiveItem]) async throws {
        try await PlanWriteGate.run {
            var list = try await load()
            var left = items
            list.tasks = list.tasks.compactMap { task in
                guard let item = left.removeValue(forKey: task.id),
                      item.u >= LiveCoding.seconds(task.updatedAt) else { return task }
                guard item.v != nil else { return nil }
                return LiveCoding.decode(PlanTask.self, item.v) ?? task
            }
            list.tasks += left.values
                .compactMap { LiveCoding.decode(PlanTask.self, $0.v) }
                .sorted { $0.createdAt < $1.createdAt }
            try await save(list)
        }
    }

    public static func add(_ tasks: [PlanTask]) async throws -> PlanTaskList {
        try await update { $0.tasks.append(contentsOf: tasks) }
    }

    public static func edit(_ task: PlanTask) async throws -> PlanTaskList {
        var edited = task
        edited.updatedAt = Date()
        let saved = edited
        return try await update { list in
            if let i = list.tasks.firstIndex(where: { $0.id == saved.id }) {
                list.tasks[i] = saved
            }
        }
    }

    public static func delete(id: String) async throws -> PlanTaskList {
        try await update { $0.tasks.removeAll { $0.id == id } }
    }

    public static func move(id: String, to day: Date?) async throws -> PlanTaskList {
        let start = day.map { Calendar.current.startOfDay(for: $0) }
        return try await update { list in
            guard let i = list.tasks.firstIndex(where: { $0.id == id }) else { return }
            list.tasks[i].day = start
            list.tasks[i].updatedAt = Date()
        }
    }

    /// Ticks a custom task. A repeating task gets its next occurrence.
    /// (Syllabus tasks are ticked through `PlanRepository.setDone`.)
    public static func setCustomDone(id: String, done: Bool) async throws -> PlanTaskList {
        try await update { list in
            guard let i = list.tasks.firstIndex(where: { $0.id == id }) else { return }
            let now = Date()
            let wasDone = list.tasks[i].completedAt != nil
            list.tasks[i].completedAt = done ? now : nil
            list.tasks[i].updatedAt = now
            if done, !wasDone, let next = list.tasks[i].nextDay() {
                var copy = list.tasks[i]
                copy.id = UUID().uuidString
                copy.day = next
                copy.completedAt = nil
                copy.createdAt = now
                copy.updatedAt = now
                list.tasks.append(copy)
                // Stop the finished one repeating again.
                list.tasks[i].repeats = .never
            }
        }
    }
}

// MARK: - Notifications

@MainActor
public enum PlanNotifications {
    private static let prefix = "vitals.plan."
    private static let scheduledKey = "vitals.plan.scheduledNotificationIDs"
    nonisolated public static let planPromptCategory = "vitals.plan.prompt"
    nonisolated public static let planPromptTargetKey = "vitalsPlanTarget"
    nonisolated public static let didOpenPlanPrompt = Notification.Name("vitals.plan.didOpenPlanPrompt")
    nonisolated public static let breakEndCategory = "vitals.plan.breakEnd"
    nonisolated public static let breakTaskIDKey = "vitalsBreakTaskID"
    nonisolated public static let breakEndDateKey = "vitalsBreakEndDate"
    nonisolated public static let breakOpenAction = "vitals.plan.break.open"
    nonisolated public static let breakSnoozeAction = "vitals.plan.break.snooze"
    nonisolated public static let didOpenBreakAlarm = Notification.Name("vitals.plan.didOpenBreakAlarm")
    nonisolated public static let didSnoozeBreakAlarm = Notification.Name("vitals.plan.didSnoozeBreakAlarm")
    nonisolated public static let didTriggerTodaysReview = Notification.Name("vitals.plan.didTriggerTodaysReview")

    public static func requestAuthorization() async -> Bool {
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        await BreakAlarmScheduler.requestAuthorizationIfNeeded()
        return granted
    }

    /// Rebuilds every planner notification from the current plan. Cheap;
    /// call after any change to tasks, progress or reminder settings.
    public static func reschedule(state: PlanState, tasks: PlanTaskList, cardsDue: Int, now: Date = Date()) async {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        let calendar = Calendar.current
        var breakAlarmItems: [BreakAlarmScheduler.ScheduledBreakItem] = []

        // Only breaks the user started: a planned break is a placeholder.
        for task in tasks.tasks where task.isBreakStarted && !task.isDone(in: state.progress) {
            guard let fire = task.breakEndDate(calendar: calendar), fire > now else { continue }
            let briefing = PlanMath.breakEndBriefing(
                for: task,
                state: state,
                tasks: tasks,
                studiedSecondsToday: 0,
                cardsDue: cardsDue,
                now: fire,
                calendar: calendar
            )
            breakAlarmItems.append(
                BreakAlarmScheduler.ScheduledBreakItem(
                    taskID: task.id,
                    title: task.title,
                    endDate: fire,
                    nextUpTitle: briefing.nextTask?.title
                )
            )
        }
        await BreakAlarmScheduler.sync(breaks: breakAlarmItems, now: now)

        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return }
        let center = UNUserNotificationCenter.current()

        // Clear what we scheduled last time (not other features' requests).
        let previous = AppGroup.defaults.stringArray(forKey: scheduledKey) ?? []
        center.removePendingNotificationRequests(withIdentifiers: previous)

        let reminders = PlanReminderSettings.load()
        let today = calendar.startOfDay(for: now)
        var requests: [UNNotificationRequest] = []

        // Morning plan for the next 7 days, from what's planned on each day.
        if reminders.morningEnabled {
            for offset in 0..<7 {
                guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                      let fire = calendar.date(byAdding: .minute, value: reminders.morningMinutes, to: day),
                      fire > now else { continue }
                let dayTasks = PlanSchedule.tasks(on: day, in: tasks, progress: state.progress, now: day)
                    .filter { !$0.isBreak && !$0.isDone(in: state.progress) }
                let content = UNMutableNotificationContent()
                content.title = morningTitle(state: state, day: day)
                if dayTasks.isEmpty {
                    content.body = offset == 0 && cardsDue > 0
                        ? "Nothing planned yet. \(cardsDue) cards are due — open Vitals to plan your day."
                        : "Nothing planned yet. Open Vitals to plan your day."
                } else {
                    let names = dayTasks.prefix(3).map(\.title).joined(separator: " · ")
                    let more = dayTasks.count > 3 ? " +\(dayTasks.count - 3) more" : ""
                    content.body = names + more + (offset == 0 && cardsDue > 0 ? " · \(cardsDue) cards due" : "")
                }
                content.sound = .default
                requests.append(request(id: "\(prefix)morning.\(offset)", content: content, at: fire, calendar: calendar))
            }
        }

        // Optional planning prompt ("Plan Today" or "Plan Tomorrow") for the next 7 days.
        if reminders.planPromptEnabled {
            for offset in 0..<7 {
                guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                      let fire = calendar.date(byAdding: .minute, value: reminders.planPromptMinutes, to: day),
                      fire > now else { continue }
                let content = UNMutableNotificationContent()
                content.title = reminders.planPromptTarget == .tomorrow ? "Time to plan tomorrow" : "Time to plan today"
                content.body = "Take 10 seconds to slot your chapters, revisions, and flashcards."
                content.categoryIdentifier = planPromptCategory
                content.userInfo = [planPromptTargetKey: reminders.planPromptTarget.rawValue]
                content.sound = .default
                requests.append(request(id: "\(prefix)prompt.\(offset)", content: content, at: fire, calendar: calendar))
            }
        }

        // Evening nudge today if the day's goals aren't met yet.
        if reminders.eveningEnabled,
           let fire = calendar.date(byAdding: .minute, value: reminders.eveningMinutes, to: today), fire > now {
            let done = PlanMath.today(state.progress, now: now)
            let videosLeft = max(0, state.settings.dailyVideoGoal - done.videos)
            let qbanksLeft = max(0, state.settings.dailyQBankGoal - done.qbanks)
            let tasksLeft = PlanSchedule.tasks(on: today, in: tasks, progress: state.progress, now: now)
                .filter { !$0.isBreak && !$0.isDone(in: state.progress) }.count
            if videosLeft + qbanksLeft + tasksLeft > 0 {
                var parts: [String] = []
                if videosLeft > 0 { parts.append("\(videosLeft) video\(videosLeft == 1 ? "" : "s")") }
                if qbanksLeft > 0 { parts.append("\(qbanksLeft) QBank\(qbanksLeft == 1 ? "" : "s")") }
                if tasksLeft > 0 { parts.append("\(tasksLeft) task\(tasksLeft == 1 ? "" : "s")") }
                let content = UNMutableNotificationContent()
                content.title = "Still time today"
                content.body = parts.joined(separator: ", ") + " left on today's plan."
                content.sound = .default
                requests.append(request(id: "\(prefix)evening", content: content, at: fire, calendar: calendar))
            }
        }

        // Task reminders (non-break study blocks fire at start).
        for task in tasks.tasks where !task.isBreak && !task.isDone(in: state.progress) {
            guard let day = task.day, let minutes = task.reminderMinutes,
                  let fire = calendar.date(byAdding: .minute, value: minutes, to: calendar.startOfDay(for: day)),
                  fire > now else { continue }
            let content = UNMutableNotificationContent()
            content.title = task.title
            if let end = task.endMinutes,
               let endDate = calendar.date(byAdding: .minute, value: end, to: calendar.startOfDay(for: day)) {
                content.body = "Now until \(endDate.formatted(date: .omitted, time: .shortened))."
            } else {
                content.body = "Planned for now in Vitals."
            }
            content.sound = .default
            requests.append(request(id: "\(prefix)task.\(task.id)", content: content, at: fire, calendar: calendar))
        }

        // Break reminders fire ONLY when a started break ends.
        for task in tasks.tasks where task.isBreakStarted && !task.isDone(in: state.progress) {
            guard let fire = task.breakEndDate(calendar: calendar), fire > now else { continue }
            let briefing = PlanMath.breakEndBriefing(
                for: task,
                state: state,
                tasks: tasks,
                studiedSecondsToday: 0,
                cardsDue: cardsDue,
                now: fire,
                calendar: calendar
            )
            let content = UNMutableNotificationContent()
            content.title = "Break over · \(briefing.headline)"
            if let next = briefing.nextTask {
                content.body = "Up next: \(next.title). \(briefing.subline)"
            } else {
                content.body = briefing.subline
            }
            content.categoryIdentifier = breakEndCategory
            content.userInfo = [
                breakTaskIDKey: task.id,
                breakEndDateKey: fire.timeIntervalSince1970,
            ]
            content.interruptionLevel = .timeSensitive
            content.sound = .default
            requests.append(request(id: "\(prefix)breakEnd.\(task.id)", content: content, at: fire, calendar: calendar))
        }

        var scheduled: [String] = []
        for request in requests.prefix(60) {
            scheduled.append(request.identifier)
            do { try await UNUserNotificationCenter.current().add(request) } catch {
                Log.plan.error("Couldn't schedule notification: \(error)")
            }
        }
        AppGroup.defaults.set(scheduled, forKey: scheduledKey)
    }

    private static func morningTitle(state: PlanState, day: Date) -> String {
        if let exam = state.settings.examDate {
            let days = max(0, PlanMath.days(from: day, to: exam))
            return "\(days) days to \(state.settings.examName) — today's plan"
        }
        return "Today's plan"
    }

    private static func request(id: String, content: UNNotificationContent, at date: Date, calendar: Calendar) -> UNNotificationRequest {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
    }
}
