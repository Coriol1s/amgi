#if os(iOS)
import AnkiClients
import AppCore
import AppIntents
import AppShared
import Dependencies
import Foundation
import IntentsFeature
import Synchronization
import Testing
@testable import PlanFeature

@MainActor
@Suite(.serialized)
struct VitalsFocusAndIntentsTests {
    private var sampleSyllabus: PlanSyllabus {
        PlanSyllabus(subjects: SyllabusBuilder.subjects(fromTags: [
            "Marrow_ED8::Medicine::Gastroenterology::01_Diarrhea",
            "Marrow_ED8::Medicine::Cardiology::03_Aortic_stenosis",
        ]))
    }

    private func makeInMemoryPlanClient(
        initialState: PlanState? = nil,
        initialTasks: PlanTaskList = PlanTaskList()
    ) throws -> (client: PlanDataClient, storage: Mutex<[String: Data]>) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var initial: [String: Data] = [:]
        if let state = initialState {
            initial[PlanKeys.settings] = try encoder.encode(state.settings)
            initial[PlanKeys.syllabus] = try encoder.encode(state.syllabus)
            initial[PlanKeys.progress(round: state.settings.currentRound)] = try encoder.encode(state.progress)
        }
        initial[PlanKeys.tasks] = try encoder.encode(initialTasks)
        let storage = Mutex<[String: Data]>(initial)
        var client = PlanDataClient()
        client.load = { key in storage.withLock { $0[key] } }
        client.save = { key, data in storage.withLock { $0[key] = data } }
        client.allTags = { [] }
        client.countCards = { _ in 0 }
        client.unsuspend = { _ in 0 }
        return (client, storage)
    }

    @Test func infoPlistDeclaresMarrowQueryScheme() throws {
        let schemes = try #require(Bundle.main.object(forInfoDictionaryKey: "LSApplicationQueriesSchemes") as? [String])
        #expect(schemes.contains("marrow"))
    }

    @Test func openMarrowUsesDirectSchemeAndFallsBackToToast() {
        FocusModel.shared.toast = nil
        defer { FocusModel.shared.toast = nil }

        var openedURLs: [URL] = []
        FocusMarrow.open(
            canOpen: { $0.scheme == "marrow" },
            launch: { url, completion in
                openedURLs.append(url)
                completion(true)
            }
        )
        #expect(openedURLs == [URL(string: "marrow://")!])
        #expect(FocusModel.shared.toast == nil)

        openedURLs.removeAll()
        FocusMarrow.open(
            canOpen: { _ in false },
            launch: { url, completion in
                openedURLs.append(url)
                completion(true)
            }
        )
        #expect(openedURLs.isEmpty)
        #expect(FocusModel.shared.toast == FocusMarrow.fallbackToast)
    }

    @Test func logQBankIntentValidatesNonNegativeScoreAndAttachesResult() async throws {
        #expect(LogQBankIntent.validatedResult(correct: -1, total: 20) == nil)
        #expect(LogQBankIntent.validatedResult(correct: 21, total: 20) == nil)
        #expect(LogQBankIntent.validatedResult(correct: 5, total: 0) == nil)
        #expect(LogQBankIntent.validatedResult(correct: 0, total: 20) == QBankResult(correct: 0, total: 20))
        #expect(LogQBankIntent.validatedResult(correct: 16, total: 20) == QBankResult(correct: 16, total: 20))

        let chapterID = "Marrow_ED8::Medicine::Gastroenterology::01_Diarrhea"
        var initial = PlanState(syllabus: sampleSyllabus)
        initial.progress[chapterID].set(.video, done: true)

        let updated = LogQBankIntent.applyResult(
            to: initial,
            chapterID: chapterID,
            result: QBankResult(correct: 18, total: 20)
        )
        #expect(updated.progress[chapterID].isDone(.qbank))
        #expect(updated.progress[chapterID].qbankResult == QBankResult(correct: 18, total: 20))

        let (client, _) = try makeInMemoryPlanClient(initialState: initial)
        try await withDependencies {
            $0.planDataClient = client
        } operation: {
            var negativeIntent = LogQBankIntent()
            negativeIntent.correct = -3
            negativeIntent.total = 20
            _ = try await negativeIntent.perform()
            let saved = try await PlanRepository.load()
            #expect(saved.progress[chapterID].isDone(.qbank))
            #expect(saved.progress[chapterID].qbankResult == nil)
        }
    }

    @Test func calendarTimerResolvesChapterAndMarksVideoWatchedInPlan() async throws {
        FocusLocalStore.clearAll()
        PlanPendingMarks.clear()
        PlanPendingTasks.clear()
        defer {
            FocusLocalStore.clearAll()
            PlanPendingMarks.clear()
            PlanPendingTasks.clear()
            FocusModel.shared.finishPrompt = nil
            FocusModel.shared.startPrompt = nil
        }

        let chapterID = "Marrow_ED8::Medicine::Gastroenterology::01_Diarrhea"
        let unlinkedTask = PlanTask(
            id: "task-unlinked",
            title: "01 Diarrhea — Video",
            day: Calendar.current.startOfDay(for: Date()),
            subjectTagID: "Medicine",
            chapterID: nil,
            kind: .video
        )
        let (client, _) = try makeInMemoryPlanClient(
            initialState: PlanState(syllabus: sampleSyllabus),
            initialTasks: PlanTaskList(tasks: [unlinkedTask])
        )

        try await withDependencies {
            $0.planDataClient = client
            $0.deckClient.fetchAll = { [] }
            $0.deckClient.fetchTree = { [] }
        } operation: {
            PlanModel.shared.loaded = false
            PlanModel.shared.state = PlanState()
            PlanModel.shared.tasks = PlanTaskList()

            await FocusModel.shared.start(unlinkedTask)
            let active = try #require(FocusModel.shared.active)
            #expect(active.chapterID == chapterID)
            #expect(active.kind == .video)

            await FocusModel.shared.finish()
            let prompt = try #require(FocusModel.shared.finishPrompt)
            await FocusModel.shared.markDone(prompt.focus)

            #expect(PlanModel.shared.state.progress[chapterID].isDone(.video))
            let stored = try await PlanRepository.load()
            #expect(stored.progress[chapterID].isDone(.video))
        }
    }

    @Test func closedMarrowNotificationAndLocalPendingMarksMarkVideoWatchedWhenPlanNotLoaded() async throws {
        FocusLocalStore.clearAll()
        PlanPendingMarks.clear()
        PlanPendingTasks.clear()
        defer {
            FocusLocalStore.clearAll()
            PlanPendingMarks.clear()
            PlanPendingTasks.clear()
        }

        let chapter1 = "Marrow_ED8::Medicine::Gastroenterology::01_Diarrhea"
        let chapter2 = "Marrow_ED8::Medicine::Cardiology::03_Aortic_stenosis"
        let task1 = PlanTask(id: "t1", title: "01 Diarrhea — Video", day: Date(), chapterID: chapter1, kind: .video)
        let task2 = PlanTask(id: "t2", title: "03 Aortic stenosis — Video", day: Date(), chapterID: chapter2, kind: .video)
        let (client, _) = try makeInMemoryPlanClient(
            initialState: PlanState(syllabus: sampleSyllabus),
            initialTasks: PlanTaskList(tasks: [task1, task2])
        )

        try await withDependencies {
            $0.planDataClient = client
            $0.deckClient.fetchAll = { [] }
            $0.deckClient.fetchTree = { [] }
        } operation: {
            // 1. Cold-launch notification action (PlanModel.loaded == false)
            await FocusModel.shared.start(task1)
            PlanModel.shared.loaded = false
            PlanModel.shared.state = PlanState()

            await FocusModel.shared.handleNotification(
                action: FocusNotifications.Action.markWatched,
                category: FocusNotifications.Category.marrowVideo,
                text: nil
            )
            #expect(PlanModel.shared.state.progress[chapter1].isDone(.video))
            let afterNotification = try await PlanRepository.load()
            #expect(afterNotification.progress[chapter1].isDone(.video))

            // 2. Live Activity finishLocally + localCopyChanged when PlanModel.loaded == false
            await FocusModel.shared.start(task2)
            PlanModel.shared.loaded = false
            PlanModel.shared.state = PlanState()

            FocusLocalStore.finishLocally(markDone: true)
            await FocusModel.shared.localCopyChanged()

            #expect(PlanPendingMarks.load().isEmpty)
            #expect(PlanPendingTasks.load().isEmpty)
            #expect(PlanModel.shared.state.progress[chapter2].isDone(.video))
            let afterPendingMarks = try await PlanRepository.load()
            #expect(afterPendingMarks.progress[chapter2].isDone(.video))
        }
    }

    @Test func applyPendingMarksRetainsMarksWhenSaveFails() async throws {
        PlanPendingMarks.clear()
        PlanPendingTasks.clear()
        defer {
            PlanPendingMarks.clear()
            PlanPendingTasks.clear()
        }

        let mark = PlanPendingMark(chapterID: "c1", kind: .video, date: Date(timeIntervalSince1970: 1_800_000_000))
        PlanPendingMarks.append(mark)

        struct SaveFailure: Error {}
        var failingClient = PlanDataClient()
        failingClient.load = { _ in nil }
        failingClient.save = { _, _ in throw SaveFailure() }

        await withDependencies {
            $0.planDataClient = failingClient
        } operation: {
            let saved = await PlanRepository.applyPendingMarks()
            #expect(!saved)
            #expect(PlanPendingMarks.load() == [mark])
        }
    }
}
#endif
