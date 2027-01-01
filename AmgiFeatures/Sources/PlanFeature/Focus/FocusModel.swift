//
//  FocusModel.swift
//  PlanFeature
//
//  The study timer's state and actions, shared by the Calendar's play
//  buttons, the mini bar, the focus sheet, notifications and deep links.
//  One timer at a time. Every change is saved locally first (so the Live
//  Activity and a relaunch see it), then to the synced config, then a quick
//  sync is requested so the other device picks it up.
//

import AnkiClients
package import AnkiKit
package import AppCore
import AppShared
import Dependencies
package import Foundation
import Observation
import OSLog

/// What to offer straight after a timer starts.
package enum FocusStartPrompt: Identifiable, Equatable {
    case marrow(title: String)
    case flashcards(title: String)

    package var id: String {
        switch self {
        case .marrow: "marrow"
        case .flashcards: "flashcards"
        }
    }
}

/// "Mark it done?" after a timer finishes.
package struct FocusFinishPrompt: Identifiable, Equatable {
    package var id: String { focus.id }
    package var focus: ActiveFocus
    package var logged: TimeInterval

    package var question: String {
        switch focus.kind {
        case .video: "Mark \(focus.title) watched?"
        case .flashcards: "Mark \(focus.title) revised?"
        default: "Mark \(focus.title) done?"
        }
    }

    package var confirmTitle: String {
        focus.kind == .video ? "Mark Watched" : "Mark Done"
    }
}

/// The QBank score sheet to show after a QBank timer.
package struct FocusQBankTarget: Identifiable, Equatable {
    package var id: String { chapterID }
    package var chapterID: String
    /// The calendar task the timer was running on, so saving the score finishes it.
    package var taskID: String? = nil
    package var startedAt: Date? = nil
}

/// "Mark flashcards completed?" after finishing a flashcard review session,
/// whether started from a focus timer or opened directly from Plan / Library.
package struct FocusFlashcardsPrompt: Identifiable, Equatable {
    package var id: String
    package var title: String
    package var activeFocus: ActiveFocus?
    package var chapterID: String?
}

/// A timed break between study blocks. Does not log into study hours.
package struct FocusBreak: Identifiable, Equatable, Sendable {
    package var id: String
    package var startedAt: Date
    package var durationSeconds: TimeInterval
    package var accumulated: TimeInterval
    package var runningSince: Date?
    package var afterChapterID: String?
    package var afterTitle: String?
    /// The calendar break this countdown belongs to, finished along with it.
    package var taskID: String?

    package init(
        id: String = UUID().uuidString,
        startedAt: Date = Date(),
        durationSeconds: TimeInterval,
        accumulated: TimeInterval = 0,
        runningSince: Date? = Date(),
        afterChapterID: String? = nil,
        afterTitle: String? = nil,
        taskID: String? = nil
    ) {
        self.taskID = taskID
        self.id = id
        self.startedAt = startedAt
        self.durationSeconds = max(60, durationSeconds)
        self.accumulated = accumulated
        self.runningSince = runningSince
        self.afterChapterID = afterChapterID
        self.afterTitle = afterTitle
    }

    package var isPaused: Bool { runningSince == nil }

    package func elapsed(at now: Date = Date()) -> TimeInterval {
        let extra = runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0
        return min(durationSeconds, accumulated + extra)
    }

    package func remaining(at now: Date = Date()) -> TimeInterval {
        max(0, durationSeconds - elapsed(at: now))
    }

    package func fraction(at now: Date = Date()) -> Double {
        guard durationSeconds > 0 else { return 0 }
        return max(0, min(1, remaining(at: now) / durationSeconds))
    }

    package func isFinished(at now: Date = Date()) -> Bool {
        elapsed(at: now) >= durationSeconds
    }

    package func paused(at now: Date = Date()) -> FocusBreak {
        var copy = self
        copy.accumulated = elapsed(at: now)
        copy.runningSince = nil
        return copy
    }

    package func resumed(at now: Date = Date()) -> FocusBreak {
        var copy = self
        copy.runningSince = now
        return copy
    }
}

/// Post-session follow-up offering remaining items for a chapter, a break,
/// or starting the next chapter once complete.
package struct FocusNextUpPrompt: Identifiable, Equatable, Sendable {
    package var id: String
    package var completedTitle: String
    package var chapterID: String
    package var subjectName: String
    package var systemName: String
    package var remainingKinds: [PlanItemKind]
    package var nextChapterID: String?
    package var nextChapterName: String?
    /// What was just finished. After a QBank or flashcards the next chapter is offered too.
    package var completedKind: PlanItemKind? = nil
}

/// One stretch of studying to draw on the calendar.
package struct FocusBlock: Identifiable, Equatable {
    package var id: String
    package var start: Date
    package var end: Date
    package var seconds: TimeInterval
    package var isActive: Bool
}

