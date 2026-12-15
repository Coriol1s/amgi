//
//  PlanModel.swift
//  PlanFeature
//

import AnkiClients
package import AppCore
import AppShared
import AnkiKit
import Dependencies
package import Foundation
import Observation
import OSLog
import SwiftUI
import Theme
import UIKit

/// One due deck row on the Plan tab.
struct PlanDueDeck: Identifiable, Equatable, Codable {
    var id: DeckID
    var name: String
    var due: Int
}

/// Cards due across the collection, as the old Study tab showed them.
struct PlanCardsSummary: Equatable, Codable {
    var total: Int = 0
    var newCount: Int = 0
    var learnCount: Int = 0
    var reviewCount: Int = 0
    var reviewedToday: Int = 0
    /// The top-level deck with the most due cards: what Begin Session opens.
    var sessionDeck: DeckID?
    var dueDecks: [PlanDueDeck] = []
}

@Observable
@MainActor
package final class PlanModel {
    /// One model for the Plan and Calendar tabs, so a task added in one
    /// shows in the other straight away.
    package static let shared = PlanModel()

    package var state = PlanState() { didSet { stateVersion &+= 1 } }
    /// Subject tags and their colours.
    package var subjectTags = SubjectTagList()
    package var loaded = false
    var errorMessage: String?
    var cards = PlanCardsSummary()
    /// Card counts per chapter id, filled lazily as subjects are opened.
    var chapterCards: [String: PlanRepository.CardCounts] = [:] { didSet { cardsVersion &+= 1 } }
    /// Card counts per subject id.
    var subjectCards: [String: PlanRepository.CardCounts] = [:]
    /// Planner tasks.
    package var tasks = PlanTaskList() { didSet { tasksVersion &+= 1 } }
    /// Flashcard weakness per chapter id (last computed results).
    var weakness: [String: ChapterWeakness] = WeaknessCache.load()
    /// 0…1 while weak areas are being worked out.
    var weaknessProgress: Double?
    /// True while batch-matching Schema topics against Anki flashcards.
    var isMatchingSchemas = false
    var schemaMatchProgress: Double = 0
    /// A finished chapter, system or subject to celebrate.
    var celebration: PlanCelebration?
    /// A short note shown after an action (e.g. cards unsuspended).
    var toast: String?
    /// Total focused seconds logged today across completed, non-deleted tasks.
    var todayStudySeconds: TimeInterval = 0 { didSet { studyTimeVersion &+= 1 } }
    /// Cached deck review active days from widget snapshot (refreshed off main render pass).
    private var cachedReviewActiveDays: Set<Date> = []
    /// Deep-linked target when tapping the Planning Reminder notification.
    package var pendingPlanDayTarget: PlanReminderTargetDay?

    @ObservationIgnored @Dependency(\.collectionStore) private var store
    @ObservationIgnored private var mutationGeneration = 0
    /// Chapters opened via `chapterDeck(chapterID:)`, keyed by the built filtered deck ID.
    @ObservationIgnored var openedChapterByDeckID: [DeckID: String] = [:]
    @ObservationIgnored private var stateVersion: Int = 0
    @ObservationIgnored private var tasksVersion: Int = 0
    @ObservationIgnored private var cardsVersion: Int = 0
    @ObservationIgnored private var studyTimeVersion: Int = 0
    @ObservationIgnored private var widgetWriteTask: Task<Void, Never>?
    @ObservationIgnored private var derivedCache = DerivedCache()

    private struct DerivedCache {
        var tally: (ver: Int, value: PlanTally)?
        var overallFraction: (ver: Int, value: Double)?
        var pace: (ver: Int, value: PlanPace)?
        var nextPerSystem: (stateVer: Int, cardsVer: Int, value: [PlanMath.SystemNextItem])?
        var videoWorkload: (ver: Int, value: VideoWorkload)?
        var dueRevisions: (ver: Int, value: [SpacedRevisionItem])?
        var currentProjection: (stateVer: Int, studyVer: Int, value: TimeframeProjection?)?
        var streak: (ver: Int, reviewDays: Set<Date>, value: Int)?
        var locationMap: (ver: Int, map: [String: (subject: PlanSubject, system: PlanSystem, chapter: PlanChapter)])?
        var qbankLocationMap: (ver: Int, map: [String: (subject: PlanSubject, module: PlanQBankModule)])?
        var qbankHealthBySubject: [String: (modules: [PlanQBankModule], duplicates: Int, noisy: Int)] = [:]
        var lectureDupsBySubject: [String: (systems: [PlanSystem], duplicates: Int)] = [:]
    }

    // MARK: Derived

    var tally: PlanTally {
        _ = state
        if let c = derivedCache.tally, c.ver == stateVersion { return c.value }
        let value = PlanMath.tally(state.syllabus.allChapters, progress: state.progress)
        derivedCache.tally = (stateVersion, value)
        return value
    }

    var overallFraction: Double {
        _ = state
        if let c = derivedCache.overallFraction, c.ver == stateVersion { return c.value }
        let value = PlanMath.overallFraction(in: state)
        derivedCache.overallFraction = (stateVersion, value)
        return value
    }

    var pace: PlanPace {
        _ = state
        if let c = derivedCache.pace, c.ver == stateVersion { return c.value }
        let value = PlanMath.pace(state)
        derivedCache.pace = (stateVersion, value)
        return value
    }

    var next: PlanNextItem? { PlanMath.next(in: state) }
    var nextVideo: PlanNextItem? { PlanMath.next(in: state, preferring: .video) }

    var nextPerSystem: [PlanMath.SystemNextItem] {
        _ = state
        _ = chapterCards
        if let c = derivedCache.nextPerSystem, c.stateVer == stateVersion, c.cardsVer == cardsVersion {
            return c.value
        }
        let value = PlanMath.nextPerSystem(in: state) { chapter in
            self.hasCards(chapter) ?? (!chapter.allTags.isEmpty)
        }
        derivedCache.nextPerSystem = (stateVersion, cardsVersion, value)
        return value
    }

    var missedTodayTasks: [PlanTask] {
        PlanSchedule.missedToday(in: tasks, progress: state.progress)
    }
    /// Videos and QBanks done in the current study day (work after midnight, before the study start, still counts toward yesterday).
    var today: (videos: Int, qbanks: Int) { PlanMath.today(state.progress, now: wrapUpDay, window: wrapUpWindow) }
    var daysLeft: Int? { PlanMath.daysUntilExam(state.settings) }

    var streak: Int {
        _ = state
        let reviewDays = cachedReviewActiveDays
        if let c = derivedCache.streak, c.ver == stateVersion, c.reviewDays == reviewDays {
            return c.value
        }
        let value = PlanMath.streak(activeDays: PlanMath.activeDays(state.progress).union(reviewDays))
        derivedCache.streak = (stateVersion, reviewDays, value)
        return value
    }

    var needsSetup: Bool { loaded && state.settings.examDate == nil }

    var videoWorkload: VideoWorkload {
        _ = state
        if let c = derivedCache.videoWorkload, c.ver == stateVersion { return c.value }
        let value = PlanMath.remainingVideoWorkload(in: state)
        derivedCache.videoWorkload = (stateVersion, value)
        return value
    }

    func videoWorkload(for chapters: [PlanChapter]) -> VideoWorkload {
        PlanMath.remainingVideoWorkload(in: state, chapters: chapters)
    }

    var dueRevisions: [SpacedRevisionItem] {
        _ = state
        if let c = derivedCache.dueRevisions, c.ver == stateVersion { return c.value }
        let value = PlanMath.dueSpacedRevisions(in: state)
        derivedCache.dueRevisions = (stateVersion, value)
        return value
    }

    var currentProjection: TimeframeProjection? {
        _ = state
        _ = todayStudySeconds
        if let c = derivedCache.currentProjection, c.stateVer == stateVersion, c.studyVer == studyTimeVersion {
            return c.value
        }
        guard !state.syllabus.allChapters.isEmpty else {
            derivedCache.currentProjection = (stateVersion, studyTimeVersion, nil)
            return nil
        }
        let targetDate = state.settings.effectiveTargetDate
            ?? Calendar.current.date(byAdding: .month, value: 3, to: Date())
            ?? Date()
        let value = PlanMath.timeframeProjection(
            state: state,
            targetDate: targetDate,
            studyDaysPerWeek: state.settings.studyDaysPerWeek,
            includeQBank: state.settings.calculatorIncludeQBank,
            includeFlashcards: state.settings.calculatorIncludeFlashcards,
            qbankMinutesPerChapter: state.settings.calculatorQBankMinutesPerChapter,
            flashcardsMinutesPerDay: state.settings.calculatorFlashcardsMinutesPerDay,
            studiedTodaySeconds: todayStudySeconds
        )
        derivedCache.currentProjection = (stateVersion, studyTimeVersion, value)
        return value
    }

    func progress(_ chapterID: String) -> ChapterProgress { state.progress[chapterID] }

    func qbankHealth(for subject: PlanSubject) -> (duplicates: Int, noisy: Int) {
        if let cached = derivedCache.qbankHealthBySubject[subject.id],
           cached.modules == subject.qbankModules {
            return (cached.duplicates, cached.noisy)
        }
        let dups = QBankIndexExtractor.duplicateModuleGroupCount(in: subject)
        let noisy = QBankIndexExtractor.suspiciousModuleCount(in: subject)
        derivedCache.qbankHealthBySubject[subject.id] = (subject.qbankModules, dups, noisy)
        return (dups, noisy)
    }

    func lectureDuplicateCount(for subject: PlanSubject) -> Int {
        if let cached = derivedCache.lectureDupsBySubject[subject.id],
           cached.systems == subject.systems {
            return cached.duplicates
        }
        let dups = SyllabusBuilder.duplicateGroupCount(in: subject)
        derivedCache.lectureDupsBySubject[subject.id] = (subject.systems, dups)
        return dups
    }

    func cachedLocation(of chapterID: String) -> (subject: PlanSubject, system: PlanSystem, chapter: PlanChapter)? {
        _ = state
        if let cache = derivedCache.locationMap, cache.ver == stateVersion {
            return cache.map[chapterID]
        }
        var map: [String: (PlanSubject, PlanSystem, PlanChapter)] = [:]
        for subject in state.syllabus.subjects {
            for system in subject.systems {
                for chapter in system.chapters {
                    map[chapter.id] = (subject, system, chapter)
                }
            }
        }
        derivedCache.locationMap = (stateVersion, map)
        return map[chapterID]
    }

    func cachedQBankLocation(of moduleID: String) -> (subject: PlanSubject, module: PlanQBankModule)? {
        _ = state
        if let cache = derivedCache.qbankLocationMap, cache.ver == stateVersion {
            return cache.map[moduleID]
        }
        var map: [String: (PlanSubject, PlanQBankModule)] = [:]
        for subject in state.syllabus.subjects {
            for mod in subject.qbankModules {
                map[mod.id] = (subject, mod)
            }
        }
        derivedCache.qbankLocationMap = (stateVersion, map)
        return map[moduleID]
    }

    // MARK: Loading

    /// True while a load runs over what is already on screen.
    var refreshing = false
    @ObservationIgnored private var lastLoadKey: AnyHashable?

    /// Both tabs ask for a load when they appear; only the first ask for a
    /// given collection state does the work.
    func loadIfNeeded(key: AnyHashable) async {
        guard key != lastLoadKey else { return }
        lastLoadKey = key
        await load()
    }

    private var profileID: String { AccountStore.shared.current.id }

    /// Shows the last saved copy at once, so a cold launch isn't blank.
    func restoreFromCache() {
        guard !loaded, let cache = PlanLaunchCache.read(profile: profileID) else { return }
        state = PlanState(
            settings: cache.settings,
            syllabus: cache.syllabus,
            progress: cache.progress,
            videoDurations: cache.videoDurations
        )
        tasks = cache.tasks
        subjectTags = cache.subjectTags
        cards = cache.cards
        loaded = true
        refreshReviewActiveDaysInBackground()
    }

    private func refreshReviewActiveDaysInBackground() {
        Task { [weak self] in
            let days = await Task.detached(priority: .utility) {
                PlanRepository.reviewActiveDays()
            }.value
            guard let self, self.cachedReviewActiveDays != days else { return }
            self.cachedReviewActiveDays = days
        }
    }

    private func saveCache() {
        PlanLaunchCache(
            settings: state.settings,
            syllabus: state.syllabus,
            progress: state.progress,
            videoDurations: state.videoDurations,
            tasks: tasks,
            subjectTags: subjectTags,
            cards: cards
        ).write(profile: profileID)
    }

    /// Loads in two steps: first the saved plan and tasks (quick reads),
    /// shown as soon as they arrive; then the slower tag scan and due-card
    /// counts, which update the screen when done.
    package func load() async {
        restoreFromCache()
        refreshing = true
        defer { refreshing = false }
        let startGeneration = mutationGeneration
        do {
            await PlanRepository.applyPendingMarks()
            var loadedState = try await PlanRepository.load()
            var loadedTasks = try await PlanTaskRepository.load()
            let loadedTags = await PlanRepository.loadSubjectTags()
            if mutationGeneration != startGeneration {
                loadedState = try await PlanRepository.load()
                loadedTasks = try await PlanTaskRepository.load()
            }
            if loadedState != state { state = loadedState }
            if loadedTasks != tasks { tasks = loadedTasks }
            if loadedTags != subjectTags { subjectTags = loadedTags }
            loaded = true
            errorMessage = nil
        } catch {
            Log.plan.error("Plan load failed: \(error)")
            errorMessage = "Couldn't load your plan. Pull down to try again."
            loaded = true
        }
        await loadCards()
        if let syllabus = try? await PlanRepository.refreshSyllabusFromTags(state.syllabus), syllabus != state.syllabus {
            state.syllabus = syllabus
        }
        var normalizedSyllabus = SyllabusBuilder.normalizeCapitalization(in: state.syllabus)
        for sIdx in normalizedSyllabus.subjects.indices {
            let subj = normalizedSyllabus.subjects[sIdx]
            for qIdx in normalizedSyllabus.subjects[sIdx].qbankModules.indices where normalizedSyllabus.subjects[sIdx].qbankModules[qIdx].systemID == nil {
                if let matched = subj.resolvedSystemID(for: normalizedSyllabus.subjects[sIdx].qbankModules[qIdx]) {
                    normalizedSyllabus.subjects[sIdx].qbankModules[qIdx].systemID = matched
                }
            }
        }
        if normalizedSyllabus != state.syllabus {
            state.syllabus = normalizedSyllabus
            try? await PlanRepository.saveSyllabus(normalizedSyllabus)
        }
        _ = await PlanRepository.loadReminderSettings()
        _ = await PlanRepository.loadRingSettings()
        await refreshTodayStudySeconds()
        refreshReviewActiveDaysInBackground()
        saveCache()
        scheduleWidgetSnapshotWrite()
        await PlanNotifications.reschedule(state: state, tasks: tasks, cardsDue: cards.total)
    }

    /// Quick load of plan state, tasks and subject tags without waiting for
    /// card counts, so timer start and background notification actions always
    /// have the syllabus and progress ready.
    func ensureStateLoaded() async {
        guard !loaded else { return }
        restoreFromCache()
        await PlanRepository.applyPendingMarks()
        if let loadedState = try? await PlanRepository.load() { state = loadedState }
        if let loadedTasks = try? await PlanTaskRepository.load() { tasks = loadedTasks }
        subjectTags = await PlanRepository.loadSubjectTags()
        if state.syllabus.subjects.isEmpty,
           let syllabus = try? await PlanRepository.refreshSyllabusFromTags(state.syllabus) {
            state.syllabus = syllabus
        }
        loaded = true
    }

    /// Re-run after any change: widgets and notifications follow the plan.
    func afterChange() {
        saveCache()
        scheduleWidgetSnapshotWrite()
        let state = self.state, tasks = self.tasks, due = cards.total
        Task { await PlanNotifications.reschedule(state: state, tasks: tasks, cardsDue: due) }
        Task { await self.refreshTodayStudySeconds() }
        // Send the change to the other device soon, batching quick edits.
        PlanSyncHook.request(after: .seconds(5))
    }

    private func scheduleWidgetSnapshotWrite() {
        widgetWriteTask?.cancel()
        let state = self.state, tasks = self.tasks, due = cards.total, tags = self.subjectTags
        widgetWriteTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            PlanRepository.writeWidgetSnapshot(state, cardsDue: due, tasks: tasks, tags: tags)
        }
    }

    /// Re-reads progress, tasks and tag colours after a sync, without the
    /// slower card counts and tag scan of `load()`.
    func reloadAfterSync() async {
        guard loaded else { return }
        await PlanRepository.applyPendingMarks()
        if let loadedState = try? await PlanRepository.load(), loadedState != state { state = loadedState }
        if let loadedTasks = try? await PlanTaskRepository.load(), loadedTasks != tasks { tasks = loadedTasks }
        let loadedTags = await PlanRepository.loadSubjectTags()
        if loadedTags != subjectTags { subjectTags = loadedTags }
        _ = await PlanRepository.loadReminderSettings()
        _ = await PlanRepository.loadRingSettings()
        await refreshTodayStudySeconds()
        refreshReviewActiveDaysInBackground()
        saveCache()
        scheduleWidgetSnapshotWrite()
        await PlanNotifications.reschedule(state: state, tasks: tasks, cardsDue: cards.total)
    }

    func refreshTodayStudySeconds() async {
        let totals = await todayStudyTotals(on: wrapUpDay, window: wrapUpWindow)
        todayStudySeconds = totals.todaySeconds
    }

    /// Syncs in-memory state with the repository when returning to the
    /// foreground or after pending/background marks are applied.
    package func refreshOnForeground(forceWidgetUpdate: Bool = false) async {
        guard loaded || forceWidgetUpdate else { return }
        if !loaded {
            await ensureStateLoaded()
            await refreshTodayStudySeconds()
            await repairEarlyCompletedTasks()
            afterChange()
            return
        }
        var changed = forceWidgetUpdate
        if let loadedState = try? await PlanRepository.load(), loadedState != state {
            state = loadedState
            changed = true
        }
        if let loadedTasks = try? await PlanTaskRepository.load(), loadedTasks != tasks {
            tasks = loadedTasks
            changed = true
        }
        let loadedTags = await PlanRepository.loadSubjectTags()
        if loadedTags != subjectTags {
            subjectTags = loadedTags
            changed = true
        }
        refreshReviewActiveDaysInBackground()
        await refreshTodayStudySeconds()
        await repairEarlyCompletedTasks()
        if changed {
            saveCache()
            scheduleWidgetSnapshotWrite()
            await PlanNotifications.reschedule(state: state, tasks: tasks, cardsDue: cards.total)
        }
    }

    private func loadCards() async {
        guard let tree = try? await store.tree() else { return }
        func due(_ counts: DeckCounts) -> Int {
            ReviewPreferences.dueCount(new: counts.newCount, learn: counts.learnCount, review: counts.reviewCount)
        }
        var summary = PlanCardsSummary()
        summary.total = tree.reduce(0) { $0 + due($1.counts) }
        summary.newCount = tree.reduce(0) { $0 + $1.counts.newCount }
        summary.learnCount = tree.reduce(0) { $0 + $1.counts.learnCount }
        summary.reviewCount = tree.reduce(0) { $0 + $1.counts.reviewCount }
        summary.sessionDeck = tree.filter { due($0.counts) > 0 }.max { due($0.counts) < due($1.counts) }?.id
        summary.reviewedToday = WidgetSnapshotStore.read(deckId: 0)?.reviewedToday ?? 0

        // Leaf decks with cards due, most first.
        func leaves(_ nodes: [DeckTreeNode]) -> [DeckTreeNode] {
            nodes.flatMap { $0.children.isEmpty ? [$0] : leaves($0.children) }
        }
        summary.dueDecks = leaves(tree)
            .filter { due($0.counts) > 0 }
            .sorted { due($0.counts) > due($1.counts) }
            .prefix(5)
            .map { PlanDueDeck(id: $0.id, name: $0.name, due: due($0.counts)) }
        cards = summary
    }

    /// Counts for a few chapters only, e.g. one system in the task editor.
    func loadCardCounts(chapters: [PlanChapter]) async {
        var batch: [String: PlanRepository.CardCounts] = [:]
        for chapter in chapters where chapterCards[chapter.id] == nil {
            if Task.isCancelled { break }
            guard let query = PlanRepository.tagQuery(for: chapter) else { continue }
            if let counts = await PlanRepository.cardCounts(forTagQuery: query) {
                batch[chapter.id] = counts
                if batch.count >= 15 {
                    chapterCards.merge(batch) { _, new in new }
                    batch.removeAll(keepingCapacity: true)
                }
            }
        }
        if !batch.isEmpty {
            chapterCards.merge(batch) { _, new in new }
        }
    }

    func loadCardCounts(for subject: PlanSubject, prioritizedSystemIDs: Set<String> = []) async {
        if let query = subject.cardQuery, subjectCards[subject.id] == nil {
            if Task.isCancelled { return }
            subjectCards[subject.id] = await PlanRepository.cardCounts(forTagQuery: query)
        }
        var prioritized: [PlanChapter] = []
        var remaining: [PlanChapter] = []
        for system in subject.systems {
            let isPriority = prioritizedSystemIDs.contains(system.id)
            for chapter in system.chapters where chapterCards[chapter.id] == nil {
                if isPriority {
                    prioritized.append(chapter)
                } else {
                    remaining.append(chapter)
                }
            }
        }
        await loadCardCounts(chapters: prioritized + remaining)
    }

    // MARK: Editing

    package static var isDynamicFlowEnabled: Bool {
        if UserDefaults.standard.object(forKey: "vitals.calendar.dynamicFlow") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "vitals.calendar.dynamicFlow")
    }

    func toggle(_ kind: PlanItemKind, chapterID: String) async {
        let done = !state.progress[chapterID].isDone(kind)
        await set(kind, chapterID: chapterID, done: done, result: nil)
    }

    package func set(
        _ kind: PlanItemKind,
        chapterID: String,
        done: Bool,
        result: QBankResult?,
        adjustSchedule: Bool = true
    ) async {
        mutationGeneration += 1
        let now = Date()
        let wasComplete = state.progress[chapterID].isComplete
        // Update the screen first, then persist.
        var p = state.progress[chapterID]
        p.set(kind, done: done)
        if kind == .qbank, done { p.qbankResult = result }
        state.progress[chapterID] = p
        do {
            state.progress = try await PlanRepository.setDone(kind, chapterID: chapterID, done: done, result: result)
        } catch {
            Log.plan.error("Saving progress failed: \(error)")
            errorMessage = "Couldn't save that change."
        }
        afterChange()
        if done, adjustSchedule {
            if let timedToday = scheduledTask(near: now, where: { task in
                task.chapterID == chapterID && (task.kind ?? .video) == kind
            }) {
                await adjustScheduleForActualEnd(taskID: timedToday.id, actualEnd: now, fromActiveTimer: false)
            }
        }
        if done, kind == .video, state.settings.unsuspendOnWatched,
           let query = state.syllabus.location(of: chapterID)?.chapter.cardQuery {
            await unsuspendCards(query: query)
        }
        if done, !wasComplete, state.progress[chapterID].isComplete, state.settings.celebrations {
            celebrate(chapterID)
        }
    }

    private func unsuspendCards(query: String) async {
        @Dependency(\.planDataClient) var client
        do {
            let count = try await client.unsuspend(query)
            if count > 0 {
                toast = "Unsuspended \(count) card\(count == 1 ? "" : "s") for this chapter"
                store.invalidateAll()
            }
        } catch {
            Log.plan.error("Unsuspend failed: \(error)")
        }
    }

    private func celebrate(_ chapterID: String) {
        guard let location = state.syllabus.location(of: chapterID) else { return }
        let progress = state.progress
        if location.subject.chapters.allSatisfy({ progress[$0.id].isComplete }) {
            celebration = PlanCelebration(level: .subject, title: location.subject.name)
        } else if location.system.chapters.allSatisfy({ progress[$0.id].isComplete }) {
            celebration = PlanCelebration(level: .system, title: location.system.name)
        } else {
            celebration = PlanCelebration(level: .chapter, title: location.chapter.name)
        }
    }

    // MARK: Rounds

    /// Starts the next revision round: ticks reset, earlier rounds are kept.
    /// Syllabus tasks already done keep their done state as plain tasks.
    func startNextRound() async {
        mutationGeneration += 1
        let old = state.progress
        do {
            tasks = try await PlanTaskRepository.update { list in
                for i in list.tasks.indices {
                    guard let chapterID = list.tasks[i].chapterID, let kind = list.tasks[i].kind,
                          let done = old[chapterID].date(for: kind) else { continue }
                    list.tasks[i].completedAt = done
                    list.tasks[i].chapterID = nil
                    list.tasks[i].kind = nil
                    list.tasks[i].updatedAt = Date()
                }
            }
        } catch {
            Log.plan.error("Round tasks failed: \(error)")
        }
        var settings = state.settings
        settings.currentRound += 1
        await saveSettings(settings)
        state.progress = PlanProgress()
        afterChange()
    }

    func saveSettings(_ settings: PlanSettings) async {
        mutationGeneration += 1
        state.settings = settings
        if self !== PlanModel.shared {
            PlanModel.shared.state.settings = settings
        }
        do {
            try await PlanRepository.saveSettings(settings)
        } catch {
            errorMessage = "Couldn't save settings."
        }
        afterChange()
    }

    func addSubject(_ subject: PlanSubject) async {
        mutationGeneration += 1
        state.syllabus.subjects.append(subject)
        await saveSyllabus()
    }

    func removeSubject(id: String) async {
        mutationGeneration += 1
        state.syllabus.subjects.removeAll { $0.id == id }
        await saveSyllabus()
    }

    func moveSubjects(from source: IndexSet, to destination: Int) async {
        mutationGeneration += 1
        state.syllabus.subjects.move(fromOffsets: source, toOffset: destination)
        await saveSyllabus()
    }

    private func saveSyllabus() async {
        do {
            try await PlanRepository.saveSyllabus(state.syllabus)
        } catch {
            errorMessage = "Couldn't save the syllabus."
        }
        scheduleWidgetSnapshotWrite()
    }

    // MARK: Planner

    func tasks(on day: Date) -> [PlanTask] {
        PlanSchedule.tasks(on: day, in: tasks, progress: state.progress)
    }

    /// Tasks for the current study day. Between midnight and the study start that is still yesterday,
    /// plus the early-morning tasks the day's schedule spilled onto the next calendar day.
    var todayTasks: [PlanTask] {
        let cal = Calendar.current
        let day = wrapUpDay
        var list = PlanSchedule.tasks(on: day, in: tasks, progress: state.progress, now: day, calendar: cal)
        if isWrapUpOfYesterday {
            let seen = Set(list.map(\.id))
            list.append(contentsOf: earlyMorningSpill(of: day).filter { !seen.contains($0.id) })
        }
        return list
    }

    /// Tasks on the calendar day after `day` that start before the study start. Those hours
    /// still belong to `day`'s study day.
    private func earlyMorningSpill(of day: Date) -> [PlanTask] {
        let cal = Calendar.current
        guard let nextDay = cal.date(byAdding: .day, value: 1, to: day) else { return [] }
        let cut = state.settings.studyStartMinutes
        return tasks.tasks
            .filter { task in
                guard let d = task.day, cal.isDate(d, inSameDayAs: nextDay),
                      let start = task.startMinutes, start < cut else { return false }
                return true
            }
            .sorted { ($0.startMinutes ?? 0) < ($1.startMinutes ?? 0) }
    }

    /// Undone study tasks of the recapped study day, including the ones planned after midnight
    /// but before the study start. The wrap-up's "Clear the slate" moves these.
    var wrapUpUnfinishedTasks: [PlanTask] {
        todayTasks.filter { !$0.isBreak && !$0.isDone(in: state.progress) }
    }

    /// Breaks planned for the recapped study day that were never started. They go when their
    /// neighbours move, and the 90-minute rule adds fresh ones.
    var wrapUpPlaceholderBreaks: [PlanTask] {
        todayTasks.filter { $0.isBreak && !$0.isBreakStarted && !$0.isDone(in: state.progress) }
    }

    func isDone(_ task: PlanTask) -> Bool { task.isDone(in: state.progress) }

    func isOverdue(_ task: PlanTask) -> Bool { PlanSchedule.isOverdue(task, progress: state.progress) }

    /// Future tasks after this week, grouped by day.
    var upcoming: [PlanDayGroup] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let groups = Dictionary(grouping: tasks.tasks.filter { ($0.day ?? .distantPast) > today && !isDone($0) }) {
            cal.startOfDay(for: $0.day ?? today)
        }
        return groups.keys.sorted().map { PlanDayGroup(day: $0, tasks: groups[$0] ?? []) }
    }

    package func toggleTask(_ task: PlanTask, adjustSchedule: Bool = true) async {
        if let qbankModuleID = task.qbankModuleID,
           let loc = state.syllabus.qbankLocation(of: qbankModuleID) {
            await setQBankModule(loc.module, done: !isDone(task), result: nil, adjustSchedule: adjustSchedule)
            return
        }
        if let chapterID = task.chapterID, let kind = task.kind {
            await set(kind, chapterID: chapterID, done: !isDone(task), result: nil, adjustSchedule: adjustSchedule)
            return
        }
        mutationGeneration += 1
        let now = Date()
        let done = !isDone(task)
        if let i = tasks.tasks.firstIndex(where: { $0.id == task.id }) {
            tasks.tasks[i].completedAt = done ? now : nil
        }
        await saveTasks { try await PlanTaskRepository.setCustomDone(id: task.id, done: done) }
        if done, adjustSchedule, task.startMinutes != nil {
            await adjustScheduleForActualEnd(taskID: task.id, actualEnd: now, fromActiveTimer: false)
        }
    }

    package func addTasks(_ new: [PlanTask]) async {
        mutationGeneration += 1
        tasks.tasks.append(contentsOf: new)
        await saveTasks { try await PlanTaskRepository.add(new) }
    }

    package func addTaskWithReflow(
        _ task: PlanTask,
        reflowOthers: Bool? = nil
    ) async {
        let cal = Calendar.current
        let shouldReflow = reflowOthers ?? Self.isDynamicFlowEnabled
        if shouldReflow,
           !task.isDone(in: state.progress),
           let day = task.day,
           let start = task.startMinutes {
            let dur = max(5, task.durationMinutes ?? PlanTask.defaultDuration)
            let existingWithoutNew = tasks.tasks.filter { $0.id != task.id }
            let changes = PlanSchedule.reflowAfterInsert(
                insertedTaskID: task.id,
                startMinutes: start,
                durationMinutes: dur,
                day: day,
                allTasks: existingWithoutNew,
                progress: state.progress,
                calendar: cal
            )
            let now = Date()
            var finalTask = task
            if let selfChange = changes[task.id] {
                if let newDay = selfChange.day { finalTask.day = newDay }
                finalTask.reminderMinutes = selfChange.startMinutes
                finalTask.durationMinutes = selfChange.durationMinutes
            }
            finalTask.updatedAt = now
            let frozenTask = finalTask
            let frozenChanges = changes

            mutationGeneration += 1
            for i in tasks.tasks.indices {
                guard let change = frozenChanges[tasks.tasks[i].id] else { continue }
                if let newDay = change.day { tasks.tasks[i].day = newDay }
                tasks.tasks[i].reminderMinutes = change.startMinutes
                tasks.tasks[i].durationMinutes = change.durationMinutes
                tasks.tasks[i].updatedAt = now
            }
            if let existingIdx = tasks.tasks.firstIndex(where: { $0.id == frozenTask.id }) {
                tasks.tasks[existingIdx] = frozenTask
            } else {
                tasks.tasks.append(frozenTask)
            }
            await saveTasksChange {
                try await PlanTaskRepository.update { list in
                    for i in list.tasks.indices {
                        guard let change = frozenChanges[list.tasks[i].id] else { continue }
                        if let newDay = change.day { list.tasks[i].day = newDay }
                        list.tasks[i].reminderMinutes = change.startMinutes
                        list.tasks[i].durationMinutes = change.durationMinutes
                        list.tasks[i].updatedAt = now
                    }
                    if let existingIdx = list.tasks.firstIndex(where: { $0.id == frozenTask.id }) {
                        list.tasks[existingIdx] = frozenTask
                    } else {
                        list.tasks.append(frozenTask)
                    }
                }
            }
            let otherCount = frozenChanges.keys.filter { $0 != frozenTask.id }.count
            if otherCount > 0 {
                toast = "Added · adjusted \(otherCount) other\(otherCount == 1 ? "" : "s")"
            }
            return
        }
        await addTasks([task])
    }

    package func editTask(_ task: PlanTask) async {
        mutationGeneration += 1
        if let i = tasks.tasks.firstIndex(where: { $0.id == task.id }) { tasks.tasks[i] = task }
        await saveTasks { try await PlanTaskRepository.edit(task) }
    }

    func applyCalendarTimeChanges(
        _ changes: [String: PlanSchedule.CalendarTimeChange],
        toastMessage: String? = nil
    ) async {
        guard !changes.isEmpty else { return }
        let frozenChanges = changes
        let now = Date()
        mutationGeneration += 1
        for i in tasks.tasks.indices {
            guard let change = frozenChanges[tasks.tasks[i].id] else { continue }
            if let newDay = change.day { tasks.tasks[i].day = newDay }
            tasks.tasks[i].reminderMinutes = change.startMinutes
            tasks.tasks[i].durationMinutes = change.durationMinutes
            tasks.tasks[i].updatedAt = now
        }
        await saveTasksChange {
            try await PlanTaskRepository.update { list in
                for i in list.tasks.indices {
                    guard let change = frozenChanges[list.tasks[i].id] else { continue }
                    if let newDay = change.day { list.tasks[i].day = newDay }
                    list.tasks[i].reminderMinutes = change.startMinutes
                    list.tasks[i].durationMinutes = change.durationMinutes
                    list.tasks[i].updatedAt = now
                }
            }
        }
        if let toastMessage {
            toast = toastMessage
        }
    }

    func editTaskWithReflow(
        _ edited: PlanTask,
        previous: PlanTask,
        reflowOthers: Bool
    ) async {
        let cal = Calendar.current
        if reflowOthers,
           !previous.isDone(in: state.progress),
           let newDay = edited.day,
           let newStart = edited.startMinutes {
            let newDur = max(5, edited.durationMinutes ?? PlanTask.defaultDuration)
            let sameDayTimedEdit: Bool = if let prevDay = previous.day,
                                             cal.isDate(prevDay, inSameDayAs: newDay),
                                             let oldStart = previous.startMinutes {
                oldStart != newStart || max(5, previous.durationMinutes ?? PlanTask.defaultDuration) != newDur
            } else {
                false
            }
            let newlyTimedOrMovedDay: Bool = {
                guard let prevDay = previous.day else { return true }
                return !cal.isDate(prevDay, inSameDayAs: newDay) || previous.startMinutes == nil
            }()

            let changes: [String: PlanSchedule.CalendarTimeChange]?
            if sameDayTimedEdit, let oldStart = previous.startMinutes {
                let oldDur = max(5, previous.durationMinutes ?? PlanTask.defaultDuration)
                changes = PlanSchedule.reflowAfterEdit(
                    editedTaskID: edited.id,
                    oldStartMinutes: oldStart,
                    oldDurationMinutes: oldDur,
                    newStartMinutes: newStart,
                    newDurationMinutes: newDur,
                    day: newDay,
                    allTasks: tasks.tasks,
                    progress: state.progress,
                    allowReorder: false,
                    calendar: cal
                )
            } else if newlyTimedOrMovedDay {
                changes = PlanSchedule.reflowAfterInsert(
                    insertedTaskID: edited.id,
                    startMinutes: newStart,
                    durationMinutes: newDur,
                    day: newDay,
                    allTasks: tasks.tasks.filter { $0.id != edited.id },
                    progress: state.progress,
                    calendar: cal
                )
            } else {
                changes = nil
            }

            if let changes {
                let now = Date()
                var finalEdited = edited
                if let selfChange = changes[edited.id] {
                    if let movedDay = selfChange.day { finalEdited.day = movedDay }
                    finalEdited.reminderMinutes = selfChange.startMinutes
                    finalEdited.durationMinutes = selfChange.durationMinutes
                }
                finalEdited.updatedAt = now
                let frozenEdited = finalEdited
                let frozenChanges = changes

                mutationGeneration += 1
                for i in tasks.tasks.indices {
                    let id = tasks.tasks[i].id
                    if id == frozenEdited.id {
                        tasks.tasks[i] = frozenEdited
                    } else if let change = frozenChanges[id] {
                        if let movedDay = change.day { tasks.tasks[i].day = movedDay }
                        tasks.tasks[i].reminderMinutes = change.startMinutes
                        tasks.tasks[i].durationMinutes = change.durationMinutes
                        tasks.tasks[i].updatedAt = now
                    }
                }
                await saveTasksChange {
                    try await PlanTaskRepository.update { list in
                        for i in list.tasks.indices {
                            let id = list.tasks[i].id
                            if id == frozenEdited.id {
                                list.tasks[i] = frozenEdited
                            } else if let change = frozenChanges[id] {
                                if let movedDay = change.day { list.tasks[i].day = movedDay }
                                list.tasks[i].reminderMinutes = change.startMinutes
                                list.tasks[i].durationMinutes = change.durationMinutes
                                list.tasks[i].updatedAt = now
                            }
                        }
                    }
                }
                let otherCount = frozenChanges.keys.filter { $0 != frozenEdited.id }.count
                if otherCount > 0 {
                    toast = "Adjusted \(otherCount) other\(otherCount == 1 ? "" : "s")"
                }
                return
            }
        }
        await editTask(edited)
    }

    /// A task has just been finished (`actualEnd`). Early or late, the rest of the plan follows it:
    /// finished before its slot, its block moves to when it really happened and everything after
    /// moves up; finished late, everything after moves down. See `PlanSchedule.reflowAfterCompletion`.
    package func adjustScheduleForActualEnd(
        taskID: String,
        actualEnd: Date = Date(),
        actualStart: Date? = nil,
        fromActiveTimer: Bool = false
    ) async {
        guard Self.isDynamicFlowEnabled else { return }
        guard let target = tasks.tasks.first(where: { $0.id == taskID }),
              let taskDay = target.day,
              let oldStartMinutes = target.startMinutes else {
            return
        }
        let cal = Calendar.current
        let base = cal.startOfDay(for: actualEnd)
        let dayOffset = cal.dateComponents([.day], from: base, to: cal.startOfDay(for: taskDay)).day ?? 0
        let oldStart = dayOffset * 24 * 60 + oldStartMinutes
        let oldDur = max(5, target.durationMinutes ?? PlanTask.defaultDuration)
        let oldEnd = oldStart + oldDur
        let endMinutes = Int(actualEnd.timeIntervalSince(base) / 60)

        let startDate: Date
        if endMinutes < oldStart {
            // Done before its slot. A timer says when it began; otherwise assume the
            // planned length ended now.
            if fromActiveTimer, let actualStart, actualStart < actualEnd {
                startDate = actualStart
            } else {
                startDate = actualEnd.addingTimeInterval(-TimeInterval(oldDur * 60))
            }
        } else {
            // Within or after its slot. Long after means it was ticked off later, not run late.
            guard endMinutes <= oldEnd + 180 else { return }
            startDate = actualEnd
        }

        let changes = PlanSchedule.reflowAfterCompletion(
            taskID: taskID,
            actualStart: startDate,
            actualEnd: actualEnd,
            allTasks: tasks.tasks,
            progress: state.progress,
            now: actualEnd,
            keepDuration: !fromActiveTimer,
            calendar: cal
        )
        guard !changes.isEmpty else { return }
        let otherCount = changes.keys.filter { $0 != taskID }.count
        await applyCalendarTimeChanges(
            changes,
            toastMessage: otherCount > 0
                ? "Adjusted \(otherCount) following item\(otherCount == 1 ? "" : "s")"
                : nil
        )
    }

    /// The timed task nearest to `now` that `match` accepts, within a day behind and two weeks ahead.
    /// A task done early can be planned for later today or a later day.
    private func scheduledTask(near now: Date, where match: (PlanTask) -> Bool) -> PlanTask? {
        let cal = Calendar.current
        let base = cal.startOfDay(for: now)
        let nowMinutes = Int(now.timeIntervalSince(base) / 60)
        var best: (task: PlanTask, distance: Int)?
        for task in tasks.tasks where match(task) {
            guard let day = task.day, let start = task.startMinutes else { continue }
            let offset = cal.dateComponents([.day], from: base, to: cal.startOfDay(for: day)).day ?? 0
            let absoluteStart = offset * 24 * 60 + start
            guard absoluteStart >= nowMinutes - 28 * 60, absoluteStart <= nowMinutes + 14 * 24 * 60 else { continue }
            let distance = Swift.abs(absoluteStart - nowMinutes)
            if best == nil || distance < best!.distance { best = (task, distance) }
        }
        return best?.task
    }

    /// Moves tasks that were finished well before their planned slot (in the last three days) to
    /// the time they were really done, without touching anything else.
    package func repairEarlyCompletedTasks() async {
        let cal = Calendar.current
        let now = Date()
        let base = cal.startOfDay(for: now)
        var changes: [String: PlanSchedule.CalendarTimeChange] = [:]
        for task in tasks.tasks where !task.isBreak {
            guard let done = task.doneDate(in: state.progress),
                  now.timeIntervalSince(done) < 3 * 24 * 3600,
                  let day = task.day,
                  let start = task.startMinutes
            else { continue }
            let offset = cal.dateComponents([.day], from: base, to: cal.startOfDay(for: day)).day ?? 0
            let plannedStart = offset * 24 * 60 + start
            let doneBase = cal.startOfDay(for: done)
            let doneBaseOffset = cal.dateComponents([.day], from: base, to: doneBase).day ?? 0
            let doneMinutes = doneBaseOffset * 24 * 60 + Int(done.timeIntervalSince(doneBase) / 60)
            guard plannedStart > doneMinutes + 10 else { continue }
            let duration = max(5, task.durationMinutes ?? PlanTask.defaultDuration)
            let newStart = max(0, PlanSchedule.snapToGrid(doneMinutes - duration))
            changes[task.id] = PlanSchedule.CalendarTimeChange(
                taskID: task.id,
                day: doneBase,
                startMinutes: newStart,
                durationMinutes: duration
            )
        }
        guard !changes.isEmpty else { return }
        await applyCalendarTimeChanges(changes)
    }

    package func adjustScheduleForOvertime(taskID: String, newDurationMinutes: Int) async {
        guard Self.isDynamicFlowEnabled else { return }
        guard let target = tasks.tasks.first(where: { $0.id == taskID }),
              let taskDay = target.day,
              target.startMinutes != nil else {
            return
        }
        let changes = PlanSchedule.reflowForOvertime(
            taskID: taskID,
            newDurationMinutes: newDurationMinutes,
            day: taskDay,
            allTasks: tasks.tasks,
            progress: state.progress,
            calendar: Calendar.current
        )
        guard !changes.isEmpty else { return }
        let otherCount = changes.keys.filter { $0 != taskID }.count
        await applyCalendarTimeChanges(
            changes,
            toastMessage: otherCount > 0 ? "Extended · shifted \(otherCount) following item\(otherCount == 1 ? "" : "s")" : nil
        )
    }

    func deleteTask(_ task: PlanTask) async {
        mutationGeneration += 1
        tasks.tasks.removeAll { $0.id == task.id }
        await saveTasks { try await PlanTaskRepository.delete(id: task.id) }
    }

    func moveTask(_ task: PlanTask, to day: Date?) async {
        mutationGeneration += 1
        if let i = tasks.tasks.firstIndex(where: { $0.id == task.id }) {
            tasks.tasks[i].day = day.map { Calendar.current.startOfDay(for: $0) }
        }
        await saveTasks { try await PlanTaskRepository.move(id: task.id, to: day) }
    }

    /// Plans the next `count` chapters over the remaining days of this week
    /// (or next week when it's Sunday). Returns how many tasks were added.
    @discardableResult
    func autoPlan(count: Int, nextWeek: Bool = false) async -> Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var days = PlanSchedule.week(containing: nextWeek ? cal.date(byAdding: .day, value: 7, to: today) ?? today : today)
        days = days.filter { $0 >= today }
        if days.isEmpty || (!nextWeek && days.count == 1 && cal.component(.weekday, from: today) == 1) {
            days = PlanSchedule.week(containing: cal.date(byAdding: .day, value: 1, to: today) ?? today)
        }
        let new = PlanSchedule.autoPlan(state, list: tasks, days: days, count: count, tags: subjectTags)
        guard !new.isEmpty else { return 0 }
        await addTasks(new)
        return new.count
    }

    private func saveTasks(_ work: () async throws -> PlanTaskList) async {
        do {
            tasks = try await work()
        } catch {
            Log.plan.error("Saving tasks failed: \(error)")
            errorMessage = "Couldn't save that change."
        }
        afterChange()
    }
}

