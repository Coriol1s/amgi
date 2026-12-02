//
//  PlanTasksTests.swift
//  AppCoreTests
//

import Foundation
import Testing
@testable import AppCore

@Suite struct PlanTasksTests {
    private let cal = Calendar.current
    private var today: Date { cal.startOfDay(for: Date()) }

    @Test func quickAdd_readsTrailingDates() {
        let tomorrow = QuickAddParser.parse("Renal 05 QBank tomorrow")
        #expect(tomorrow.title == "Renal 05 QBank")
        #expect(tomorrow.day == cal.date(byAdding: .day, value: 1, to: today))

        let inDays = QuickAddParser.parse("Revise ECG in 3 days")
        #expect(inDays.title == "Revise ECG")
        #expect(inDays.day == cal.date(byAdding: .day, value: 3, to: today))

        let plain = QuickAddParser.parse("Grand test analysis")
        #expect(plain.title == "Grand test analysis")
        #expect(plain.day == nil)
    }

    @Test func undoneTasksRollForwardToToday() {
        let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
        let list = PlanTaskList(tasks: [
            PlanTask(title: "Old", day: yesterday),
            PlanTask(title: "Done old", day: yesterday, completedAt: yesterday),
            PlanTask(title: "Now", day: today),
        ])
        let titles = PlanSchedule.tasks(on: today, in: list, progress: PlanProgress()).map(\.title)
        #expect(Set(titles) == ["Old", "Now"])
        #expect(PlanSchedule.isOverdue(list.tasks[0], progress: PlanProgress()))
    }

    @Test func chapterTaskDoneFollowsProgress() {
        var progress = PlanProgress()
        let task = PlanTask(title: "Video", day: today, chapterID: "c1", kind: .video)
        #expect(!task.isDone(in: progress))
        progress["c1"].set(.video, done: true)
        #expect(task.isDone(in: progress))
    }

    @Test func autoPlan_putsVideoAndQBankOnSameDayAndSkipsPlanned() {
        let chapters = (1...4).map { PlanChapter(id: "c\($0)", name: "0\($0) Ch") }
        let subject = PlanSubject(id: "s", name: "S", source: .manual, systems: [PlanSystem(id: "y", name: "Y", chapters: chapters)])
        let state = PlanState(syllabus: PlanSyllabus(subjects: [subject]))
        let days = (0..<2).compactMap { cal.date(byAdding: .day, value: $0, to: today) }
        let existing = PlanTaskList(tasks: [PlanTask(title: "x", day: today, chapterID: "c1", kind: .video)])

        let tasks = PlanSchedule.autoPlan(state, list: existing, days: days, count: 2)
        #expect(!tasks.contains { $0.chapterID == "c1" && $0.kind == .video })
        let c2 = tasks.filter { $0.chapterID == "c2" }
        #expect(c2.count == 2)
        #expect(Set(c2.map(\.day)).count == 1)
        #expect(Set(tasks.compactMap(\.chapterID)) == ["c1", "c2"])
    }

    @Test func weekdaysRepeatSkipsWeekend() throws {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 12; comps.day = 4 // a Friday
        let friday = try #require(cal.date(from: comps))
        let task = PlanTask(title: "t", day: friday, repeats: .weekdays)
        let next = try #require(task.nextDay())
        #expect(cal.component(.weekday, from: next) == 2)
    }
}
