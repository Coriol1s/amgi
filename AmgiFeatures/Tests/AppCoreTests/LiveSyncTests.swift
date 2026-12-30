//
//  LiveSyncTests.swift
//  AppCoreTests
//

import Foundation
import Testing
@testable import AppCore

/// A stand-in for the relay, with the same rules as relay/src/index.js.
private struct FakeRelay {
    var rows: [String: (item: LiveItem, seq: Int)] = [:]
    var seq = 0

    mutating func sync(since: Int, items: [LiveItem]) -> (seq: Int, items: [LiveItem]) {
        var taken = Set<String>()
        for item in items {
            if let old = rows[item.id]?.item, old.u > item.u || old == item { continue }
            seq += 1
            rows[item.id] = (item, seq)
            taken.insert(item.id)
        }
        let news = rows.values.filter { $0.seq > since && !taken.contains($0.item.id) }.sorted { $0.seq < $1.seq }
        return (seq, news.map(\.item))
    }
}

/// A device: its saved plan, its mirror and the deletions it has to report.
private struct Device {
    var tasks: [String: PlanTask] = [:]
    var progress = PlanProgress()
    var timer: ActiveFocusRecord?
    var sessions: [FocusSession] = []
    var mirror = LiveMirror()
    var deletions: [String: Int] = [:]

    var plan: LivePlan {
        // Through JSON, as the collection stores it: dates lose fractions.
        LivePlan(
            tasks: tasks.values.map { LiveCoding.decode(PlanTask.self, LiveCoding.encode($0))! },
            round: 1,
            progress: LiveCoding.decode(PlanProgress.self, LiveCoding.encode(progress))!,
            timer: timer.map { LiveCoding.decode(ActiveFocusRecord.self, LiveCoding.encode($0))! },
            sessions: sessions,
            sessionDays: Set(sessions.map { FocusDay.key($0.startedAt) })
        )
    }

    mutating func save(_ items: [LiveItem]) {
        for item in items {
            switch LiveKind(id: item.id) {
            case .task(let id): tasks[id] = LiveCoding.decode(PlanTask.self, item.v)
            case .chapter(_, let id): progress.chapters[id] = LiveCoding.decode(ChapterProgress.self, item.v)
            case .qbank(_, let id): progress.qbankModules[id] = LiveCoding.decode(QBankModuleProgress.self, item.v)
            case .timer: timer = LiveCoding.decode(ActiveFocusRecord.self, item.v)
            case .session: if let s = LiveCoding.decode(FocusSession.self, item.v) { sessions = FocusSession.union(sessions, [s]) }
            case .feed, nil: break
            }
        }
    }

    mutating func delete(_ id: String, at date: Date) {
        tasks[id] = nil
        deletions[LiveKind.taskID(id)] = LiveCoding.seconds(date)
    }

    mutating func sync(_ relay: inout FakeRelay, now: Date) {
        save(mirror.takeLocal(plan, deletions: deletions, now: now))
        deletions = [:]
        let out = mirror.outgoing()
        let answer = relay.sync(since: mirror.cursor, items: out)
        save(mirror.takeRemote(answer.items, seq: answer.seq, sent: out))
    }
}