// MARK: - Calendar and tags

extension PlanModel {
    /// The task's subject tag: the one it was filed under, else the tag of
    /// its chapter's or QBank module's subject.
    func tag(for task: PlanTask) -> SubjectTag? {
        if let tag = subjectTags[task.subjectTagID] { return tag }
        if let qid = task.qbankModuleID, let subject = cachedQBankLocation(of: qid)?.subject {
            return subjectTags.tag(forSubjectName: subject.name)
        }
        if let chapterID = task.chapterID, let subject = cachedLocation(of: chapterID)?.subject {
            return subjectTags.tag(forSubjectName: subject.name)
        }
        return nil
    }

    func color(hex: String?) -> Color? {
        guard let hex, let ui = UIColor(amgiHex: hex) else { return nil }
        return Color(uiColor: ui)
    }

    func color(for tag: SubjectTag?) -> Color? {
        color(hex: tag?.colorHex)
    }

    func color(for task: PlanTask) -> Color? { color(for: tag(for: task)) }

    func plannedTasks(on day: Date) -> [PlanTask] {
        PlanSchedule.planned(on: day, in: tasks)
    }

    func plannedTasksByDay(for days: [Date], calendar: Calendar = .current) -> [Date: [PlanTask]] {
        let wanted = Set(days.map { calendar.startOfDay(for: $0) })
        guard !wanted.isEmpty else { return [:] }
        var grouped: [Date: [PlanTask]] = [:]
        for task in tasks.tasks {
            guard let rawDay = task.day else { continue }
            let day = calendar.startOfDay(for: rawDay)
            if wanted.contains(day) {
                grouped[day, default: []].append(task)
            }
        }
        for day in grouped.keys {
            grouped[day]?.sort {
                ($0.startMinutes ?? Int.max, $0.priority, $0.createdAt)
                    < ($1.startMinutes ?? Int.max, $1.priority, $1.createdAt)
            }
        }
        return grouped
    }