@Observable
@MainActor
package final class FocusModel {
    package static let shared = FocusModel()

    /// The running or paused timer.
    package private(set) var active: ActiveFocus?
    /// Running or paused inter-session break.
    package private(set) var activeBreak: FocusBreak?
    private var activeUpdatedAt: Date = .distantPast
    /// Logged sessions by start of day.
    package private(set) var sessionsByDay: [Date: [FocusSession]] = [:]

    package var showSheet = false
    package var startPrompt: FocusStartPrompt?
    package var finishPrompt: FocusFinishPrompt?
    package var qbankTarget: FocusQBankTarget?
    /// Set to ask the app to show the calendar (after flashcards finish by themselves).
    package var calendarRequest: UUID?
    /// A task waiting to start once the running timer is finished.
    package var switchTarget: PlanTask?
    /// "Did you finish?" after leaving Marrow, asked in the app. The timer
    /// keeps running until it's answered.
    package var marrowQuestion: ActiveFocus?
    /// "Mark flashcards completed?" after closing the flashcard reviewer.
    package var flashcardsPrompt: FocusFlashcardsPrompt?
    /// "What's next?" sheet shown after finishing a chapter item.
    package var nextUpPrompt: FocusNextUpPrompt?
    package var message: String?
    /// Non-intrusive banner (e.g. "Timer started — switch to Marrow").
    package var toast: String?

    private var loaded = false
    private var sheetDismissWaiters: [CheckedContinuation<Void, Never>] = []
    private var chimedIDs: Set<String> = []
    @ObservationIgnored private var lastOvertimeKey: String?
    private var log: Logger { Log.plan }

    /// Timers finished on this device. A stale synced copy of one of these
    /// can't bring it back.
    @ObservationIgnored private var finishedTimerIDs: Set<String> = []

    /// The session just logged, until its task is marked done and rewarded.
    @ObservationIgnored private var lastLogged: (focus: ActiveFocus, seconds: TimeInterval)?

    private init() {}

    private var plan: PlanModel { PlanModel.shared }

    // MARK: - Loading

    /// Reads this device's copy and the synced copy, keeps whichever changed
    /// last, and writes it back to the other.
    package func load() async {
        let local = FocusLocalStore.loadRecord()
        let synced = await FocusRepository.loadActive()
        if let best = ActiveFocusRecord.newest(local, synced) {
            if let id = best.active?.id, finishedTimerIDs.contains(id) {
                await save(nil, sync: true)
                loaded = true
                return
            }
            let wasActive = active
            active = best.active
            activeUpdatedAt = best.updatedAt
            if best != local { FocusLocalStore.saveRecord(best) }
            if best != synced { try? await FocusRepository.saveActive(best) }
            if wasActive != nil, best.active == nil { FocusNotifications.clearDelivered() }
        }
        loaded = true
        // A timer left running past its cap is paused there.
        if let active, !active.isPaused, active.hitCap() {
            await save(active.settled(), sync: true)
        } else {
            FocusNotifications.schedule(for: active)
            await FocusLiveActivities.sync(active)
        }
        await loadSessions(on: Date())
        if let active, FocusLocalStore.pendingAsk == active.id {
            marrowQuestion = active
        }
    }

    /// After a sync: the plan's tasks and progress may have changed too.
    package func reloadPlanAfterSync() async {
        await plan.reloadAfterSync()
        let days = Array(sessionsByDay.keys)
        for day in days { await loadSessions(on: day) }
    }

    /// Loads one day's logged sessions for the calendar.
    package func loadSessions(on day: Date) async {
        let start = Calendar.current.startOfDay(for: day)
        sessionsByDay[start] = await FocusRepository.sessions(on: start)
    }

    private func ensureLoaded() async {
        if !loaded { await load() }
    }

    package func sheetDidDismiss() {
        let waiters = sheetDismissWaiters
        sheetDismissWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    /// Closes the focus sheet and waits for its `onDismiss`, so the next
    /// prompt isn't presented mid-dismissal. A fallback resumes after 1 s in
    /// case the sheet's `onDismiss` never fires.
    private func dismissSheetAndWait() async {
        guard showSheet else { return }
        showSheet = false
        let fallback = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.sheetDidDismiss()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sheetDismissWaiters.append(continuation)
        }
        fallback.cancel()
    }

    // MARK: - Saving

    /// Saves a change to the timer everywhere it lives.
    private func save(_ new: ActiveFocus?, sync: Bool) async {
        let now = Date()
        let record = ActiveFocusRecord(active: new, updatedAt: now)
        if new?.id != FocusLocalStore.pendingAsk { FocusLocalStore.pendingAsk = nil }
        if new == nil { lastOvertimeKey = nil }
        active = new
        activeUpdatedAt = now
        FocusLocalStore.saveRecord(record)
        FocusNotifications.schedule(for: new)
        if new == nil { FocusNotifications.clearDelivered() }
        await FocusLiveActivities.sync(new)
        do {
            try await FocusRepository.saveActive(record)
        } catch {
            log.error("Couldn't save the timer: \(error)")
        }
        if sync { PlanSyncHook.request(after: .seconds(1)) }
    }

    /// The Live Activity's Pause or Mark Watched button changed the local copy:
    /// save it to the synced copy, drain pending marks and refresh the screen.
    package func localCopyChanged() async {
        if let local = FocusLocalStore.loadRecord(), local.updatedAt > activeUpdatedAt {
            if let id = local.active?.id, finishedTimerIDs.contains(id) { return }
            let previous = active
            active = local.active
            activeUpdatedAt = local.updatedAt
            FocusNotifications.schedule(for: local.active)
            if local.active == nil { FocusNotifications.clearDelivered() }
            try? await FocusRepository.saveActive(local)
            // Finished there: add the journalled session to its day.
            if let previous, local.active == nil { await loadSessions(on: previous.startedAt) }
        }
        if let active, FocusLocalStore.pendingAsk != active.id, marrowQuestion?.id == active.id {
            marrowQuestion = nil
        }
        // Mark Watched queued the chapter mark and task tick; refresh PlanModel
        // and widgets even if PlanModel hadn't loaded yet.
        if await PlanRepository.applyPendingMarks() {
            await plan.refreshOnForeground(forceWidgetUpdate: true)
        }
        PlanSyncHook.request(after: .seconds(1))
        await RewardCenter.shared.presentPending()
    }

    /// Log Score on the Live Activity: finish, then the score sheet.
    package func logScoreFromLink() async {
        await ensureLoaded()
        await plan.ensureStateLoaded()
        guard let current = active else { return }
        let focus = resolvedFocus(current)
        await logAndClear(focus)
        if let chapterID = focus.chapterID {
            qbankTarget = FocusQBankTarget(chapterID: chapterID, taskID: focus.taskID, startedAt: focus.startedAt)
        } else {
            await markDone(focus)
        }
    }

    // MARK: - Start, pause, finish

    /// The play button: starts `task`, or offers to switch when another
    /// timer is running.
    package func start(_ task: PlanTask, showStartPrompt: Bool = true) async {
        await ensureLoaded()
        await plan.ensureStateLoaded()
        warmCardCounts(forChapterID: task.chapterID)
        if let active {
            if active.taskID == task.id {
                if active.isStopped(at: Date()) { await resume() }
                showSheet = true
            } else {
                switchTarget = task
            }
            return
        }
        await begin(task, showStartPrompt: showStartPrompt)
    }

    private func resolveTarget(for task: PlanTask) -> (chapterID: String?, kind: PlanItemKind?) {
        let current = plan.tasks.tasks.first(where: { $0.id == task.id }) ?? task
        if let chapterID = current.chapterID {
            return (chapterID, current.kind ?? .video)
        }
        if let resolved = plan.state.syllabus.resolveChapter(
            title: current.title,
            tagID: current.subjectTagID,
            kind: current.kind,
            tags: plan.subjectTags
        ) {
            return (resolved.chapterID, current.kind ?? resolved.kind ?? .video)
        }
        return (nil, current.kind)
    }

    private func resolvedFocus(_ focus: ActiveFocus) -> ActiveFocus {
        var resolved = focus
        if resolved.chapterID != nil {
            if resolved.kind == nil { resolved.kind = .video }
            return resolved
        }
        if let stored = plan.tasks.tasks.first(where: { $0.id == focus.taskID }) {
            let target = resolveTarget(for: stored)
            resolved.chapterID = target.chapterID
            resolved.kind = resolved.kind ?? target.kind
        }
        if resolved.chapterID == nil,
           let match = plan.state.syllabus.resolveChapter(
               title: focus.title,
               tagID: focus.subjectTagID,
               kind: resolved.kind,
               tags: plan.subjectTags
           ) {
            resolved.chapterID = match.chapterID
            resolved.kind = resolved.kind ?? match.kind
        }
        if resolved.chapterID != nil, resolved.kind == nil {
            resolved.kind = .video
        }
        return resolved
    }

    private func begin(_ task: PlanTask, showStartPrompt: Bool = true) async {
        let previousBreak = activeBreak
        activeBreak = nil
        await settleBreakTask(previousBreak)
        lastOvertimeKey = nil
        let resolved = resolveTarget(for: task)
        var effectiveTask = task
        if effectiveTask.chapterID == nil, let chapterID = resolved.chapterID {
            effectiveTask.chapterID = chapterID
            effectiveTask.kind = resolved.kind
            await plan.editTask(effectiveTask)
        }
        let tag = plan.tag(for: effectiveTask)
        let chapterSubject = resolved.chapterID.flatMap { plan.state.syllabus.location(of: $0)?.subject.name }
        let minutes = max(5, effectiveTask.durationMinutes ?? PlanTask.defaultDuration)
        let new = ActiveFocus(
            taskID: effectiveTask.id,
            taskDay: effectiveTask.day,
            title: effectiveTask.title,
            subjectName: tag?.name ?? chapterSubject,
            colorHex: tag?.colorHex,
            kind: resolved.kind,
            chapterID: resolved.chapterID,
            subjectTagID: tag?.id,
            plannedSeconds: TimeInterval(minutes * 60)
        )
        await save(new, sync: true)
        if showStartPrompt {
            switch resolved.kind {
            case .video, .qbank: startPrompt = .marrow(title: effectiveTask.title)
            case .flashcards: startPrompt = .flashcards(title: effectiveTask.title)
            default: break
            }
        }
    }

    /// Finishes the running timer quietly and starts the waiting task.
    package func confirmSwitch() async {
        guard let next = switchTarget else { return }
        switchTarget = nil
        await plan.ensureStateLoaded()
        if let active { await logAndClear(active) }
        lastLogged = nil
        await begin(next)
    }

    package func pause() async {
        guard let active, !active.isPaused else { return }
        await save(active.paused(), sync: true)
    }

    package func resume() async {
        guard let active else { return }
        let now = Date()
        let settled = active.settled(at: now)
        guard settled.isPaused else { return }
        guard settled.accumulated < settled.cap else {
            message = "This timer reached twice its planned time. Finish it, or start the task again for a new session."
            await save(settled, sync: true)
            return
        }
        await save(settled.resumed(at: now), sync: true)
    }

    package func togglePause() async {
        guard let active else { return }
        if active.isStopped(at: Date()) { await resume() } else { await pause() }
    }

    package func extendActive(minutes: Int) async {
        guard var current = active else { return }
        let addedMinutes = max(1, minutes)
        let added = TimeInterval(addedMinutes * 60)
        current.plannedSeconds += added
        chimedIDs.remove(current.id)
        await save(current, sync: true)
        let projectedMinutes = PlanSchedule.ceilSecondsToGridMinutes(Int(current.plannedSeconds))
        await plan.adjustScheduleForOvertime(taskID: current.taskID, newDurationMinutes: projectedMinutes)
        toast = "Extended by \(addedMinutes)m"
    }

    /// Finish & Log: one tap. Stops the timer, logs the session, marks the
    /// task done and shifts the schedule. A QBank asks for its score instead.
    package func finish() async {
        await ensureLoaded()
        await plan.ensureStateLoaded()
        guard let current = active else { return }
        let focus = resolvedFocus(current)
        let logged = await logAndClear(focus)
        await dismissSheetAndWait()
        if focus.kind == .qbank, let chapterID = focus.chapterID {
            qbankTarget = FocusQBankTarget(chapterID: chapterID, taskID: focus.taskID, startedAt: focus.startedAt)
            return
        }
        if !isAlreadyDone(focus) {
            await markDone(focus)
            // The card says how long it was.
            if RewardCenter.shared.settings.showsTimerCard { return }
        }
        lastLogged = nil
        toast = "Logged \(FocusFormat.duration(logged))"
    }

    /// Stop, log only: logs the session and clears the timer, leaving the
    /// task and the schedule as they are.
    package func finishLogOnly() async {
        await ensureLoaded()
        await plan.ensureStateLoaded()
        guard let current = active else { return }
        let focus = resolvedFocus(current)
        let logged = await logAndClear(focus)
        lastLogged = nil
        await dismissSheetAndWait()
        toast = "Logged \(FocusFormat.duration(logged)) · task left open"
    }

    /// Logs `focus` as a session and clears the timer. Returns the seconds logged.
    @discardableResult
    private func logAndClear(_ focus: ActiveFocus) async -> TimeInterval {
        let session = focus.session(endingAt: Date())
        finishedTimerIDs.insert(focus.id)
        // Any "Did you finish?" question for this timer is answered by finishing it.
        marrowQuestion = nil
        finishPrompt = nil
        if FocusLocalStore.pendingAsk == focus.id { FocusLocalStore.pendingAsk = nil }
        await save(nil, sync: false)
        let day = Calendar.current.startOfDay(for: session.startedAt)
        sessionsByDay[day] = FocusSession.union(sessionsByDay[day] ?? [], [session])
        sessionsByDay[day] = await FocusRepository.add(session)
        PlanSyncHook.request(after: .seconds(1))
        lastLogged = (focus, session.activeSeconds)
        return session.activeSeconds
    }

    /// Answers the finish prompt or Closed Marrow "Mark Watched".
    package func markDone(_ focus: ActiveFocus) async {
        beginReward { $0.id == focus.id }
        await markDoneNow(focus)
        await endReward()
    }

    /// Collects what finishing the last timer earns into one card, until `endReward`.
    private func beginReward(where matches: (ActiveFocus) -> Bool) {
        guard let logged = lastLogged, matches(logged.focus) else { return }
        lastLogged = nil
        RewardCenter.shared.beginTimer(logged.focus, seconds: logged.seconds)
    }

    private func endReward() async {
        await plan.refreshTodayStudySeconds()
        RewardCenter.shared.endTimer()
    }

    private func markDoneNow(_ focus: ActiveFocus) async {
        await plan.ensureStateLoaded()
        let resolved = resolvedFocus(focus)
        let storedTask = plan.tasks.tasks.first { $0.id == resolved.taskID }

        if let chapterID = resolved.chapterID {
            let kind = resolved.kind ?? .video
            if kind == .qbank, plan.progress(chapterID).video == nil {
                await plan.set(.video, chapterID: chapterID, done: true, result: nil, adjustSchedule: false, reward: false)
            }
            await plan.set(kind, chapterID: chapterID, done: true, result: nil, adjustSchedule: false)
            if var task = storedTask, task.chapterID == nil {
                task.chapterID = chapterID
                task.kind = kind
                await plan.editTask(task)
            } else if storedTask == nil {
                _ = try? await PlanTaskRepository.setCustomDone(id: resolved.taskID, done: true)
            }
            if kind == .qbank {
                await finishQBankTask(taskID: resolved.taskID, chapterID: chapterID, result: nil, startedAt: resolved.startedAt)
            } else {
                await plan.adjustScheduleForActualEnd(
                    taskID: resolved.taskID,
                    actualEnd: Date(),
                    actualStart: resolved.startedAt,
                    fromActiveTimer: true
                )
            }
            PlanSyncHook.request(after: .seconds(1))
            await presentNextUpIfApplicable(afterChapterID: chapterID, completedTitle: resolved.title, completedKind: kind)
            return
        } else if let task = storedTask {
            if !plan.isDone(task) {
                await plan.toggleTask(task, adjustSchedule: false)
            }
            await plan.adjustScheduleForActualEnd(
                taskID: resolved.taskID,
                actualEnd: Date(),
                actualStart: resolved.startedAt,
                fromActiveTimer: true
            )
        } else if let updatedTasks = try? await PlanTaskRepository.setCustomDone(id: resolved.taskID, done: true) {
            plan.tasks = updatedTasks
            plan.afterChange()
        }
        PlanSyncHook.request(after: .seconds(1))
    }

    private func isAlreadyDone(_ focus: ActiveFocus) -> Bool {
        guard plan.loaded else { return false }
        let resolved = resolvedFocus(focus)
        if let chapterID = resolved.chapterID, let kind = resolved.kind {
            return plan.progress(chapterID).isDone(kind)
        }
        if let task = plan.tasks.tasks.first(where: { $0.id == resolved.taskID }) {
            return plan.isDone(task)
        }
        return false
    }

    // MARK: - Breaks, Chimes & Chaining

    package func checkCountdownChime(now: Date) {
        if let active, !active.isStopped(at: now) {
            if active.elapsed(at: now) >= active.plannedSeconds,
               chimedIDs.insert(active.id).inserted {
                FocusAudioPlayer.shared.playChime()
            }
            if PlanModel.isDynamicFlowEnabled,
               let task = plan.tasks.tasks.first(where: { $0.id == active.taskID }),
               let taskDay = task.day,
               let startMin = task.startMinutes {
                let currentDur = max(PlanSchedule.gridStepMinutes, task.durationMinutes ?? PlanTask.defaultDuration)
                let elapsed = active.elapsed(at: now)
                var neededDur = currentDur
                if elapsed > TimeInterval(currentDur * 60) {
                    neededDur = max(neededDur, PlanSchedule.ceilSecondsToGridMinutes(Int(elapsed)))
                }
                let dayStart = Calendar.current.startOfDay(for: taskDay)
                let clockMin = Int((now.timeIntervalSince(dayStart) / 60.0).rounded(.down))
                let plannedEnd = startMin + currentDur
                if clockMin > plannedEnd && clockMin <= plannedEnd + 240 {
                    neededDur = max(neededDur, PlanSchedule.ceilToGrid(clockMin) - startMin)
                }
                if neededDur > currentDur {
                    let key = "\(active.id)|\(neededDur)"
                    if lastOvertimeKey != key {
                        lastOvertimeKey = key
                        let targetID = active.taskID
                        let targetDur = neededDur
                        Task { @MainActor [weak self] in
                            await self?.plan.adjustScheduleForOvertime(taskID: targetID, newDurationMinutes: targetDur)
                        }
                    }
                }
            }
        }
        if let brk = activeBreak, !brk.isPaused, brk.isFinished(at: now),
           chimedIDs.insert(brk.id).inserted {
            FocusAudioPlayer.shared.playChime()
            Task { await finishCompletedBreak() }
        }
    }

    /// Starts a break now. It goes on the calendar at this moment with its full length, everything
    /// after it moves down, and its countdown is the floating break timer.
    package func startBreak(minutes: Int, afterChapterID: String? = nil, afterTitle: String? = nil) async {
        let hadSheetOpen = nextUpPrompt != nil
        nextUpPrompt = nil
        if hadSheetOpen {
            try? await Task.sleep(for: .milliseconds(350))
        }
        await plan.ensureStateLoaded()
        let taskID = await plan.startBreakNow(minutes: max(5, minutes))
        activeBreak = FocusBreak(
            durationSeconds: TimeInterval(max(1, minutes) * 60),
            afterChapterID: afterChapterID,
            afterTitle: afterTitle,
            taskID: taskID
        )
        showSheet = true
    }

    /// Finishes the calendar break behind a countdown that ended or was left.
    private func settleBreakTask(_ brk: FocusBreak?) async {
        guard let taskID = brk?.taskID else { return }
        await plan.completeBreak(taskID: taskID)
    }

    package func toggleBreakPause() {
        guard let brk = activeBreak else { return }
        let now = Date()
        activeBreak = brk.isPaused ? brk.resumed(at: now) : brk.paused(at: now)
    }

    package func extendBreak(minutes: Int) {
        guard var brk = activeBreak else { return }
        brk.durationSeconds += TimeInterval(minutes * 60)
        activeBreak = brk
    }

    package func endBreak(reopenNextUp: Bool = true) async {
        guard let brk = activeBreak else { return }
        activeBreak = nil
        await settleBreakTask(brk)
        await dismissSheetAndWait()
        if reopenNextUp, let chapterID = brk.afterChapterID {
            await presentNextUpIfApplicable(afterChapterID: chapterID, completedTitle: brk.afterTitle ?? "Break complete")
        }
    }

    private func finishCompletedBreak() async {
        await endBreak(reopenNextUp: true)
    }

    /// The score sheet after a QBank timer is about to mark the QBank done.
    func qbankSheetWillSave(chapterID: String) {
        beginReward { $0.chapterID == chapterID }
    }

    package func qbankSheetDidSave(chapterID: String, taskID: String? = nil, startedAt: Date? = nil) async {
        await plan.ensureStateLoaded()
        let name = plan.state.syllabus.location(of: chapterID)?.chapter.name ?? "QBank"
        await finishQBankTask(taskID: taskID, chapterID: chapterID, result: nil, startedAt: startedAt)
        PlanSyncHook.request(after: .seconds(1))
        await presentNextUpIfApplicable(afterChapterID: chapterID, completedTitle: "\(name) — QBank", completedKind: .qbank)
        await endReward()
    }

    /// A QBank task on the calendar can be a QBank module, whose done state is separate from the
    /// chapter's. Saving a score for the chapter has to finish the module's task too, and the
    /// rest of the day follows the real finishing time.
    private func finishQBankTask(taskID: String?, chapterID: String?, result: QBankResult?, startedAt: Date?) async {
        guard let taskID, let task = plan.tasks.tasks.first(where: { $0.id == taskID }) else { return }
        if let moduleID = task.qbankModuleID,
           let module = plan.state.syllabus.qbankLocation(of: moduleID)?.module {
            let score = result ?? chapterID.flatMap { plan.progress($0).qbankResult }
            await plan.setQBankModule(module, done: true, result: score, adjustSchedule: false)
        }
        await plan.adjustScheduleForActualEnd(
            taskID: taskID,
            actualEnd: Date(),
            actualStart: startedAt,
            fromActiveTimer: true
        )
    }

    package func presentNextUpIfApplicable(
        afterChapterID chapterID: String?,
        completedTitle: String,
        completedKind: PlanItemKind? = nil
    ) async {
        guard let chapterID else { return }
        await plan.ensureStateLoaded()
        // Card counts come from a search of the collection; waiting on one made this sheet slow.
        // Use what is cached (the timer asks for it when it starts) and refresh in the background.
        warmCardCounts(forChapterID: chapterID)
        guard let step = PlanMath.nextStepAfterFinishing(
            chapterID: chapterID,
            in: plan.state,
            chapterHasCards: { self.plan.hasCards($0) ?? ($0.tag != nil) },
            alwaysFindNextChapter: completedKind == .qbank || completedKind == .flashcards
        ) else { return }
        guard !step.remainingKinds.isEmpty || step.nextChapterID != nil else { return }
        // Just long enough for the sheet that is closing to finish.
        try? await Task.sleep(for: .milliseconds(120))
        guard active == nil, activeBreak == nil else { return }
        let prompt = FocusNextUpPrompt(
            id: UUID().uuidString,
            completedTitle: completedTitle,
            chapterID: step.completedChapterID,
            subjectName: step.subjectName,
            systemName: step.systemName,
            remainingKinds: step.remainingKinds,
            nextChapterID: step.nextChapterID,
            nextChapterName: step.nextChapterName,
            completedKind: completedKind
        )
        // After a timer the card offers the next step, with these choices behind it.
        if !RewardCenter.shared.hold(prompt) { nextUpPrompt = prompt }
    }

    /// Looks up whether the chapter's deck has cards in the background, so the follow-up sheet
    /// doesn't have to wait for it.
    package func warmCardCounts(forChapterID chapterID: String?) {
        guard let chapterID,
              let chapter = plan.state.syllabus.location(of: chapterID)?.chapter,
              chapter.tag != nil,
              plan.hasCards(chapter) == nil
        else { return }
        Task { await plan.loadCardCounts(chapters: [chapter]) }
    }

    /// Starts the next task (QBank, Flashcards, or next chapter Video) chosen
    /// from the post-session sheet: schedules/reuses a today task starting now
    /// and opens the FlipClock timer right away.
    package func startChainedItem(chapterID: String, kind: PlanItemKind, durationMinutes: Int) async {
        nextUpPrompt = nil
        try? await Task.sleep(for: .milliseconds(350))
        await startChapterItem(
            chapterID: chapterID,
            kind: kind,
            durationMinutes: durationMinutes,
            showStartPrompt: false,
            openSheet: true
        )
    }

    /// Starts a chapter task directly from the Plan tab's Up Next card.
    package func startImmediateChapter(chapterID: String, kind: PlanItemKind, durationMinutes: Int? = nil) async {
        await plan.ensureStateLoaded()
        let resolvedDuration = durationMinutes ?? plan.defaultDurationMinutes(for: chapterID, kind: kind)
        await startChapterItem(
            chapterID: chapterID,
            kind: kind,
            durationMinutes: resolvedDuration,
            showStartPrompt: true,
            openSheet: false
        )
    }

    private func startChapterItem(
        chapterID: String,
        kind: PlanItemKind,
        durationMinutes: Int,
        showStartPrompt: Bool,
        openSheet: Bool
    ) async {
        await ensureLoaded()
        await plan.ensureStateLoaded()
        guard let loc = plan.state.syllabus.location(of: chapterID) else { return }
        let now = Date()
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let comps = cal.dateComponents([.hour, .minute], from: now)
        let nowMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let snappedNow = max(0, min(24 * 60 - PlanSchedule.gridStepMinutes, PlanSchedule.snapToGrid(nowMinutes)))
        let clampedDuration = max(5, durationMinutes)

        let targetTask: PlanTask
        if var existing = plan.tasks.tasks.first(where: {
            $0.chapterID == chapterID &&
            $0.kind == kind &&
            !plan.isDone($0) &&
            ($0.day.map { cal.isDate($0, inSameDayAs: today) } ?? false)
        }) {
            let previous = existing
            existing.durationMinutes = clampedDuration
            if existing.startMinutes == nil { existing.startMinutes = snappedNow }
            existing.updatedAt = now
            await plan.editTaskWithReflow(existing, previous: previous, reflowOthers: PlanModel.isDynamicFlowEnabled)
            targetTask = existing
        } else {
            let tagID = plan.subjectTags.tag(forSubjectName: loc.subject.name)?.id
            let created = PlanTask(
                title: PlanTask.chapterTitle(loc.chapter.name, kind: kind),
                day: today,
                reminderMinutes: snappedNow,
                durationMinutes: clampedDuration,
                subjectTagID: tagID,
                chapterID: chapterID,
                kind: kind
            )
            await plan.addTaskWithReflow(created, reflowOthers: PlanModel.isDynamicFlowEnabled)
            targetTask = created
        }
        let previousBreak = activeBreak
        activeBreak = nil
        await settleBreakTask(previousBreak)
        await start(targetTask, showStartPrompt: showStartPrompt)
        if openSheet, active?.taskID == targetTask.id {
            showSheet = true
        }
    }

    // MARK: - Marrow and notifications

    /// `amgi://focus/marrow-closed`, for an automation that opens the app
    /// rather than running the Shortcuts action.
    package func marrowClosedInApp() async {
        await ensureLoaded()
        guard let active, active.kind == .video || active.kind == .qbank else { return }
        marrowQuestion = active
    }

    /// Answers "Did you finish?": logs the session and marks the task, or
    /// for a QBank opens the score sheet.
    package func answerMarrowQuestion(_ asked: ActiveFocus, finished: Bool) async {
        marrowQuestion = nil
        if FocusLocalStore.pendingAsk == asked.id {
            FocusLocalStore.pendingAsk = nil
            await FocusLiveActivities.sync(active)
        }
        guard finished, let current = active, current.id == asked.id else { return }
        await plan.ensureStateLoaded()
        let focus = resolvedFocus(current)
        await logAndClear(focus)
        if focus.kind == .qbank, let chapterID = focus.chapterID {
            qbankTarget = FocusQBankTarget(chapterID: chapterID, taskID: focus.taskID, startedAt: focus.startedAt)
        } else {
            await markDone(focus)
        }
    }

    /// Marks a QBank done with an optional score, and its video watched if
    /// it wasn't, as the score sheet does.
    private func markQBank(_ focus: ActiveFocus, result: QBankResult?) async {
        await plan.ensureStateLoaded()
        let resolved = resolvedFocus(focus)
        guard let chapterID = resolved.chapterID else {
            await markDone(resolved)
            return
        }
        beginReward { $0.id == focus.id }
        if plan.progress(chapterID).video == nil {
            await plan.set(.video, chapterID: chapterID, done: true, result: nil, adjustSchedule: false, reward: false)
        }
        await plan.set(.qbank, chapterID: chapterID, done: true, result: result, adjustSchedule: false)
        if var task = plan.tasks.tasks.first(where: { $0.id == resolved.taskID }), task.chapterID == nil {
            task.chapterID = chapterID
            task.kind = .qbank
            await plan.editTask(task)
        }
        await finishQBankTask(taskID: resolved.taskID, chapterID: chapterID, result: result, startedAt: resolved.startedAt)
        PlanSyncHook.request(after: .seconds(1))
        await presentNextUpIfApplicable(afterChapterID: chapterID, completedTitle: resolved.title, completedKind: .qbank)
        await endReward()
    }

    /// A button on one of the timer's notifications. Mark Watched and Log
    /// Score are answered right there, without opening the app; tapping
    /// the notification itself opens the app and asks, leaving the timer
    /// running until you answer.
    package func handleNotification(action: String, category: String, text: String?) async {
        await ensureLoaded()
        guard let active else { return }
        switch action {
        case FocusNotifications.Action.keepRunning:
            // "Not Now": back to the timer.
            if FocusLocalStore.pendingAsk == active.id {
                FocusLocalStore.pendingAsk = nil
                marrowQuestion = nil
                await FocusLiveActivities.sync(active)
            }
        case FocusNotifications.Action.markWatched:
            await plan.ensureStateLoaded()
            let focus = resolvedFocus(active)
            await logAndClear(focus)
            await markDone(focus)
        case FocusNotifications.Action.logScore:
            await plan.ensureStateLoaded()
            let focus = resolvedFocus(active)
            await logAndClear(focus)
            await markQBank(focus, result: FocusNotifications.parseScore(text))
        case FocusNotifications.Action.finish:
            await finish()
        default:
            if category == FocusNotifications.Category.marrowVideo || category == FocusNotifications.Category.marrowQBank {
                marrowQuestion = active
            } else {
                showSheet = true
            }
        }
    }

    // MARK: - Flashcards

    /// The deck to study for a flashcard task: the deck named like the
    /// task's chapter or title, else a revision deck of the chapter's cards.
    package func flashcardDeck() async -> DeckID? {
        guard let active else { return nil }
        @Dependency(\.deckClient) var deckClient
        let decks = ((try? await deckClient.fetchAll()) ?? []).filter { !$0.isFiltered }
        var names: [String] = []
        var subject = active.subjectName
        if let chapterID = active.chapterID, let location = plan.state.syllabus.location(of: chapterID) {
            names.append(location.chapter.name)
            if let tag = location.chapter.tag, let last = tag.components(separatedBy: "::").last {
                names.append(last)
            }
            subject = location.subject.name
        }
        names.append(active.title)
        if let deck = FocusDeckMatcher.match(names: names, subject: subject, in: decks) {
            return deck
        }
        if let chapterID = active.chapterID {
            return await plan.chapterDeck(chapterID: chapterID)
        }
        message = "No deck matches \"\(active.title)\". Name the task after the deck, or link it to a chapter."
        return nil
    }

    /// Called when the flashcard reviewer closes. Prompts to mark flashcards
    /// completed when a flashcard timer is running (after finishing or studying
    /// cards), or when a chapter's flashcards were finished directly from Plan
    /// or Library.
    package func handleFlashcardsDismissed(
        deckID: DeckID,
        deckName: String,
        didFinish: Bool,
        reviewedCount: Int
    ) async {
        guard didFinish || reviewedCount > 0 else { return }
        // Let the review fullScreenCover finish dismissing before going on.
        try? await Task.sleep(for: .milliseconds(350))
        await ensureLoaded()
        await plan.ensureStateLoaded()

        if let active, active.kind == .flashcards {
            let focus = resolvedFocus(active)
            guard !isAlreadyDone(focus) else { return }
            let prompt = FocusFlashcardsPrompt(
                id: focus.id,
                title: focus.title,
                activeFocus: focus,
                chapterID: focus.chapterID
            )
            if didFinish {
                // Every card is done: finish the task, show the calendar and ask what's next.
                calendarRequest = UUID()
                await confirmFlashcardsCompleted(prompt)
            } else {
                flashcardsPrompt = prompt
            }
            return
        }

        // Opened directly without a timer: only when the deck is finished.
        guard didFinish else { return }
        if let match = plan.matchingChapter(deckID: deckID, deckName: deckName),
           !plan.progress(match.chapterID).isDone(.flashcards) {
            let prompt = FocusFlashcardsPrompt(
                id: match.chapterID,
                title: "\(match.title) — Flashcards",
                activeFocus: nil,
                chapterID: match.chapterID
            )
            calendarRequest = UUID()
            await confirmFlashcardsCompleted(prompt)
        }
    }

    /// Confirms the post-review flashcards completion prompt.
    package func confirmFlashcardsCompleted(_ prompt: FocusFlashcardsPrompt) async {
        flashcardsPrompt = nil
        if let activeFocus = prompt.activeFocus {
            await logAndClear(activeFocus)
            await markDone(activeFocus)
        } else if let chapterID = prompt.chapterID {
            await plan.ensureStateLoaded()
            await plan.set(.flashcards, chapterID: chapterID, done: true, result: nil)
            PlanSyncHook.request(after: .seconds(1))
            await presentNextUpIfApplicable(afterChapterID: chapterID, completedTitle: prompt.title, completedKind: .flashcards)
        }
    }

    // MARK: - Calendar

    /// The studying done on `task` on `day`: logged sessions plus the
    /// running timer, as blocks for the timeline.
    package func blocks(for task: PlanTask, on day: Date, now: Date = Date()) -> [FocusBlock] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        var result = (sessionsByDay[start] ?? [])
            .filter { $0.taskID == task.id }
            .map { FocusBlock(id: $0.id, start: $0.startedAt, end: $0.endedAt, seconds: $0.activeSeconds, isActive: false) }
        if let active, active.taskID == task.id, cal.isDate(active.startedAt, inSameDayAs: day) {
            let settled = active.settled(at: now)
            let end = settled.isPaused ? (settled.pausedAt ?? now) : now
            result.removeAll { $0.id == active.id }
            result.append(FocusBlock(id: active.id, start: active.startedAt, end: max(end, active.startedAt), seconds: settled.elapsed(at: now), isActive: true))
        }
        return result
    }

    // MARK: - Logged time

    /// The logged sessions for `task`, from the days around it.
    package func loggedSessions(for task: PlanTask) async -> [FocusSession] {
        let cal = Calendar.current
        var days: Set<Date> = []
        if let day = task.day {
            let start = cal.startOfDay(for: day)
            days.insert(start)
            if let next = cal.date(byAdding: .day, value: 1, to: start) { days.insert(next) }
            if let previous = cal.date(byAdding: .day, value: -1, to: start) { days.insert(previous) }
        }
        days.insert(cal.startOfDay(for: Date()))
        for day in sessionsByDay.keys { days.insert(day) }
        var found: [FocusSession] = []
        for day in days {
            await loadSessions(on: day)
            found += (sessionsByDay[day] ?? []).filter { $0.taskID == task.id }
        }
        return FocusSession.union([], found).sorted { $0.startedAt < $1.startedAt }
    }

    /// Saves an edit to a logged session. The planned block and the tasks
    /// after it stay where they are.
    package func saveLoggedSession(_ session: FocusSession, previousStart: Date?) async {
        let cal = Calendar.current
        let result = await FocusRepository.update(session, previousStart: previousStart)
        sessionsByDay[cal.startOfDay(for: session.startedAt)] = result
        if let previousStart { await loadSessions(on: previousStart) }
        await afterLoggedTimeChange()
    }

    package func deleteLoggedSession(_ session: FocusSession) async {
        let cal = Calendar.current
        let result = await FocusRepository.delete(session)
        sessionsByDay[cal.startOfDay(for: session.startedAt)] = result
        await afterLoggedTimeChange()
    }

    /// Adds time to a task done without the timer.
    package func addManualSession(for task: PlanTask, startedAt: Date, seconds: TimeInterval) async {
        await plan.ensureStateLoaded()
        let target = resolveTarget(for: task)
        let session = FocusSession.manual(
            for: task,
            kind: target.kind,
            chapterID: target.chapterID,
            startedAt: startedAt,
            seconds: seconds
        )
        let cal = Calendar.current
        sessionsByDay[cal.startOfDay(for: startedAt)] = await FocusRepository.add(session)
        await afterLoggedTimeChange()
    }

    private func afterLoggedTimeChange() async {
        await plan.refreshTodayStudySeconds()
        PlanSyncHook.request(after: .seconds(1))
    }

    /// Whether `task` is the one being timed.
    package func isActive(_ task: PlanTask) -> Bool {
        active?.taskID == task.id
    }
}

/// Picks the deck a flashcard task means by name.
package enum FocusDeckMatcher {
    package static func match(names: [String], subject: String?, in decks: [DeckInfo]) -> DeckID? {
        func norm(_ s: String) -> String { SubjectTagList.normalise(s) }
        func leaf(_ deck: DeckInfo) -> String { norm(deck.name.components(separatedBy: "::").last ?? deck.name) }
        let subjectKey = subject.map(norm)
        func best(_ candidates: [DeckInfo]) -> DeckID? {
            guard !candidates.isEmpty else { return nil }
            if let subjectKey, let inSubject = candidates.first(where: { norm($0.name).contains(subjectKey) }) {
                return inSubject.id
            }
            return candidates.first?.id
        }
        let keys = names.map(norm).filter { $0.count >= 3 }
        for key in keys {
            if let id = best(decks.filter { leaf($0) == key }) { return id }
        }
        for key in keys where key.count >= 4 {
            if let id = best(decks.filter { let l = leaf($0); return l.count >= 4 && (l.contains(key) || key.contains(l)) }) {
                return id
            }
        }
        return nil
    }
}
