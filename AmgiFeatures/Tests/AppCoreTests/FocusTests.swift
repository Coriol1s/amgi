//
//  FocusTests.swift
//  AppCoreTests
//

#if os(iOS)
import AppIntents
#endif
import Foundation
import Synchronization
import Testing
@testable import AppCore

@Suite(.serialized)
struct FocusTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func focus(planned: TimeInterval = 3600, chapterID: String? = "c1", kind: PlanItemKind? = .video) -> ActiveFocus {
        ActiveFocus(
            id: "s1", taskID: "t1", taskDay: nil, title: "01 Diarrhea",
            subjectName: "Medicine", colorHex: "#EF5350", kind: kind,
            chapterID: chapterID, subjectTagID: "Medicine", plannedSeconds: planned, now: t0
        )
    }

    @Test func elapsed_countsWhileRunning_andHoldsWhilePaused() {
        var f = focus()
        #expect(f.elapsed(at: t0.addingTimeInterval(600)) == 600)
        f = f.paused(at: t0.addingTimeInterval(600))
        #expect(f.isPaused)
        #expect(f.elapsed(at: t0.addingTimeInterval(5000)) == 600)
        f = f.resumed(at: t0.addingTimeInterval(1200))
        #expect(f.elapsed(at: t0.addingTimeInterval(1500)) == 900)
    }

    @Test func cap_stopsAtTwicePlanned() {
        let f = focus(planned: 1800)
        let late = t0.addingTimeInterval(10 * 3600)
        #expect(f.cap == 3600)
        #expect(f.hitCap(at: late))
        #expect(f.elapsed(at: late) == 3600)
        let settled = f.settled(at: late)
        #expect(settled.isPaused)
        #expect(settled.pausedAt == t0.addingTimeInterval(3600))
        // A capped timer can't be resumed.
        #expect(settled.resumed(at: late).isPaused)
    }

    @Test func session_leavesOutPauses_andEndsWhenPaused() {
        let f = focus()
            .paused(at: t0.addingTimeInterval(600))
        let s = f.session(endingAt: t0.addingTimeInterval(4000), device: "d")
        #expect(s.activeSeconds == 600)
        #expect(s.endedAt == t0.addingTimeInterval(600))
        #expect(s.startedAt == t0)
    }

    @Test func countStart_drivesASelfUpdatingClock() {
        let f = focus().paused(at: t0.addingTimeInterval(300)).resumed(at: t0.addingTimeInterval(1000))
        // Running again with 300 s banked: the clock counts from 300 s before the resume.
        #expect(f.countStart == t0.addingTimeInterval(700))
        #expect(f.capDate == t0.addingTimeInterval(700 + 7200))
    }

    @Test func newestRecordWins() {
        let older = ActiveFocusRecord(active: focus(), updatedAt: t0)
        let newer = ActiveFocusRecord(active: nil, updatedAt: t0.addingTimeInterval(5))
        #expect(ActiveFocusRecord.newest(older, newer) == newer)
        #expect(ActiveFocusRecord.newest(newer, older) == newer)
        #expect(ActiveFocusRecord.newest(nil, older) == older)
    }

    @Test func sessionUnion_keepsOnePerID() {
        let a = focus().session(endingAt: t0.addingTimeInterval(60), device: "a")
        var b = a
        b.activeSeconds = 99
        let other = FocusSession(id: "s2", taskID: "t2", title: "x", kind: nil, chapterID: nil, subjectTagID: nil,
                                 startedAt: t0.addingTimeInterval(-60), endedAt: t0, activeSeconds: 60, device: "b")
        let merged = FocusSession.union([a, other], [b])
        #expect(merged.count == 2)
        #expect(merged.first?.id == "s2")
    }

    @Test func formatting() {
        #expect(FocusFormat.clock(1455) == "24:15")
        #expect(FocusFormat.clock(3725) == "1:02:05")
        #expect(FocusFormat.duration(7200) == "2h 00m")
        #expect(FocusFormat.duration(1440) == "24m")
        #expect(FocusDay.key(Date(timeIntervalSince1970: 0), calendar: Calendar(identifier: .gregorian)).count == 10)
    }

    @Test func links() {
        #expect(FocusLink.parse(URL(string: "amgi://focus")!) == .open)
        #expect(FocusLink.parse(URL(string: "amgi://focus/finish")!) == .finish)
        #expect(FocusLink.parse(URL(string: "amgi://focus/marrow-closed")!) == .marrowClosed)
        #expect(FocusLink.parse(URL(string: "amgi://plan")!) == nil)
    }

    @Test func finishLocally_markDoneQueuesBothChapterMarkAndTaskTick() {
        FocusLocalStore.clearAll()
        PlanPendingMarks.clear()
        PlanPendingTasks.clear()
        defer {
            FocusLocalStore.clearAll()
            PlanPendingMarks.clear()
            PlanPendingTasks.clear()
        }

        let end = t0.addingTimeInterval(1200)
        FocusLocalStore.saveRecord(ActiveFocusRecord(active: focus(), updatedAt: t0))
        FocusLocalStore.pendingAsk = "s1"

        let finished = FocusLocalStore.finishLocally(markDone: true, now: end)
        #expect(finished?.id == "s1")
        #expect(FocusLocalStore.loadRecord()?.active == nil)
        #expect(FocusLocalStore.pendingAsk == nil)
        #expect(PlanPendingMarks.load() == [PlanPendingMark(chapterID: "c1", kind: .video, date: end)])
        #expect(PlanPendingTasks.load() == [PlanPendingTaskDone(taskID: "t1", date: end)])
    }

    @Test func finishLocally_customTaskQueuesTaskTickOnly() {
        FocusLocalStore.clearAll()
        PlanPendingMarks.clear()
        PlanPendingTasks.clear()
        defer {
            FocusLocalStore.clearAll()
            PlanPendingMarks.clear()
            PlanPendingTasks.clear()
        }

        let end = t0.addingTimeInterval(900)
        FocusLocalStore.saveRecord(ActiveFocusRecord(active: focus(chapterID: nil, kind: nil), updatedAt: t0))
        _ = FocusLocalStore.finishLocally(markDone: true, now: end)
        #expect(PlanPendingMarks.load().isEmpty)
        #expect(PlanPendingTasks.load() == [PlanPendingTaskDone(taskID: "t1", date: end)])
    }

    #if os(iOS)
    @Test func liveActivityContentState_reportsStoppedAndCappedWhenStale() {
        let running = focus(planned: 1800).activityState(at: t0)
        #expect(!running.isEffectivelyStopped(isStale: false))
        #expect(!running.isCapped(isStale: false))
        #expect(running.capDate == t0.addingTimeInterval(3600))

        // When ActivityKit marks the Live Activity stale at capDate without the app running:
        #expect(running.isEffectivelyStopped(isStale: true))
        #expect(running.isCapped(isStale: true))
        #expect(running.displayedElapsed(isStale: true) == 3600)
        #expect(running.fraction(at: t0, isStale: true) == 1)

        // Manually paused before cap is stopped, not capped, and keeps its paused elapsed time.
        let paused = focus(planned: 1800).paused(at: t0.addingTimeInterval(600)).activityState(at: t0.addingTimeInterval(600))
        #expect(paused.isEffectivelyStopped(isStale: false))
        #expect(!paused.isCapped(isStale: false))
        #expect(paused.displayedElapsed(isStale: false) == 600)
    }

    @Test @MainActor
    func liveActivityIntents_cancelAndRescheduleNotificationsWhenLocalChangeHookIsNil() async throws {
        FocusLocalStore.clearAll()
        PlanPendingMarks.clear()
        PlanPendingTasks.clear()
        let previousHook = FocusHooks.localChange
        FocusHooks.localChange = nil
        let events = Mutex<[FocusTimerNotifications.Event]>([])
        FocusTimerNotifications.setTestObserver { event in
            events.withLock { $0.append(event) }
        }
        defer {
            FocusTimerNotifications.setTestObserver(nil)
            FocusHooks.localChange = previousHook
            FocusLocalStore.clearAll()
            PlanPendingMarks.clear()
            PlanPendingTasks.clear()
        }

        let now = Date()
        let running = ActiveFocus(
            id: "s-live", taskID: "t-live", taskDay: nil, title: "01 Diarrhea",
            subjectName: "Medicine", colorHex: nil, kind: .video,
            chapterID: "c1", subjectTagID: "Medicine", plannedSeconds: 1800, now: now
        )
        FocusLocalStore.saveRecord(ActiveFocusRecord(active: running, updatedAt: now))

        // Pause via intent while FocusHooks.localChange is nil -> cancels pending notifications.
        _ = try await FocusPauseResumeIntent().perform()
        #expect(FocusLocalStore.loadRecord()?.active?.isPaused == true)
        #expect(events.withLock { $0 } == [.scheduled([])])

        // Resume via intent while FocusHooks.localChange is nil -> reschedules timesUp + capped.
        events.withLock { $0.removeAll() }
        _ = try await FocusPauseResumeIntent().perform()
        #expect(FocusLocalStore.loadRecord()?.active?.isPaused == false)
        let resumedEvents = events.withLock { $0 }
        #expect(resumedEvents.count == 1)
        if case .scheduled(let specs) = resumedEvents.first {
            #expect(specs.map(\.id) == [FocusTimerNotifications.timesUpID, FocusTimerNotifications.cappedID])
        } else {
            Issue.record("Expected scheduled notification specs on resume")
        }

        // Mark Watched via intent while FocusHooks.localChange is nil -> cancels pending & delivered, queues marks.
        events.withLock { $0.removeAll() }
        _ = try await FocusMarkWatchedIntent().perform()
        #expect(events.withLock { $0 } == [.scheduled([]), .clearedDelivered])
        #expect(PlanPendingMarks.load().map(\.chapterID) == ["c1"])
        #expect(PlanPendingTasks.load().map(\.taskID) == ["t-live"])
    }
    #endif

    @Test func studyTotals_countsOnlyCompletedNonDeletedTasks() {
        let cal = Calendar(identifier: .gregorian)
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 12))!
        let lastMonth = cal.date(byAdding: .day, value: -20, to: today)!

        let completedChapterTask = PlanTask(id: "t-done-ch", title: "01 Diarrhea — Video", day: today, chapterID: "c1", kind: .video)
        let incompleteChapterTask = PlanTask(id: "t-open-ch", title: "02 Anemia — Video", day: today, chapterID: "c2", kind: .video)
        let completedCustomTask = PlanTask(id: "t-done-custom", title: "Revision", day: lastMonth, completedAt: lastMonth)

        var progress = PlanProgress()
        progress["c1"].set(.video, done: true, at: today)

        let tasks = PlanTaskList(tasks: [completedChapterTask, incompleteChapterTask, completedCustomTask])
        let sessions = [
            FocusSession(id: "s1", taskID: "t-done-ch", startedAt: today, endedAt: today.addingTimeInterval(1800), activeSeconds: 1800),
            FocusSession(id: "s2", taskID: "t-open-ch", startedAt: today, endedAt: today.addingTimeInterval(1200), activeSeconds: 1200),
            FocusSession(id: "s3", taskID: "t-deleted", startedAt: today, endedAt: today.addingTimeInterval(2400), activeSeconds: 2400),
            FocusSession(id: "s4", taskID: "t-done-custom", startedAt: lastMonth, endedAt: lastMonth.addingTimeInterval(3600), activeSeconds: 3600),
        ]

        let totals = FocusStudyTotals.compute(sessions: sessions, tasks: tasks, progress: progress, now: today, calendar: cal)
        #expect(totals.todaySeconds == 1800)
        #expect(totals.weekSeconds == 1800)
        #expect(totals.totalSeconds == 5400)
    }

    @Test func studyTotals_groupsBySubjectSortedDescending() {
        let cal = Calendar(identifier: .gregorian)
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 12))!

        let syllabus = PlanSyllabus(subjects: [
            PlanSubject(id: "sub-med", name: "Medicine", source: .manual, systems: [
                PlanSystem(id: "sys-gi", name: "Gastroenterology", chapters: [
                    PlanChapter(id: "c1", name: "01 Diarrhea"),
                    PlanChapter(id: "c2", name: "02 Anemia"),
                ]),
            ]),
            PlanSubject(id: "sub-path", name: "Pathology", source: .manual, systems: [
                PlanSystem(id: "sys-he", name: "Hematology", chapters: [
                    PlanChapter(id: "c3", name: "03 Leukemia"),
                ]),
            ]),
        ])
        let tags = SubjectTagList(tags: [
            SubjectTag(id: "Medicine", name: "Medicine", colorHex: "#EF5350"),
            SubjectTag(id: "Pathology", name: "Pathology", colorHex: "#9575CD"),
        ])

        let medDone = PlanTask(id: "t-med", title: "01 Diarrhea — Video", day: today, chapterID: "c1", kind: .video)
        let medOpen = PlanTask(id: "t-med-open", title: "02 Anemia — Video", day: today, chapterID: "c2", kind: .video)
        let pathDone = PlanTask(id: "t-path", title: "03 Leukemia — Video", day: today, subjectTagID: "Pathology", chapterID: "c3", kind: .video)

        var progress = PlanProgress()
        progress["c1"].set(.video, done: true, at: today)
        progress["c3"].set(.video, done: true, at: today)

        let tasks = PlanTaskList(tasks: [medDone, medOpen, pathDone])
        let sessions = [
            FocusSession(id: "s1", taskID: "t-med", startedAt: today, endedAt: today.addingTimeInterval(1200), activeSeconds: 1200),
            FocusSession(id: "s2", taskID: "t-med-open", startedAt: today, endedAt: today.addingTimeInterval(5000), activeSeconds: 5000),
            FocusSession(id: "s3", taskID: "t-path", startedAt: today, endedAt: today.addingTimeInterval(2400), activeSeconds: 2400),
        ]

        let totals = FocusStudyTotals.compute(
            sessions: sessions,
            tasks: tasks,
            progress: progress,
            syllabus: syllabus,
            tags: tags,
            now: today,
            calendar: cal
        )
        #expect(totals.totalSeconds == 3600)
        #expect(totals.bySubject.count == 2)
        #expect(totals.bySubject[0].name == "Pathology")
        #expect(totals.bySubject[0].seconds == 2400)
        #expect(totals.bySubject[0].colorHex == "#9575CD")
        #expect(totals.bySubject[1].name == "Medicine")
        #expect(totals.bySubject[1].seconds == 1200)
        #expect(totals.bySubject[1].colorHex == "#EF5350")
    }
}