    var overdueTasks: [PlanTask] {
        PlanSchedule.overdue(in: tasks, progress: state.progress)
    }

    /// Moves every overdue task to `day`, keeping their times.
    func rescheduleOverdue(to day: Date) async {
        let ids = Set(overdueTasks.map(\.id))
        guard !ids.isEmpty else { return }
        let target = Calendar.current.startOfDay(for: day)
        for i in tasks.tasks.indices where ids.contains(tasks.tasks[i].id) {
            tasks.tasks[i].day = target
        }
        await saveTasksChange {
            try await PlanTaskRepository.update { list in
                for i in list.tasks.indices where ids.contains(list.tasks[i].id) {
                    list.tasks[i].day = target
                    list.tasks[i].updatedAt = Date()
                }
            }
        }
    }

    func isSubjectTrackedInUpNext(_ subjectID: String) -> Bool {
        state.settings.trackedSubjectIDs.contains(subjectID)
    }

    func setSubjectTracking(subjectID: String, tracked: Bool) async {
        var settings = state.settings
        if tracked {
            if !settings.trackedSubjectIDs.contains(subjectID) {
                settings.trackedSubjectIDs.append(subjectID)
            }
        } else {
            settings.trackedSubjectIDs.removeAll { $0 == subjectID }
        }
        await saveSettings(settings)
    }