struct LiveSyncTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    private func task(_ id: String, _ title: String = "ECG", at s: TimeInterval = 0.4) -> PlanTask {
        PlanTask(id: id, title: title, day: t0, createdAt: at(s))
    }

    @Test func newestEditWins_onBothDevices() {
        var relay = FakeRelay(), phone = Device(), pad = Device()
        phone.tasks["a"] = task("a")
        phone.sync(&relay, now: at(1))
        pad.sync(&relay, now: at(1))
        #expect(pad.tasks["a"]?.title == "ECG")

        phone.tasks["a"]?.title = "Phone"; phone.tasks["a"]?.updatedAt = at(10)
        pad.tasks["a"]?.title = "Pad"; pad.tasks["a"]?.updatedAt = at(20)
        pad.sync(&relay, now: at(21))
        phone.sync(&relay, now: at(22))
        pad.sync(&relay, now: at(23))
        #expect(phone.tasks["a"]?.title == "Pad")
        #expect(pad.tasks["a"]?.title == "Pad")
    }

    @Test func separateEditsAreBothKept() {
        var relay = FakeRelay(), phone = Device(), pad = Device()
        phone.tasks["a"] = task("a"); pad.tasks["b"] = task("b")
        phone.sync(&relay, now: at(1)); pad.sync(&relay, now: at(1)); phone.sync(&relay, now: at(2))
        #expect(Set(phone.tasks.keys) == ["a", "b"])
        #expect(Set(pad.tasks.keys) == ["a", "b"])
    }

    @Test func deletionReachesTheOtherDevice_andStays() {
        var relay = FakeRelay(), phone = Device(), pad = Device()
        phone.tasks["a"] = task("a")
        phone.sync(&relay, now: at(1)); pad.sync(&relay, now: at(1))
        let stale = pad.tasks["a"]
        phone.delete("a", at: at(5))
        phone.sync(&relay, now: at(6)); pad.sync(&relay, now: at(6))
        #expect(pad.tasks.isEmpty)
        // An older plan arriving through AnkiWeb must not bring it back.
        pad.tasks["a"] = stale
        pad.sync(&relay, now: at(8)); phone.sync(&relay, now: at(9))
        #expect(pad.tasks.isEmpty)
        #expect(phone.tasks.isEmpty)
    }

    @Test func deletedInTheSecondItWasMade_staysDeleted() {
        var relay = FakeRelay(), phone = Device(), pad = Device()
        phone.tasks["a"] = task("a", at: 0.1)
        phone.sync(&relay, now: at(0.2)); pad.sync(&relay, now: at(0.3))
        phone.delete("a", at: at(0.5))
        phone.sync(&relay, now: at(0.6)); pad.sync(&relay, now: at(0.7)); phone.sync(&relay, now: at(0.8))
        #expect(pad.tasks.isEmpty && phone.tasks.isEmpty)
    }

    @Test func olderPlanFromAnkiWeb_losesNothing() {
        var relay = FakeRelay(), phone = Device()
        phone.tasks["a"] = task("a")
        phone.sync(&relay, now: at(1))
        let old = phone.tasks
        phone.tasks["a"]?.title = "New"; phone.tasks["a"]?.updatedAt = at(10)
        phone.tasks["b"] = task("b", at: 10)
        phone.sync(&relay, now: at(11))
        phone.tasks = old
        phone.sync(&relay, now: at(12))
        #expect(phone.tasks["a"]?.title == "New")
        #expect(phone.tasks["b"] != nil)
    }

    @Test func editWithoutANewTime_isStillSent_andSettles() {
        var relay = FakeRelay(), phone = Device(), pad = Device()
        phone.tasks["a"] = task("a")
        phone.sync(&relay, now: at(1)); pad.sync(&relay, now: at(1))
        phone.tasks["a"]?.reminderMinutes = 600
        phone.sync(&relay, now: at(5)); pad.sync(&relay, now: at(6))
        #expect(pad.tasks["a"]?.reminderMinutes == 600)
        let settled = relay.seq
        for i in 0..<4 { phone.sync(&relay, now: at(7 + Double(i))); pad.sync(&relay, now: at(7 + Double(i))) }
        #expect(relay.seq == settled)
        #expect(phone.mirror.dirty.isEmpty && pad.mirror.dirty.isEmpty)
    }

    @Test func offlineChangesGoOutLater() {
        var relay = FakeRelay(), phone = Device(), pad = Device()
        phone.tasks["a"] = task("a")
        _ = phone.mirror.takeLocal(phone.plan, deletions: [:], now: at(1))
        #expect(phone.mirror.dirty == ["task/a"])
        phone.sync(&relay, now: at(500)); pad.sync(&relay, now: at(501))
        #expect(pad.tasks["a"] != nil)
    }

    @Test func changeMadeWhileSending_isSentNext() {
        var mirror = LiveMirror()
        mirror.set(LiveItem(task("a", "One"))!)
        let sent = mirror.outgoing()
        mirror.set(LiveItem(task("a", "Two", at: 9))!)
        _ = mirror.takeRemote([], seq: 1, sent: sent)
        #expect(mirror.dirty == ["task/a"])
    }

    @Test func chapterMarkAndUnmark() {
        var relay = FakeRelay(), phone = Device(), pad = Device()
        let id = "Medicine/Cardio/05 Heart failure"
        var p = ChapterProgress(updatedAt: at(1)); p.set(.video, done: true, at: at(1))
        phone.progress[id] = p
        phone.sync(&relay, now: at(2)); pad.sync(&relay, now: at(2))
        #expect(pad.progress[id].isDone(.video))
        pad.progress.chapters[id] = nil
        pad.deletions[LiveKind.chapterID(id, round: 1)] = LiveCoding.seconds(at(4))
        pad.sync(&relay, now: at(5)); phone.sync(&relay, now: at(5))
        #expect(!phone.progress[id].isDone(.video))
        p.set(.video, done: true, at: at(9))
        phone.progress[id] = p
        phone.sync(&relay, now: at(9)); pad.sync(&relay, now: at(10))
        #expect(pad.progress[id].isDone(.video))
    }

    @Test func timerStartPauseFinish() {
        var relay = FakeRelay(), phone = Device(), pad = Device()
        let focus = ActiveFocus(id: "s1", taskID: "a", taskDay: nil, title: "ECG", subjectName: nil, colorHex: nil, kind: .video, chapterID: nil, subjectTagID: nil, plannedSeconds: 3600, now: at(0))
        phone.timer = ActiveFocusRecord(active: focus, updatedAt: at(0))
        phone.sync(&relay, now: at(1)); pad.sync(&relay, now: at(1))
        #expect(pad.timer?.active?.elapsed(at: at(60)) == 60)
        pad.timer = ActiveFocusRecord(active: focus.paused(at: at(100)), updatedAt: at(100))
        pad.sync(&relay, now: at(100)); phone.sync(&relay, now: at(101))
        #expect(phone.timer?.active?.isPaused == true)
        phone.sessions = [focus.session(endingAt: at(200), device: "phone")]
        phone.timer = ActiveFocusRecord(active: nil, updatedAt: at(200))
        phone.sync(&relay, now: at(200)); pad.sync(&relay, now: at(201))
        #expect(pad.timer != nil && pad.timer?.active == nil)
        #expect(pad.sessions.count == 1)
    }

    @Test func deletionIsWrittenAsNull() throws {
        let data = try JSONEncoder().encode(LiveItem(id: "task/a", u: 1, v: nil))
        #expect(String(decoding: data, as: UTF8.self).contains("\"v\":null"))
        #expect(try JSONDecoder().decode(LiveItem.self, from: data).v == nil)
    }

    @Test func feedIgnoresWhenItWasMade_andFindsTheBreak() {
        var rest = task("r", "Tea"); rest.isBreak = true; rest.durationMinutes = 15; rest.breakStartedAt = at(0)
        let list = PlanTaskList(tasks: [task("a"), rest])
        var plan = PlanWidgetSnapshot(examName: "NEET PG", examDate: nil, syllabusFraction: 0, streak: 0, next: nil, videosToday: 0, qbanksToday: 0, videoGoal: 2, qbankGoal: 1, cardsDue: 5, snapshotDate: at(0))
        let a = LiveFeed(plan: plan, tasks: list, now: at(60))
        #expect(a.breakTitle == "Tea" && a.breakEndsAt == at(900))
        plan.snapshotDate = at(50)
        #expect(LiveFeed(plan: plan, tasks: list, now: at(61)).matches(a))
        plan.cardsDue = 6
        #expect(!LiveFeed(plan: plan, tasks: list, now: at(61)).matches(a))
    }
}
