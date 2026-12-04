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
    private var activeUpdatedAt: Date = .distantPast
    /// Logged sessions by start of day.
    package private(set) var sessionsByDay: [Date: [FocusSession]] = [:]

    package var showSheet = false
    package var startPrompt: FocusStartPrompt?
    package var finishPrompt: FocusFinishPrompt?
    package var qbankTarget: FocusQBankTarget?
    /// A task waiting to start once the running timer is finished.
    package var switchTarget: PlanTask?
    /// "Did you finish?" after leaving Marrow, asked in the app. The timer
    /// keeps running until it's answered.
    package var marrowQuestion: ActiveFocus?
    package var message: String?

    private var loaded = false
    private var log: Logger { Log.plan }

    private init() {}

    private var plan: PlanModel { PlanModel.shared }

    // MARK: - Loading

    /// Reads this device's copy and the synced copy, keeps whichever changed
    /// last, and writes it back to the other.
    package func load() async {
        let local = FocusLocalStore.loadRecord()
        let synced = await FocusRepository.loadActive()
        if let best = ActiveFocusRecord.newest(local, synced) {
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

    // MARK: - Saving

    /// Saves a change to the timer everywhere it lives.
    private func save(_ new: ActiveFocus?, sync: Bool) async {
        let now = Date()
        let record = ActiveFocusRecord(active: new, updatedAt: now)
        if new?.id != FocusLocalStore.pendingAsk { FocusLocalStore.pendingAsk = nil }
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

    /// The Live Activity's Pause button changed the local copy: save it to
    /// the synced copy and refresh the screen.
    package func localCopyChanged() async {
        if let local = FocusLocalStore.loadRecord(), local.updatedAt > activeUpdatedAt {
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
        // Mark Watched queued the chapter mark.
        if await PlanRepository.applyPendingMarks(), plan.loaded {
            await plan.reloadAfterSync()
            plan.afterChange()
        }
        PlanSyncHook.request(after: .seconds(1))
    }

    /// Log Score on the Live Activity: finish, then the score sheet.
    package func logScoreFromLink() async {
        await ensureLoaded()
        guard let active else { return }
        await logAndClear(active)
        if let chapterID = active.chapterID {
            qbankTarget = FocusQBankTarget(chapterID: chapterID)
        } else {
            await markDone(active)
        }
    }

    // MARK: - Start, pause, finish

    /// The play button: starts `task`, or offers to switch when another
    /// timer is running.
    package func start(_ task: PlanTask) async {
        await ensureLoaded()
        if let active {
            if active.taskID == task.id {
                if active.isStopped(at: Date()) { await resume() }
                showSheet = true
            } else {
                switchTarget = task
            }
            return
        }
        await begin(task)
    }

    private func begin(_ task: PlanTask) async {
        let tag = plan.tag(for: task)
        let chapterSubject = task.chapterID.flatMap { plan.state.syllabus.location(of: $0)?.subject.name }
        let minutes = max(5, task.durationMinutes ?? PlanTask.defaultDuration)
        let new = ActiveFocus(
            taskID: task.id,
            taskDay: task.day,
            title: task.title,
            subjectName: tag?.name ?? chapterSubject,
            colorHex: tag?.colorHex,
            kind: task.kind,
            chapterID: task.chapterID,
            subjectTagID: tag?.id,
            plannedSeconds: TimeInterval(minutes * 60)
        )
        await save(new, sync: true)
        switch task.kind {
        case .video, .qbank: startPrompt = .marrow(title: task.title)
        case .flashcards: startPrompt = .flashcards(title: task.title)
        default: break
        }
    }

    /// Finishes the running timer quietly and starts the waiting task.
    package func confirmSwitch() async {
        guard let next = switchTarget else { return }
        switchTarget = nil
        if let active { await logAndClear(active) }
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

    /// Finish & Log: logs the session, then asks the follow-up question for
    /// the kind of task (mark watched, QBank score, mark done).
    package func finish() async {
        await ensureLoaded()
        guard let active else { return }
        let logged = await logAndClear(active)
        if showSheet {
            showSheet = false
            // Let the sheet finish closing, or the prompt can't present.
            try? await Task.sleep(for: .milliseconds(500))
        }
        askFollowUp(for: active, logged: logged)
    }

    private func askFollowUp(for focus: ActiveFocus, logged: TimeInterval) {
        if isAlreadyDone(focus) { return }
        if focus.kind == .qbank, let chapterID = focus.chapterID {
            qbankTarget = FocusQBankTarget(chapterID: chapterID)
        } else {
            finishPrompt = FocusFinishPrompt(focus: focus, logged: logged)
        }
    }

    /// Logs `focus` as a session and clears the timer. Returns the seconds logged.
    @discardableResult
    private func logAndClear(_ focus: ActiveFocus) async -> TimeInterval {
        let session = focus.session(endingAt: Date())
        await save(nil, sync: false)
        let day = Calendar.current.startOfDay(for: session.startedAt)
        sessionsByDay[day] = FocusSession.union(sessionsByDay[day] ?? [], [session])
        sessionsByDay[day] = await FocusRepository.add(session)
        PlanSyncHook.request(after: .seconds(1))
        return session.activeSeconds
    }

    /// Answers the finish prompt.
    package func markDone(_ focus: ActiveFocus) async {
        if let chapterID = focus.chapterID, let kind = focus.kind {
            if plan.loaded {
                await plan.set(kind, chapterID: chapterID, done: true, result: nil)
            } else {
                _ = try? await PlanRepository.setDone(kind, chapterID: chapterID, done: true)
            }
        } else if let task = plan.tasks.tasks.first(where: { $0.id == focus.taskID }) {
            if !plan.isDone(task) { await plan.toggleTask(task) }
        } else {
            _ = try? await PlanTaskRepository.setCustomDone(id: focus.taskID, done: true)
        }
        PlanSyncHook.request(after: .seconds(1))
    }

    private func isAlreadyDone(_ focus: ActiveFocus) -> Bool {
        guard plan.loaded else { return false }
        if let chapterID = focus.chapterID, let kind = focus.kind {
            return plan.progress(chapterID).isDone(kind)
        }
        if let task = plan.tasks.tasks.first(where: { $0.id == focus.taskID }) {
            return plan.isDone(task)
        }
        return false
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
    package func answerMarrowQuestion(finished: Bool) async {
        guard let asked = marrowQuestion else { return }
        marrowQuestion = nil
        if FocusLocalStore.pendingAsk == asked.id {
            FocusLocalStore.pendingAsk = nil
            await FocusLiveActivities.sync(active)
        }
        guard finished, let active, active.id == asked.id else { return }
        await logAndClear(active)
        if active.kind == .qbank, let chapterID = active.chapterID {
            qbankTarget = FocusQBankTarget(chapterID: chapterID)
        } else {
            await markDone(active)
        }
    }

    /// Marks a QBank done with an optional score, and its video watched if
    /// it wasn't, as the score sheet does.
    private func markQBank(_ focus: ActiveFocus, result: QBankResult?) async {
        guard let chapterID = focus.chapterID else {
            await markDone(focus)
            return
        }
        if plan.loaded {
            if plan.progress(chapterID).video == nil {
                await plan.set(.video, chapterID: chapterID, done: true, result: nil)
            }
            await plan.set(.qbank, chapterID: chapterID, done: true, result: result)
        } else {
            let watched = (try? await PlanRepository.load())?.progress[chapterID].video != nil
            if !watched { _ = try? await PlanRepository.setDone(.video, chapterID: chapterID, done: true) }
            _ = try? await PlanRepository.setDone(.qbank, chapterID: chapterID, done: true, result: result)
        }
        PlanSyncHook.request(after: .seconds(1))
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
            await logAndClear(active)
            await markDone(active)
        case FocusNotifications.Action.logScore:
            await logAndClear(active)
            await markQBank(active, result: FocusNotifications.parseScore(text))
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