    func isSystemShownInUpNext(_ systemID: String) -> Bool {
        !state.settings.hiddenSystemIDs.contains(systemID)
            && (state.settings.trackedSystemIDs.contains(systemID)
                || nextPerSystem.contains { !$0.isSubjectLevel && $0.systemID == systemID })
    }

    func setSystemVisibility(systemID: String, shown: Bool) async {
        var settings = state.settings
        if shown {
            settings.hiddenSystemIDs.removeAll { $0 == systemID }
            if !settings.trackedSystemIDs.contains(systemID) {
                settings.trackedSystemIDs.append(systemID)
            }
        } else {
            settings.trackedSystemIDs.removeAll { $0 == systemID }
            if !settings.hiddenSystemIDs.contains(systemID) {
                settings.hiddenSystemIDs.append(systemID)
            }
        }
        await saveSettings(settings)
    }

    func rawVideoMinutes(for chapterID: String?) -> Int? {
        guard let chapterID else { return nil }
        return state.videoDurations[chapterID]
    }

    func suggestedVideoMinutes(for chapterID: String?) -> Int? {
        guard let raw = rawVideoMinutes(for: chapterID) else { return nil }
        return state.settings.suggestedVideoMinutes(forRawMinutes: raw)
    }

    func defaultDurationMinutes(for chapterID: String, kind: PlanItemKind) -> Int {
        if kind == .video, let suggested = suggestedVideoMinutes(for: chapterID) {
            return suggested
        }
        return PlanTask.defaultDuration
    }

    func saveVideoDurations(_ updates: [String: Int]) async {
        guard !updates.isEmpty else { return }
        mutationGeneration += 1
        var merged = state.videoDurations
        for (chapterID, minutes) in updates where (1...600).contains(minutes) {
            merged[chapterID] = minutes
        }
        state.videoDurations = merged
        if self !== PlanModel.shared {
            PlanModel.shared.state.videoDurations = merged
        }
        do {
            try await PlanRepository.saveVideoDurations(merged)
            toast = "Saved \(updates.count) video length\(updates.count == 1 ? "" : "s")"
        } catch {
            Log.plan.error("Saving video durations failed: \(error)")
            errorMessage = "Couldn't save the video lengths."
        }
        afterChange()
    }

    func loadCardCountsForUpNext() async {
        let missing = nextPerSystem.compactMap { item -> PlanChapter? in
            guard let ch = state.syllabus.location(of: item.chapterID)?.chapter else { return nil }
            guard ch.tag != nil, chapterCards[ch.id] == nil else { return nil }
            return ch
        }
        guard !missing.isEmpty else { return }
        await loadCardCounts(chapters: missing)
    }

    func scheduleInNextFreeSlot(chapterID: String, kind: PlanItemKind, durationMinutes: Int? = nil) async {
        guard let loc = state.syllabus.location(of: chapterID) else { return }
        let resolvedDuration = durationMinutes ?? defaultDurationMinutes(for: chapterID, kind: kind)
        let slot = PlanSchedule.nextFreeSlot(
            durationMinutes: resolvedDuration,
            existing: tasks.tasks,
            studyStartMinutes: state.settings.studyStartMinutes,
            studyEndMinutes: state.settings.studyEndMinutes
        )
        let task = PlanTask(
            title: "\(loc.chapter.name) — \(kind.title)",
            day: slot.day,
            reminderMinutes: slot.startMinutes,
            durationMinutes: slot.durationMinutes,
            subjectTagID: subjectTags.tag(forSubjectName: loc.subject.name)?.id,
            chapterID: chapterID,
            kind: kind
        )
        await addTasks([task])
        let timeText = PlanSettings.formatStudyMinute(slot.startMinutes)
        toast = Calendar.current.isDateInToday(slot.day)
            ? "Scheduled at \(timeText)"
            : "Scheduled tomorrow at \(timeText)"
    }

    func rescheduleToFreeTime(_ targetTasks: [PlanTask]) async {
        let slots = PlanSchedule.rescheduleToFreeTime(
            targetTasks,
            allTasks: tasks.tasks,
            studyStartMinutes: state.settings.studyStartMinutes,
            studyEndMinutes: state.settings.studyEndMinutes
        )
        guard !slots.isEmpty else { return }
        mutationGeneration += 1
        for i in tasks.tasks.indices {
            guard let slot = slots[tasks.tasks[i].id] else { continue }
            tasks.tasks[i].day = slot.day
            tasks.tasks[i].reminderMinutes = slot.startMinutes
            if tasks.tasks[i].durationMinutes == nil {
                tasks.tasks[i].durationMinutes = slot.durationMinutes
            }
            tasks.tasks[i].updatedAt = Date()
        }
        await saveTasksChange {
            try await PlanTaskRepository.update { list in
                for i in list.tasks.indices {
                    guard let slot = slots[list.tasks[i].id] else { continue }
                    list.tasks[i].day = slot.day
                    list.tasks[i].reminderMinutes = slot.startMinutes
                    if list.tasks[i].durationMinutes == nil {
                        list.tasks[i].durationMinutes = slot.durationMinutes
                    }
                    list.tasks[i].updatedAt = Date()
                }
            }
        }
        if slots.count == 1, let only = slots.values.first {
            let timeText = PlanSettings.formatStudyMinute(only.startMinutes)
            toast = Calendar.current.isDateInToday(only.day)
                ? "Moved to \(timeText)"
                : "Moved to tomorrow \(timeText)"
        } else {
            toast = "Moved \(slots.count) tasks to free time"
        }
    }

    func saveSubjectTags(_ tags: SubjectTagList) async {
        subjectTags = tags
        do {
            try await PlanRepository.saveSubjectTags(tags)
        } catch {
            Log.plan.error("Saving subject tags failed: \(error)")
            errorMessage = "Couldn't save the tag colours."
        }
        afterChange()
    }

