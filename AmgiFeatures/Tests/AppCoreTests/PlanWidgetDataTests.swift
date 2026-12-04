//
//  PlanWidgetDataTests.swift
//  AppCoreTests
//

import Foundation
import Testing
@testable import AppCore

@Suite struct PlanWidgetDataTests {
    private let cal = Calendar.current
    private var today: Date { cal.startOfDay(for: Date()) }

    private func task(_ id: String, day: Date?, start: Int? = nil, done: Bool = false) -> PlanWidgetTask {
        PlanWidgetTask(id: id, title: id, day: day, startMinutes: start, endMinutes: start.map { $0 + 30 }, colorHex: nil, subjectName: nil, done: done, chapterID: nil, kind: nil, priority: 4)
    }

    @Test func forDay_includesOverdueAndSortsUndoneByTime() {
        let yesterday = cal.date(byAdding: .day, value: -1, to: today)!
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        let tasks = [
            task("late", day: today, start: 18 * 60),
            task("early", day: today, start: 8 * 60),
            task("done", day: today, start: 6 * 60, done: true),
            task("overdue", day: yesterday, start: 7 * 60),
            task("finishedYesterday", day: yesterday, done: true),
            task("tomorrow", day: tomorrow),
        ]
        #expect(tasks.forDay(today).map(\.id) == ["overdue", "early", "late", "done"])
        // At midnight tomorrow's tasks take over and today's undone ones roll on.
        #expect(tasks.forDay(tomorrow).map(\.id) == ["overdue", "early", "late", "tomorrow"])
    }

    @Test func rings_dropFlashcardRingWithoutCards() {
        let settings = PlanRingSettings()
        let noCards = PlanWidgetSubject(id: "Surgery", name: "Surgery", colorHex: nil, chapters: 10, videosDone: 5, qbanksDone: 2, cards: nil)
        #expect(settings.rings(for: noCards).map(\.ring) == [.video, .qbank])

        let withCards = PlanWidgetSubject(id: "Medicine", name: "Medicine", colorHex: nil, chapters: 10, videosDone: 5, qbanksDone: 2, cards: PlanWidgetCards(total: 100, seen: 40, review: 25))
        let rings = settings.rings(for: withCards)
        #expect(rings.map(\.ring) == [.video, .qbank, .flashcards])
        #expect(rings[0].fraction == 0.5)
        #expect(rings[2].fraction == 0.4)

        var reviewOnly = settings
        reviewOnly.cardMeasure = .review
        reviewOnly.hidden = [.qbank]
        reviewOnly.order = [.flashcards, .video, .qbank]
        let custom = reviewOnly.rings(for: withCards)
        #expect(custom.map(\.ring) == [.flashcards, .video])
        #expect(custom[0].fraction == 0.25)
    }

    @Test func ringSettings_decodeOldOrPartialData() throws {
        let json = #"{"order":["qbank"],"videoColor":"#112233"}"#.data(using: .utf8)!
        let settings = try JSONDecoder().decode(PlanRingSettings.self, from: json)
        #expect(settings.order == [.qbank, .video, .flashcards])
        #expect(settings.videoColor == "#112233")
        #expect(settings.qbankColor == PlanRingSettings.defaultQBankColor)
    }
}