    /// Whether a chapter has flashcards: nil until its counts are loaded.
    func hasCards(_ chapter: PlanChapter) -> Bool? {
        guard !chapter.allTags.isEmpty else { return false }
        return chapterCards[chapter.id].map { $0.total > 0 }
    }

    /// Builds a filtered deck of all of a chapter's linked cards to revise it.
    func chapterDeck(chapterID: String) async -> DeckID? {
        @Dependency(\.planDataClient) var client
        guard let location = state.syllabus.location(of: chapterID), let query = location.chapter.cardQuery else { return nil }
        let title = "\(location.subject.name) – \(location.chapter.name)".replacingOccurrences(of: "::", with: " ")
        do {
            let id = try await client.buildFilteredDeck("Chapter revision::\(title)", "\(query) -is:suspended", 9999)
            openedChapterByDeckID[id] = chapterID
            store.invalidateAll()
            return id
        } catch {
            Log.plan.error("Chapter deck failed: \(error)")
            errorMessage = "No cards to revise in that chapter yet."
            return nil
        }
    }

    /// Finds the syllabus chapter corresponding to a studied deck, either from
    /// a filtered chapter deck opened from Plan/Calendar or by matching a
    /// deck name opened directly from the Library.
    func matchingChapter(deckID: DeckID, deckName: String) -> (chapterID: String, title: String)? {
        if let id = openedChapterByDeckID[deckID], let loc = state.syllabus.location(of: id) {
            return (id, loc.chapter.name)
        }
        func norm(_ s: String) -> String { SubjectTagList.normalise(s) }
        let trimmed = deckName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Filtered deck built by `chapterDeck`: "Chapter revision::<Subject> – <Chapter>".
        let prefix = "Chapter revision::"
        if trimmed.hasPrefix(prefix) {
            let rest = String(trimmed.dropFirst(prefix.count))
            let parts = rest.components(separatedBy: " – ")
            if parts.count == 2 {
                let subjKey = norm(parts[0]), chapKey = norm(parts[1])
                for subject in state.syllabus.subjects where norm(subject.name) == subjKey {
                    for chapter in subject.chapters where norm(chapter.name) == chapKey {
                        return (chapter.id, chapter.name)
                    }
                }
            }
        }

        // Direct deck from Library: match leaf name (and subject prefix when present).
        let components = trimmed.components(separatedBy: "::")
        let leafKey = norm(components.last ?? trimmed)
        guard leafKey.count >= 3 else { return nil }
        let fullNorm = norm(trimmed)

        var exact: [(chapterID: String, title: String, subjectMatch: Bool)] = []
        for subject in state.syllabus.subjects {
            let subjectKey = norm(subject.name)
            let subjectMatch = !subjectKey.isEmpty && fullNorm.contains(subjectKey)
            for chapter in subject.chapters {
                let nameKey = norm(chapter.name)
                let anyTagMatch = chapter.allTags.contains { tag in
                    guard let leaf = tag.components(separatedBy: "::").last else { return false }
                    return norm(leaf) == leafKey
                }
                if nameKey == leafKey || anyTagMatch {
                    exact.append((chapter.id, chapter.name, subjectMatch))
                }
            }
        }
        if exact.count == 1 { return (exact[0].chapterID, exact[0].title) }
        let subjectFiltered = exact.filter(\.subjectMatch)
        if subjectFiltered.count == 1 { return (subjectFiltered[0].chapterID, subjectFiltered[0].title) }
        return nil
    }

    fileprivate func saveTasksChange(_ work: () async throws -> PlanTaskList) async {
        do {
            tasks = try await work()
        } catch {
            Log.plan.error("Saving tasks failed: \(error)")
            errorMessage = "Couldn't save that change."
        }
        afterChange()
    }

    // MARK: - Spaced revisions, Rebalance, Plan Day & Evening Wrap-Up

    func markRevised(chapterID: String) async {
        mutationGeneration += 1
        let now = Date()
        var p = state.progress[chapterID]
        p.markRevised(at: now)
        state.progress[chapterID] = p
        do {
            state.progress = try await PlanRepository.markRevised(chapterID: chapterID, at: now)
            toast = "Marked revised"
        } catch {
            Log.plan.error("Marking chapter revised failed: \(error)")
            errorMessage = "Couldn't save revision."
        }
        afterChange()
    }

    @discardableResult
    func rebalanceRestOfDay() async -> (movedToday: Int, rolledTomorrow: Int) {
        let cal = Calendar.current
        let now = Date()
        let todayStart = cal.startOfDay(for: now)
        let eligibleList = PlanTaskList(tasks: tasks.tasks.filter { task in
            guard task.isBreak, let day = task.day, let endMin = task.endMinutes else { return true }
            let endDate = cal.date(byAdding: .minute, value: endMin, to: cal.startOfDay(for: day)) ?? now
            return endDate > now
        })
        var slots = PlanSchedule.rebalanceToday(
            in: eligibleList,
            progress: state.progress,
            studyStartMinutes: state.settings.studyStartMinutes,
            studyEndMinutes: state.settings.studyEndMinutes,
            ignoreStudyHours: true,
            now: now,
            calendar: cal
        )
        guard !slots.isEmpty else {
            toast = "Nothing left to rebalance today"
            return (0, 0)
        }

        // The 90-minute rule: a break after every 90+ minutes of study in a row.
        // They are placeholders (not started), like the ones Plan Day adds.
        let rebalanced = eligibleList.tasks.filter { slots[$0.id] != nil }
        let restBreaks = PlanSchedule.restBreaks(
            for: rebalanced,
            slots: slots,
            allTasks: eligibleList.tasks,
            progress: state.progress,
            breakMinutes: state.settings.defaultBreakMinutes,
            calendar: cal
        )
        if !restBreaks.isEmpty {
            slots = PlanSchedule.rescheduleToFreeTime(
                rebalanced + restBreaks,
                allTasks: eligibleList.tasks,
                studyStartMinutes: 0,
                studyEndMinutes: 24 * 60,
                now: now,
                calendar: cal
            )
        }
        let frozenSlots = slots
        let breakIDs = Set(restBreaks.map(\.id))
        let addedBreaks: [PlanTask] = restBreaks.compactMap { rest in
            guard let slot = frozenSlots[rest.id] else { return nil }
            var placed = rest
            placed.day = slot.day
            placed.reminderMinutes = slot.startMinutes
            placed.durationMinutes = slot.durationMinutes
            placed.updatedAt = now
            return placed
        }

        mutationGeneration += 1
        for i in tasks.tasks.indices {
            guard let slot = frozenSlots[tasks.tasks[i].id] else { continue }
            tasks.tasks[i].day = slot.day
            tasks.tasks[i].reminderMinutes = slot.startMinutes
            if tasks.tasks[i].durationMinutes == nil {
                tasks.tasks[i].durationMinutes = slot.durationMinutes
            }
            tasks.tasks[i].updatedAt = now
        }
        tasks.tasks.append(contentsOf: addedBreaks)
        await saveTasksChange {
            try await PlanTaskRepository.update { list in
                for i in list.tasks.indices {
                    guard let slot = frozenSlots[list.tasks[i].id] else { continue }
                    list.tasks[i].day = slot.day
                    list.tasks[i].reminderMinutes = slot.startMinutes
                    if list.tasks[i].durationMinutes == nil {
                        list.tasks[i].durationMinutes = slot.durationMinutes
                    }
                    list.tasks[i].updatedAt = now
                }
                list.tasks.append(contentsOf: addedBreaks)
            }
        }
        let movedToday = frozenSlots
            .filter { !breakIDs.contains($0.key) && cal.isDate($0.value.day, inSameDayAs: todayStart) }
            .count
        let rolledTomorrow = frozenSlots.count - breakIDs.count - movedToday
        let breakNote = addedBreaks.isEmpty ? "" : " · added \(addedBreaks.count) break\(addedBreaks.count == 1 ? "" : "s")"
        if rolledTomorrow > 0 {
            toast = "Rebalanced \(movedToday) today · \(rolledTomorrow) rolled to tomorrow" + breakNote
        } else {
            toast = "Rebalanced \(movedToday) item\(movedToday == 1 ? "" : "s") from now" + breakNote
        }
        return (movedToday, rolledTomorrow)
    }

    func moveTasksToTomorrowFreeTime(_ targets: [PlanTask]) async {
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) ?? Date()
        await moveTasksToFreeTime(targets, on: tomorrow, label: "tomorrow's")
    }

    /// Slots `targets` into `target` day's free time (none before that day's study start, none in the
    /// past), adds a rest break after every 90+ minutes of study in a row, and drops any
    /// `removedIDs` (placeholder breaks left behind where the targets used to be).
    private func moveTasksToFreeTime(
        _ targets: [PlanTask],
        on target: Date,
        label: String,
        removing removedIDs: Set<String> = []
    ) async {
        guard !targets.isEmpty else { return }
        let cal = Calendar.current
        let now = Date()
        let remaining = tasks.tasks.filter { !removedIDs.contains($0.id) }
        var slots = PlanSchedule.rescheduleToDay(
            targets,
            day: target,
            allTasks: remaining,
            studyStartMinutes: state.settings.studyStartMinutes,
            studyEndMinutes: state.settings.studyEndMinutes,
            now: now,
            calendar: cal
        )
        guard !slots.isEmpty else { return }

        // The 90-minute rule, as in Rebalance and Plan Day: placeholder breaks (not started).
        let rest = PlanSchedule.restBreaks(
            for: targets,
            slots: slots,
            allTasks: remaining,
            progress: state.progress,
            breakMinutes: state.settings.defaultBreakMinutes,
            calendar: cal
        )
        if !rest.isEmpty {
            let startMin = max(0, min(23 * 60 + 55, state.settings.studyStartMinutes))
            let boundary = cal.date(byAdding: .minute, value: startMin, to: cal.startOfDay(for: target)) ?? now
            let from = cal.isDate(target, inSameDayAs: now) ? max(now, boundary) : boundary
            slots = PlanSchedule.rescheduleToFreeTime(
                targets + rest,
                allTasks: remaining,
                studyStartMinutes: 0,
                studyEndMinutes: 24 * 60,
                now: from,
                calendar: cal
            )
        }
        let frozenSlots = slots
        let breakIDs = Set(rest.map(\.id))
        let addedBreaks: [PlanTask] = rest.compactMap { r in
            guard let slot = frozenSlots[r.id] else { return nil }
            var placed = r
            placed.day = slot.day
            placed.reminderMinutes = slot.startMinutes
            placed.durationMinutes = slot.durationMinutes
            placed.updatedAt = now
            return placed
        }

        mutationGeneration += 1
        tasks.tasks.removeAll { removedIDs.contains($0.id) }
        for i in tasks.tasks.indices {
            guard let slot = frozenSlots[tasks.tasks[i].id] else { continue }
            tasks.tasks[i].day = slot.day
            tasks.tasks[i].reminderMinutes = slot.startMinutes
            if tasks.tasks[i].durationMinutes == nil {
                tasks.tasks[i].durationMinutes = slot.durationMinutes
            }
            tasks.tasks[i].updatedAt = now
        }
        tasks.tasks.append(contentsOf: addedBreaks)
        await saveTasksChange {
            try await PlanTaskRepository.update { list in
                list.tasks.removeAll { removedIDs.contains($0.id) }
                for i in list.tasks.indices {
                    guard let slot = frozenSlots[list.tasks[i].id] else { continue }
                    list.tasks[i].day = slot.day
                    list.tasks[i].reminderMinutes = slot.startMinutes
                    if list.tasks[i].durationMinutes == nil {
                        list.tasks[i].durationMinutes = slot.durationMinutes
                    }
                    list.tasks[i].updatedAt = now
                }
                list.tasks.append(contentsOf: addedBreaks)
            }
        }
        let moved = frozenSlots.count - breakIDs.count
        let breakNote = addedBreaks.isEmpty ? "" : " · added \(addedBreaks.count) break\(addedBreaks.count == 1 ? "" : "s")"
        toast = "Moved \(moved) task\(moved == 1 ? "" : "s") to \(label) free time" + breakNote
    }

    /// Moves what's left of the recapped study day into today's free time (see
    /// `wrapUpUnfinishedTasks`), clearing the placeholder breaks that sat between them.
    func moveWrapUpLeftoversToToday() async {
        let targets = wrapUpUnfinishedTasks
        let orphanBreaks = Set(wrapUpPlaceholderBreaks.map(\.id))
        await moveTasksToFreeTime(
            targets,
            on: Calendar.current.startOfDay(for: Date()),
            label: "today's",
            removing: orphanBreaks
        )
    }

    /// Adds a break to the calendar starting right now with its full length, shifting everything
    /// that follows. Returns its id (the break is started, so it runs its full length from now).
    package func startBreakNow(minutes: Int) async -> String? {
        let task = PlanTask(title: "Break", day: nil, durationMinutes: max(5, minutes), isBreak: true)
        mutationGeneration += 1
        tasks.tasks.append(task)
        await saveTasks { try await PlanTaskRepository.add([task]) }
        await startBreak(taskID: task.id)
        return tasks.tasks.contains { $0.id == task.id } ? task.id : nil
    }

    package func snoozeBreak(taskID: String, minutes: Int = 5) async {
        guard let idx = tasks.tasks.firstIndex(where: { $0.id == taskID && $0.isBreak }) else { return }
        let cal = Calendar.current
        let now = Date()
        let dayStart = cal.startOfDay(for: now)
        let existing = tasks.tasks[idx]
        let existingEndDate: Date? = existing.breakEndDate(calendar: cal)
        let baseEnd = max(now, existingEndDate ?? now)
        let newEndDate = baseEnd.addingTimeInterval(TimeInterval(max(1, minutes) * 60))
        let snappedAdd = PlanSchedule.ceilToGrid(max(1, minutes))
        let rawEndMin = Int((newEndDate.timeIntervalSince(dayStart) / 60.0).rounded(.down))
        let candidateEnd = PlanSchedule.ceilToGrid(max(5, rawEndMin))

        let existingStartOnToday: Int? = if let d = existing.day, cal.isDate(d, inSameDayAs: dayStart),
                                            let s = existing.startMinutes, s < candidateEnd, (candidateEnd - s) <= 180 {
            s
        } else {
            nil
        }
        let updatedStart = existingStartOnToday ?? max(0, min(24 * 60 - 5, candidateEnd - snappedAdd))
        let newEndMinute = min(28 * 60 - 5, max(updatedStart + snappedAdd, candidateEnd))
        let updatedDuration = max(5, newEndMinute - updatedStart)

        var reflowChanges: [String: PlanSchedule.CalendarTimeChange] = [:]
        if Self.isDynamicFlowEnabled {
            if let d = existing.day, cal.isDate(d, inSameDayAs: dayStart), let prevStart = existing.startMinutes {
                let prevDur = max(5, existing.durationMinutes ?? PlanTask.defaultDuration)
                reflowChanges = PlanSchedule.reflowAfterEdit(
                    editedTaskID: taskID,
                    oldStartMinutes: prevStart,
                    oldDurationMinutes: prevDur,
                    newStartMinutes: updatedStart,
                    newDurationMinutes: updatedDuration,
                    day: dayStart,
                    allTasks: tasks.tasks,
                    progress: state.progress,
                    allowReorder: false,
                    calendar: cal
                )
            } else {
                reflowChanges = PlanSchedule.reflowAfterInsert(
                    insertedTaskID: taskID,
                    startMinutes: updatedStart,
                    durationMinutes: updatedDuration,
                    day: dayStart,
                    allTasks: tasks.tasks.filter { $0.id != taskID },
                    progress: state.progress,
                    calendar: cal
                )
            }
        }
        let frozenChanges = reflowChanges

        mutationGeneration += 1
        tasks.tasks[idx].day = dayStart
        tasks.tasks[idx].reminderMinutes = updatedStart
        tasks.tasks[idx].durationMinutes = updatedDuration
        tasks.tasks[idx].completedAt = nil
        tasks.tasks[idx].breakStartedAt = existing.breakStartedAt ?? now
        tasks.tasks[idx].updatedAt = now
        for j in tasks.tasks.indices where j != idx {
            guard let change = frozenChanges[tasks.tasks[j].id] else { continue }
            if let movedDay = change.day { tasks.tasks[j].day = movedDay }
            tasks.tasks[j].reminderMinutes = change.startMinutes
            tasks.tasks[j].durationMinutes = change.durationMinutes
            tasks.tasks[j].updatedAt = now
        }

        _ = await PlanNotifications.requestAuthorization()
        await saveTasksChange {
            try await PlanTaskRepository.update { list in
                for j in list.tasks.indices {
                    if list.tasks[j].id == taskID {
                        list.tasks[j].day = dayStart
                        list.tasks[j].reminderMinutes = updatedStart
                        list.tasks[j].durationMinutes = updatedDuration
                        list.tasks[j].completedAt = nil
                        list.tasks[j].breakStartedAt = list.tasks[j].breakStartedAt ?? now
                        list.tasks[j].updatedAt = now
                    } else if let change = frozenChanges[list.tasks[j].id] {
                        if let movedDay = change.day { list.tasks[j].day = movedDay }
                        list.tasks[j].reminderMinutes = change.startMinutes
                        list.tasks[j].durationMinutes = change.durationMinutes
                        list.tasks[j].updatedAt = now
                    }
                }
            }
        }
        let otherCount = frozenChanges.keys.filter { $0 != taskID }.count
        toast = otherCount > 0
            ? "Extended break by \(minutes)m · adjusted \(otherCount) other\(otherCount == 1 ? "" : "s")"
            : "Snoozed break by \(minutes)m"
    }

    /// Starts a planned break now. It runs from this minute for its planned
    /// length, the end alarm is set for then, and the tasks after it move along.
    /// Until this is called a break is a placeholder and never fires by itself.
    package func startBreak(taskID: String) async {
        guard let idx = tasks.tasks.firstIndex(where: { $0.id == taskID && $0.isBreak }) else { return }
        let existing = tasks.tasks[idx]
        guard existing.breakStartedAt == nil else { return }
        let cal = Calendar.current
        let now = Date()
        let dayStart = cal.startOfDay(for: now)
        let nowMinutes = Int(now.timeIntervalSince(dayStart) / 60)
        let start = max(0, min(24 * 60 - PlanSchedule.gridStepMinutes, PlanSchedule.snapToGrid(nowMinutes)))
        let duration = max(PlanSchedule.gridStepMinutes, existing.durationMinutes ?? state.settings.defaultBreakMinutes)

        var reflowChanges: [String: PlanSchedule.CalendarTimeChange] = [:]
        if Self.isDynamicFlowEnabled {
            if let d = existing.day, cal.isDate(d, inSameDayAs: dayStart), let prevStart = existing.startMinutes {
                reflowChanges = PlanSchedule.reflowAfterEdit(
                    editedTaskID: taskID,
                    oldStartMinutes: prevStart,
                    oldDurationMinutes: max(5, existing.durationMinutes ?? PlanTask.defaultDuration),
                    newStartMinutes: start,
                    newDurationMinutes: duration,
                    day: dayStart,
                    allTasks: tasks.tasks,
                    progress: state.progress,
                    allowReorder: false,
                    calendar: cal
                )
            } else {
                reflowChanges = PlanSchedule.reflowAfterInsert(
                    insertedTaskID: taskID,
                    startMinutes: start,
                    durationMinutes: duration,
                    day: dayStart,
                    allTasks: tasks.tasks.filter { $0.id != taskID },
                    progress: state.progress,
                    calendar: cal
                )
            }
        }
        let frozenChanges = reflowChanges

        mutationGeneration += 1
        tasks.tasks[idx].day = dayStart
        tasks.tasks[idx].reminderMinutes = start
        tasks.tasks[idx].durationMinutes = duration
        tasks.tasks[idx].completedAt = nil
        tasks.tasks[idx].breakStartedAt = now
        tasks.tasks[idx].updatedAt = now
        for j in tasks.tasks.indices where j != idx {
            guard let change = frozenChanges[tasks.tasks[j].id] else { continue }
            if let movedDay = change.day { tasks.tasks[j].day = movedDay }
            tasks.tasks[j].reminderMinutes = change.startMinutes
            tasks.tasks[j].durationMinutes = change.durationMinutes
            tasks.tasks[j].updatedAt = now
        }

        _ = await PlanNotifications.requestAuthorization()
        await saveTasksChange {
            try await PlanTaskRepository.update { list in
                for j in list.tasks.indices {
                    if list.tasks[j].id == taskID {
                        list.tasks[j].day = dayStart
                        list.tasks[j].reminderMinutes = start
                        list.tasks[j].durationMinutes = duration
                        list.tasks[j].completedAt = nil
                        list.tasks[j].breakStartedAt = now
                        list.tasks[j].updatedAt = now
                    } else if let change = frozenChanges[list.tasks[j].id] {
                        if let movedDay = change.day { list.tasks[j].day = movedDay }
                        list.tasks[j].reminderMinutes = change.startMinutes
                        list.tasks[j].durationMinutes = change.durationMinutes
                        list.tasks[j].updatedAt = now
                    }
                }
            }
        }
        // Set the alarm now and wait for it, instead of leaving it to the background rescheduler,
        // so a failure can be told to the person instead of passing silently.
        await PlanNotifications.reschedule(state: state, tasks: tasks, cardsDue: cards.total)
        let endText = tasks.tasks.first(where: { $0.id == taskID })?
            .breakEndDate(calendar: cal)?
            .formatted(date: .omitted, time: .shortened) ?? ""
        if let problem = BreakAlarmScheduler.lastProblem {
            toast = "Break started · until \(endText). \(problem)"
        } else {
            toast = "Break started · until \(endText)"
        }
    }

    package func completeBreak(taskID: String) async {
        guard let idx = tasks.tasks.firstIndex(where: { $0.id == taskID && $0.isBreak }) else { return }
        let now = Date()
        BreakAlarmScheduler.cancel(taskID: taskID)
        mutationGeneration += 1
        tasks.tasks[idx].completedAt = now
        tasks.tasks[idx].updatedAt = now
        await saveTasksChange {
            try await PlanTaskRepository.update { list in
                guard let i = list.tasks.firstIndex(where: { $0.id == taskID }) else { return }
                list.tasks[i].completedAt = now
                list.tasks[i].updatedAt = now
            }
        }
        await adjustScheduleForActualEnd(taskID: taskID, actualEnd: now, fromActiveTimer: false)
    }

    /// Commits everything the user chose in Plan Day (carry-overs, lectures,
    /// QBanks, flashcards, breaks) to `targetDay` in exact list order, respecting
    /// edited durations and Pinned vs Auto start times.
    func commitPlanDay(
        targetDay: Date,
        entries: [PlanDayCommitEntry]
    ) async {
        guard !entries.isEmpty else { return }
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: targetDay)
        let now = Date()

        var slotInputs: [PlanSchedule.PlanDaySlotInput] = []
        var carryOverIDs: Set<String> = []
        var carryOverUpdates: [String: (duration: Int, slotKey: String)] = [:]
        var createdRaw: [(slotKey: String, task: PlanTask)] = []

        for (idx, entry) in entries.enumerated() {
            let slotKey = "entry-\(idx)"
            switch entry {
            case .carryOver(let carry):
                let dur = max(5, carry.durationMinutes)
                slotInputs.append(
                    PlanSchedule.PlanDaySlotInput(
                        id: slotKey,
                        durationMinutes: dur,
                        pinnedStartMinutes: carry.pinnedStartMinutes
                    )
                )
                carryOverIDs.insert(carry.task.id)
                carryOverUpdates[carry.task.id] = (dur, slotKey)
            case .new(let input):
                let dur = max(5, input.durationMinutes)
                slotInputs.append(
                    PlanSchedule.PlanDaySlotInput(
                        id: slotKey,
                        durationMinutes: dur,
                        pinnedStartMinutes: input.pinnedStartMinutes
                    )
                )
                let newTask = PlanTask(
                    title: input.title,
                    day: dayStart,
                    reminderMinutes: input.pinnedStartMinutes,
                    durationMinutes: dur,
                    subjectTagID: input.subjectTagID,
                    chapterID: input.chapterID,
                    qbankModuleID: input.qbankModuleID,
                    kind: input.kind,
                    isBreak: input.isBreak,
                    createdAt: now
                )
                createdRaw.append((slotKey, newTask))
            }
        }

        let slots = PlanSchedule.slotPlanDayItems(
            slotInputs,
            day: dayStart,
            existingTasks: tasks.tasks,
            excludingTaskIDs: carryOverIDs,
            studyStartMinutes: state.settings.studyStartMinutes,
            studyEndMinutes: state.settings.studyEndMinutes,
            now: now,
            calendar: cal
        )

        let createdSlotted: [PlanTask] = createdRaw.map { pair in
            var copy = pair.task
            if let slot = slots[pair.slotKey] {
                copy.day = slot.day
                copy.reminderMinutes = slot.startMinutes
                copy.durationMinutes = slot.durationMinutes
            }
            return copy
        }

        let frozenCarryOverUpdates = carryOverUpdates

        mutationGeneration += 1
        for i in tasks.tasks.indices {
            guard let info = frozenCarryOverUpdates[tasks.tasks[i].id],
                  let slot = slots[info.slotKey] else { continue }
            tasks.tasks[i].day = slot.day
            tasks.tasks[i].reminderMinutes = slot.startMinutes
            tasks.tasks[i].durationMinutes = info.duration
            tasks.tasks[i].updatedAt = now
        }
        tasks.tasks.append(contentsOf: createdSlotted)

        _ = await PlanNotifications.requestAuthorization()
        await saveTasksChange {
            try await PlanTaskRepository.update { list in
                for i in list.tasks.indices {
                    guard let info = frozenCarryOverUpdates[list.tasks[i].id],
                          let slot = slots[info.slotKey] else { continue }
                    list.tasks[i].day = slot.day
                    list.tasks[i].reminderMinutes = slot.startMinutes
                    list.tasks[i].durationMinutes = info.duration
                    list.tasks[i].updatedAt = now
                }
                list.tasks.append(contentsOf: createdSlotted)
            }
        }

        let studyCount = entries.reduce(0) { count, entry in
            switch entry {
            case .carryOver(let c): count + (c.task.isBreak ? 0 : 1)
            case .new(let n): count + (n.isBreak ? 0 : 1)
            }
        }
        let label = cal.isDateInToday(dayStart) ? "Today" : (cal.isDateInTomorrow(dayStart) ? "Tomorrow" : dayStart.formatted(.dateTime.weekday(.abbreviated)))
        let total = studyCount > 0 ? studyCount : entries.count
        toast = "Planned \(total) task\(total == 1 ? "" : "s") for \(label)"
    }

    func todayStudyTotals(on day: Date = Date(), window: Range<Date>? = nil) async -> FocusStudyTotals {
        var sessions = await FocusRepository.sessions(on: day)
        if window != nil {
            // A study day spills past midnight, so pull in the following calendar day's sessions too.
            let cal = Calendar.current
            if let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: day)) {
                sessions += await FocusRepository.sessions(on: next)
            }
        }
        return FocusStudyTotals.compute(
            sessions: sessions,
            tasks: tasks,
            progress: state.progress,
            syllabus: state.syllabus,
            tags: subjectTags,
            now: day,
            window: window
        )
    }

    /// The day the Evening Wrap-Up recaps. After midnight and before today's study start the
    /// "evening" still belongs to yesterday, so the recap covers yesterday; once today's study
    /// time begins it covers today.
    var wrapUpDay: Date {
        let cal = Calendar.current
        let now = Date()
        let minutes = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let today = cal.startOfDay(for: now)
        if minutes < state.settings.studyStartMinutes {
            return cal.date(byAdding: .day, value: -1, to: today) ?? today
        }
        return today
    }

    /// Study-day span the recap counts: its study start to the next study start, so work done
    /// between midnight and the study start counts toward the previous day.
    var wrapUpWindow: Range<Date> {
        PlanMath.studyDayWindow(of: wrapUpDay, studyStartMinutes: state.settings.studyStartMinutes)
    }

    var isWrapUpOfYesterday: Bool {
        !Calendar.current.isDateInToday(wrapUpDay)
    }

    // MARK: - Decoupled Lectures, QBank Modules & Syllabus Repair

    func qbankProgress(_ moduleID: String) -> QBankModuleProgress {
        state.progress[qbankModule: moduleID]
    }

    func isQBankModuleDone(_ module: PlanQBankModule) -> Bool {
        if state.progress[qbankModule: module.id].isDone { return true }
        return !module.linkedChapterIDs.isEmpty
            && module.linkedChapterIDs.allSatisfy { state.progress[$0].qbank != nil }
    }

    func setQBankModule(
        _ module: PlanQBankModule,
        done: Bool,
        result: QBankResult?,
        adjustSchedule: Bool = true
    ) async {
        mutationGeneration += 1
        let now = Date()
        state.progress[qbankModule: module.id] = QBankModuleProgress(
            completedAt: done ? now : nil,
            result: done ? result : nil,
            updatedAt: now
        )
        do {
            state.progress = try await PlanRepository.setQBankModuleDone(
                moduleID: module.id,
                done: done,
                result: result,
                linkedChapterIDs: module.linkedChapterIDs
            )
        } catch {
            Log.plan.error("Saving QBank module progress failed: \(error)")
            errorMessage = "Couldn't save QBank module update."
        }
        afterChange()
        if done, adjustSchedule {
            if let timedToday = scheduledTask(near: now, where: { $0.qbankModuleID == module.id }) {
                await adjustScheduleForActualEnd(taskID: timedToday.id, actualEnd: now, fromActiveTimer: false)
            }
        }
    }

    func updateSubject(_ updated: PlanSubject) async {
        guard let idx = state.syllabus.subjects.firstIndex(where: { $0.id == updated.id }) else { return }
        mutationGeneration += 1
        let normalized = SyllabusBuilder.normalizeCapitalization(in: updated)
        let chaptersChanged = state.syllabus.subjects[idx].systems != normalized.systems
        state.syllabus.subjects[idx] = normalized
        if chaptersChanged {
            subjectCards[normalized.id] = nil
            for ch in normalized.chapters { chapterCards[ch.id] = nil }
        }
        do {
            try await PlanRepository.saveSyllabus(state.syllabus)
        } catch {
            Log.plan.error("Saving syllabus edit failed: \(error)")
            errorMessage = "Couldn't save syllabus changes."
        }
        afterChange()
        if chaptersChanged {
            await loadCardCounts(for: normalized)
        }
    }

    @discardableResult
    func deduplicateSubject(subjectID: String) async -> Int {
        guard let idx = state.syllabus.subjects.firstIndex(where: { $0.id == subjectID }) else { return 0 }
        mutationGeneration += 1
        var prog = state.progress
        var durations = state.videoDurations
        let outcome = SyllabusBuilder.deduplicateChapters(
            in: state.syllabus.subjects[idx],
            progress: &prog,
            videoDurations: &durations
        )
        guard outcome.mergedCount > 0 else { return 0 }
        let normalized = SyllabusBuilder.normalizeCapitalization(in: outcome.subject)
        state.syllabus.subjects[idx] = normalized
        state.progress = prog
        state.videoDurations = durations
        subjectCards[subjectID] = nil
        for ch in normalized.chapters { chapterCards[ch.id] = nil }
        do {
            try await PlanRepository.saveSyllabusAndProgress(
                state.syllabus,
                progress: state.progress,
                videoDurations: state.videoDurations
            )
            toast = "Merged \(outcome.mergedCount) duplicate chapter\(outcome.mergedCount == 1 ? "" : "s")"
        } catch {
            Log.plan.error("Deduplicating subject failed: \(error)")
            errorMessage = "Couldn't save repaired syllabus."
        }
        afterChange()
        await loadCardCounts(for: normalized)
        return outcome.mergedCount
    }

    @discardableResult
    func deduplicateQBankModules(subjectID: String) async -> Int {
        guard let idx = state.syllabus.subjects.firstIndex(where: { $0.id == subjectID }) else { return 0 }
        mutationGeneration += 1
        var prog = state.progress
        let outcome = QBankIndexExtractor.deduplicateModules(
            in: state.syllabus.subjects[idx],
            progress: &prog
        )
        state.syllabus.subjects[idx] = outcome.subject
        state.progress = prog
        do {
            try await PlanRepository.saveSyllabusAndProgress(
                state.syllabus,
                progress: state.progress,
                videoDurations: state.videoDurations
            )
            if outcome.mergedCount > 0 {
                toast = "Cleaned up \(outcome.mergedCount) duplicate or junk QBank row\(outcome.mergedCount == 1 ? "" : "s")"
            } else {
                toast = "Normalized QBank titles and systems"
            }
        } catch {
            Log.plan.error("Deduplicating QBank modules failed: \(error)")
            errorMessage = "Couldn't save cleaned QBank list."
        }
        afterChange()
        return outcome.mergedCount
    }

    func normalizeSubjectCapitalization(subjectID: String) async {
        guard let idx = state.syllabus.subjects.firstIndex(where: { $0.id == subjectID }) else { return }
        mutationGeneration += 1
        state.syllabus.subjects[idx] = SyllabusBuilder.normalizeCapitalization(in: state.syllabus.subjects[idx])
        do {
            try await PlanRepository.saveSyllabus(state.syllabus)
            toast = "Applied Medical Title Case"
        } catch {
            Log.plan.error("Normalizing capitalization failed: \(error)")
            errorMessage = "Couldn't save formatting changes."
        }
        afterChange()
    }

    func saveQBankModules(subjectID: String, modules newModules: [PlanQBankModule], replace: Bool) async {
        guard let idx = state.syllabus.subjects.firstIndex(where: { $0.id == subjectID }) else { return }
        mutationGeneration += 1
        let subject = state.syllabus.subjects[idx]

        let normalizedNew: [PlanQBankModule] = newModules.map { item in
            var copy = item
            copy.title = SyllabusBuilder.medicalTitleCase(copy.title)
            if let sys = copy.systemName { copy.systemName = SyllabusBuilder.medicalTitleCase(sys) }
            if copy.systemID == nil {
                copy.systemID = subject.resolvedSystemID(for: copy)
            }
            copy.schemaTopics = copy.schemaTopics.map(SyllabusBuilder.medicalTitleCase)
            return copy
        }

        if replace {
            state.syllabus.subjects[idx].qbankModules = normalizedNew
        } else {
            var existing = state.syllabus.subjects[idx].qbankModules
            for item in normalizedNew {
                if let eIdx = existing.firstIndex(where: { cur in
                    QBankIndexExtractor.titleSimilarity(cur.title, item.title) >= 0.85
                        || (cur.number != nil && cur.number == item.number && QBankIndexExtractor.titleSimilarity(cur.title, item.title) >= 0.45)
                }) {
                    if existing[eIdx].title.hasPrefix("-") && !item.title.hasPrefix("-") {
                        existing[eIdx].title = item.title
                    } else if item.title.count > existing[eIdx].title.count && QBankIndexExtractor.titleSimilarity(existing[eIdx].title, item.title) >= 0.85 {
                        existing[eIdx].title = item.title
                    }
                    existing[eIdx].number = existing[eIdx].number ?? item.number
                    if item.questionCount > 0 { existing[eIdx].questionCount = item.questionCount }
                    if let sys = item.systemName, !sys.isEmpty {
                        let changed = existing[eIdx].systemName?.caseInsensitiveCompare(sys) != .orderedSame
                        existing[eIdx].systemName = sys
                        if changed && item.systemID == nil {
                            existing[eIdx].systemID = nil
                        }
                    }
                    if let sid = item.systemID {
                        existing[eIdx].systemID = sid
                    } else if existing[eIdx].systemID == nil {
                        existing[eIdx].systemID = subject.resolvedSystemID(for: existing[eIdx])
                    }
                    var mergedLinks = existing[eIdx].linkedChapterIDs
                    for cid in item.linkedChapterIDs where !mergedLinks.contains(cid) {
                        mergedLinks.append(cid)
                    }
                    existing[eIdx].linkedChapterIDs = mergedLinks
                    var mergedSchema = existing[eIdx].schemaTopics
                    var seenSchema = Set(mergedSchema.map(SyllabusBuilder.normalise))
                    for topic in item.schemaTopics where seenSchema.insert(SyllabusBuilder.normalise(topic)).inserted {
                        mergedSchema.append(topic)
                    }
                    existing[eIdx].schemaTopics = mergedSchema
                } else {
                    existing.append(item)
                }
            }
            state.syllabus.subjects[idx].qbankModules = existing
        }
        do {
            try await PlanRepository.saveSyllabus(state.syllabus)
            toast = "Saved \(normalizedNew.count) QBank module\(normalizedNew.count == 1 ? "" : "s")"
        } catch {
            Log.plan.error("Saving QBank modules failed: \(error)")
            errorMessage = "Couldn't save QBank modules."
        }
        afterChange()
    }

    @discardableResult
    func applyQBankSchemas(
        subjectID: String,
        schemas: [ExtractedQBankSchema],
        allowCreatingMissingModules: Bool = true
    ) async -> (updated: Int, matchedLectures: Int) {
        guard let idx = state.syllabus.subjects.firstIndex(where: { $0.id == subjectID }),
              !schemas.isEmpty else { return (0, 0) }
        mutationGeneration += 1
        var subject = state.syllabus.subjects[idx]
        var updatedCount = 0
        var touchedIDs: [String] = []
        var seenTouched = Set<String>()
        let now = Date()

        for schema in schemas {
            let formattedTitle = SyllabusBuilder.medicalTitleCase(schema.moduleTitle)
            let formattedTopics = schema.schemaTopics.map(SyllabusBuilder.medicalTitleCase)
            let existingIdx = QBankIndexExtractor.matchSchemaTargetIndex(for: schema, in: subject.qbankModules)
            if existingIdx == nil {
                // Never invent phantom modules from clipped / noisy / non-Latin OCR fragments.
                let clean = QBankIndexExtractor.isPlausibleModuleTitle(formattedTitle)
                    && !QBankIndexExtractor.isClippedTitleFragment(formattedTitle)
                guard allowCreatingMissingModules, clean else { continue }
            }

            let targetModuleID: String
            if let mIdx = existingIdx {
                var mod = subject.qbankModules[mIdx]
                var seenSchema = Set(mod.schemaTopics.map(SyllabusBuilder.normalise))
                for topic in formattedTopics where seenSchema.insert(SyllabusBuilder.normalise(topic)).inserted {
                    mod.schemaTopics.append(topic)
                }
                if mod.questionCount == 0, let q = schema.questionCount {
                    mod.questionCount = q
                }
                subject.qbankModules[mIdx] = mod
                targetModuleID = mod.id
            } else {
                let created = PlanQBankModule(
                    title: formattedTitle,
                    systemName: nil,
                    systemID: nil,
                    questionCount: schema.questionCount ?? 0,
                    schemaTopics: formattedTopics,
                    linkedChapterIDs: []
                )
                subject.qbankModules.append(created)
                targetModuleID = created.id
            }

            if seenTouched.insert(targetModuleID).inserted {
                touchedIDs.append(targetModuleID)
            }
            if schema.isCompleted && !state.progress[qbankModule: targetModuleID].isDone {
                state.progress[qbankModule: targetModuleID] = QBankModuleProgress(
                    completedAt: now,
                    result: nil,
                    updatedAt: now
                )
            }
            updatedCount += 1
        }

        subject = SyllabusBuilder.normalizeCapitalization(in: subject)
        let touchedSet = Set(touchedIDs)
        let targetModules = subject.qbankModules.filter { touchedSet.contains($0.id) }

        isMatchingSchemas = true
        schemaMatchProgress = 0
        let matchedByModule = await PlanRepository.matchQBankSchemasToChapters(
            modules: targetModules,
            in: subject
        ) { [weak self] progress in
            self?.schemaMatchProgress = progress
        }
        isMatchingSchemas = false
        schemaMatchProgress = 0

        var totalLinked = 0
        for mIdx in subject.qbankModules.indices where touchedSet.contains(subject.qbankModules[mIdx].id) {
            let modID = subject.qbankModules[mIdx].id
            let matchedIDs = matchedByModule[modID] ?? []
            if !matchedIDs.isEmpty {
                subject.qbankModules[mIdx].linkedChapterIDs = matchedIDs
                totalLinked += matchedIDs.count
                if subject.qbankModules[mIdx].systemID == nil,
                   let topChapterID = matchedIDs.first,
                   let sys = subject.systems.first(where: { $0.chapters.contains { $0.id == topChapterID } }) {
                    subject.qbankModules[mIdx].systemID = sys.id
                    if (subject.qbankModules[mIdx].systemName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        subject.qbankModules[mIdx].systemName = sys.name
                    }
                }
            }
        }

        state.syllabus.subjects[idx] = SyllabusBuilder.normalizeCapitalization(in: subject)
        do {
            try await PlanRepository.saveSyllabusAndProgress(
                state.syllabus,
                progress: state.progress,
                videoDurations: state.videoDurations
            )
            toast = totalLinked > 0
                ? "Imported \(updatedCount) Schema list\(updatedCount == 1 ? "" : "s") · linked \(totalLinked) lecture\(totalLinked == 1 ? "" : "s")"
                : "Imported \(updatedCount) QBank Schema list\(updatedCount == 1 ? "" : "s")"
        } catch {
            Log.plan.error("Applying QBank schemas failed: \(error)")
            errorMessage = "Couldn't save Schema topics."
        }
        afterChange()
        return (updatedCount, totalLinked)
    }

    @discardableResult
    func rematchAllQBankSchemas(subjectID: String) async -> Int {
        guard !isMatchingSchemas,
              let idx = state.syllabus.subjects.firstIndex(where: { $0.id == subjectID }) else { return 0 }
        var subject = state.syllabus.subjects[idx]
        let modulesWithSchema = subject.qbankModules.filter { !$0.schemaTopics.isEmpty }
        guard !modulesWithSchema.isEmpty else {
            toast = "No Schema topics available to match yet."
            return 0
        }

        mutationGeneration += 1
        isMatchingSchemas = true
        schemaMatchProgress = 0
        defer {
            isMatchingSchemas = false
            schemaMatchProgress = 0
        }

        let matchedByModule = await PlanRepository.matchQBankSchemasToChapters(
            modules: modulesWithSchema,
            in: subject
        ) { [weak self] progress in
            self?.schemaMatchProgress = progress
        }

        var matchedModules = 0
        var totalLinked = 0
        for mIdx in subject.qbankModules.indices {
            let modID = subject.qbankModules[mIdx].id
            guard let matchedIDs = matchedByModule[modID], !matchedIDs.isEmpty else { continue }
            subject.qbankModules[mIdx].linkedChapterIDs = matchedIDs
            matchedModules += 1
            totalLinked += matchedIDs.count
            if subject.qbankModules[mIdx].systemID == nil,
               let topChapterID = matchedIDs.first,
               let sys = subject.systems.first(where: { $0.chapters.contains { $0.id == topChapterID } }) {
                subject.qbankModules[mIdx].systemID = sys.id
                if (subject.qbankModules[mIdx].systemName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    subject.qbankModules[mIdx].systemName = sys.name
                }
            }
        }

        guard let latestIdx = state.syllabus.subjects.firstIndex(where: { $0.id == subjectID }) else { return 0 }
        state.syllabus.subjects[latestIdx] = SyllabusBuilder.normalizeCapitalization(in: subject)
        do {
            try await PlanRepository.saveSyllabus(state.syllabus)
            toast = matchedModules > 0
                ? "Matched \(matchedModules) QBank\(matchedModules == 1 ? "" : "s") · \(totalLinked) lecture link\(totalLinked == 1 ? "" : "s")"
                : "No confident lecture matches found from Schema topics."
        } catch {
            Log.plan.error("Rematching QBank schemas failed: \(error)")
            errorMessage = "Couldn't save Schema lecture links."
        }
        afterChange()
        return matchedModules
    }

    @discardableResult
    func rematchSingleQBankSchema(subjectID: String, moduleID: String) async -> [String] {
        guard !isMatchingSchemas,
              let idx = state.syllabus.subjects.firstIndex(where: { $0.id == subjectID }),
              let mIdx = state.syllabus.subjects[idx].qbankModules.firstIndex(where: { $0.id == moduleID }) else {
            return []
        }
        var subject = state.syllabus.subjects[idx]
        let mod = subject.qbankModules[mIdx]
        guard !mod.schemaTopics.isEmpty else { return [] }

        mutationGeneration += 1
        isMatchingSchemas = true
        schemaMatchProgress = 0.25
        defer {
            isMatchingSchemas = false
            schemaMatchProgress = 0
        }

        let matchedIDs = await PlanRepository.matchQBankSchemaToChapters(
            schemaTopics: mod.schemaTopics,
            in: subject,
            preferredSystemID: subject.resolvedSystemID(for: mod),
            moduleTitle: mod.title,
            systemName: mod.systemName
        )
        schemaMatchProgress = 1.0

        guard !matchedIDs.isEmpty,
              let latestIdx = state.syllabus.subjects.firstIndex(where: { $0.id == subjectID }),
              let latestMIdx = state.syllabus.subjects[latestIdx].qbankModules.firstIndex(where: { $0.id == moduleID }) else {
            toast = "No confident lecture matches found for \(mod.title)."
            return []
        }

        subject = state.syllabus.subjects[latestIdx]
        subject.qbankModules[latestMIdx].linkedChapterIDs = matchedIDs
        if subject.qbankModules[latestMIdx].systemID == nil,
           let topChapterID = matchedIDs.first,
           let sys = subject.systems.first(where: { $0.chapters.contains { $0.id == topChapterID } }) {
            subject.qbankModules[latestMIdx].systemID = sys.id
            if (subject.qbankModules[latestMIdx].systemName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                subject.qbankModules[latestMIdx].systemName = sys.name
            }
        }
        state.syllabus.subjects[latestIdx] = SyllabusBuilder.normalizeCapitalization(in: subject)
        do {
            try await PlanRepository.saveSyllabus(state.syllabus)
            toast = "Linked \(matchedIDs.count) lecture\(matchedIDs.count == 1 ? "" : "s") for \(mod.title)"
        } catch {
            Log.plan.error("Rematching QBank schema failed: \(error)")
            errorMessage = "Couldn't save Schema lecture link."
        }
        afterChange()
        return matchedIDs
    }

    func saveUnifiedQBankImport(
        subjectID: String,
        modules: [PlanQBankModule],
        schemas: [ExtractedQBankSchema],
        replace: Bool
    ) async {
        if !modules.isEmpty {
            await saveQBankModules(subjectID: subjectID, modules: modules, replace: replace)
        }
        if !schemas.isEmpty {
            _ = await applyQBankSchemas(
                subjectID: subjectID,
                schemas: schemas,
                allowCreatingMissingModules: modules.isEmpty
            )
        }
    }

    func qbankSchemaDeck(for module: PlanQBankModule, in subject: PlanSubject) async -> DeckID? {
        @Dependency(\.planDataClient) var client
        var clauses: [String] = []

        if !module.schemaTopics.isEmpty {
            let terms = module.schemaTopics
                .flatMap { QBankIndexExtractor.schemaSearchTerms(from: $0) }
                .prefix(12)
                .map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"" }
            if !terms.isEmpty {
                let textClause = "(" + terms.joined(separator: " OR ") + ")"
                if let subjQuery = subject.cardQuery {
                    clauses.append("\(subjQuery) \(textClause)")
                } else {
                    clauses.append(textClause)
                }
            }
        }

        let linkedQueries = module.linkedChapterIDs
            .compactMap { cid in subject.chapters.first { $0.id == cid }?.cardQuery }
        if !linkedQueries.isEmpty {
            clauses.append("(" + linkedQueries.joined(separator: " OR ") + ")")
        }

        guard !clauses.isEmpty else { return nil }
        let search = "(" + clauses.joined(separator: " OR ") + ") -is:suspended"
        let cleanTitle = module.title.replacingOccurrences(of: "::", with: " ")
        do {
            let id = try await client.buildFilteredDeck("QBank cards::\(cleanTitle)", search, 9999)
            store.invalidateAll()
            return id
        } catch {
            Log.plan.error("QBank schema deck failed: \(error)")
            errorMessage = "No matching flashcards found for this QBank yet."
            return nil
        }
    }

    func rebuildSubjectLectures(subjectID: String, entries: [ExtractedLectureEntry]) async {
        guard let idx = state.syllabus.subjects.firstIndex(where: { $0.id == subjectID }),
              !entries.isEmpty else { return }
        mutationGeneration += 1
        var subject = state.syllabus.subjects[idx]
        let oldChapters = subject.chapters
        var usedOldIDs = Set<String>()

        func findMatchingOld(for title: String) -> PlanChapter? {
            let targetKey = SyllabusBuilder.normalizedTitleKey(title)
            guard !targetKey.isEmpty else { return nil }
            if let exact = oldChapters.first(where: { !usedOldIDs.contains($0.id) && SyllabusBuilder.normalizedTitleKey($0.name) == targetKey }) {
                return exact
            }
            return oldChapters.first(where: {
                guard !usedOldIDs.contains($0.id) else { return false }
                let k = SyllabusBuilder.normalizedTitleKey($0.name)
                return k.count >= 5 && (k.contains(targetKey) || targetKey.contains(k))
            })
        }

        // Deduplicate entries by normalized title while preserving scroll order.
        var dedupEntries: [ExtractedLectureEntry] = []
        var seenKeys = Set<String>()
        for e in entries {
            let key = SyllabusBuilder.normalizedTitleKey(e.title)
            if !key.isEmpty && seenKeys.insert(key).inserted {
                dedupEntries.append(e)
            }
        }

        var systemsOrder: [String] = []
        var chaptersBySystem: [String: [PlanChapter]] = [:]
        var updatedDurations = state.videoDurations

        for (index, entry) in dedupEntries.enumerated() {
            let rawSysName = (entry.contextHints.last?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? subject.name
            let sysName = SyllabusBuilder.medicalTitleCase(rawSysName)
            if chaptersBySystem[sysName] == nil {
                systemsOrder.append(sysName)
                chaptersBySystem[sysName] = []
            }
            let numPrefix = String(format: "%02d ", index + 1)
            let stripped = SyllabusBuilder.stripLeadingNumber(entry.title)
            let formattedTitle = SyllabusBuilder.medicalTitleCase(stripped.isEmpty ? entry.title : stripped)
            let displayName = "\(numPrefix)\(formattedTitle)"

            if let match = findMatchingOld(for: entry.title) {
                usedOldIDs.insert(match.id)
                let updatedChapter = PlanChapter(
                    id: match.id,
                    name: displayName,
                    tag: match.allTags.first,
                    linkedTags: match.allTags
                )
                chaptersBySystem[sysName]?.append(updatedChapter)
                updatedDurations[match.id] = entry.minutes
            } else {
                let newID = "\(subject.id)::lec::\(UUID().uuidString)"
                let newChapter = PlanChapter(id: newID, name: displayName)
                chaptersBySystem[sysName]?.append(newChapter)
                updatedDurations[newID] = entry.minutes
            }
        }

        subject.systems = systemsOrder.enumerated().map { sIdx, sysName in
            let existingSys = subject.systems.first { SyllabusBuilder.normalise($0.name) == SyllabusBuilder.normalise(sysName) }
            return PlanSystem(
                id: existingSys?.id ?? "\(subject.id)::sys::\(sIdx)::\(SyllabusBuilder.tagComponent(sysName))",
                name: sysName,
                chapters: chaptersBySystem[sysName] ?? []
            )
        }
        subject.customEdited = true
        subject = SyllabusBuilder.normalizeCapitalization(in: subject)

        state.syllabus.subjects[idx] = subject
        state.videoDurations = updatedDurations
        subjectCards[subjectID] = nil
        for ch in subject.chapters { chapterCards[ch.id] = nil }

        do {
            try await PlanRepository.saveSyllabusAndProgress(
                state.syllabus,
                progress: state.progress,
                videoDurations: state.videoDurations
            )
            toast = "Rebuilt \(dedupEntries.count) lecture\(dedupEntries.count == 1 ? "" : "s") from recording"
        } catch {
            Log.plan.error("Rebuilding subject lectures failed: \(error)")
            errorMessage = "Couldn't save rebuilt lecture list."
        }
        afterChange()
        await loadCardCounts(for: subject)
    }

    func fetchAvailableTags(for subjectName: String) async -> [String] {
        let all = await PlanRepository.allCollectionTags()
        let partsSet = Set(all.flatMap { tag -> [String] in
            let comps = tag.components(separatedBy: "::")
            return comps.count > 1 ? (1..<comps.count).map { comps.prefix($0).joined(separator: "::") } : []
        })
        let leaves = all.filter { !partsSet.contains($0) }
        let subjKey = SyllabusBuilder.normalise(subjectName)
        return leaves.sorted { a, b in
            let am = !subjKey.isEmpty && SyllabusBuilder.normalise(a).contains(subjKey)
            let bm = !subjKey.isEmpty && SyllabusBuilder.normalise(b).contains(subjKey)
            if am != bm { return am }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }
}

struct PlanDayCarryOverInput: Sendable {
    var task: PlanTask
    var durationMinutes: Int
    var pinnedStartMinutes: Int? = nil
}

struct PlanDayNewTaskInput: Sendable {
    var title: String
    var durationMinutes: Int
    var subjectTagID: String?
    var chapterID: String?
    var qbankModuleID: String? = nil
    var kind: PlanItemKind?
    var pinnedStartMinutes: Int? = nil
    var isBreak: Bool = false
}

enum PlanDayCommitEntry: Sendable {
    case carryOver(PlanDayCarryOverInput)
    case new(PlanDayNewTaskInput)
}

struct PlanDayGroup: Identifiable {
    var day: Date
    var tasks: [PlanTask]
    var id: Date { day }
}

struct PlanCelebration: Identifiable, Equatable {
    enum Level { case chapter, system, subject }
    var id = UUID()
    var level: Level
    var title: String

    var heading: String {
        switch level {
        case .chapter: "Chapter done"
        case .system: "System complete!"
        case .subject: "Subject complete!"
        }
    }
}
