//
//  PlanWidgetDataTests.swift
//  AppCoreTests
//

import Foundation
import SwiftUI
import Testing
@testable import AppCore

@Suite(.serialized)
struct PlanWidgetDataTests {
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
        #expect(settings.subjectColors.isEmpty)
    }

    @Test func ringSettings_subjectColorsOverrideSharedColors() throws {
        let medicine = PlanWidgetSubject(id: "Medicine", name: "Medicine", colorHex: nil, chapters: 10, videosDone: 5, qbanksDone: 2, cards: PlanWidgetCards(total: 100, seen: 40, review: 25))
        let surgery = PlanWidgetSubject(id: "Surgery", name: "Surgery", colorHex: nil, chapters: 10, videosDone: 5, qbanksDone: 2, cards: nil)
        var settings = PlanRingSettings()

        // Own colours start from the shared ones, then diverge.
        settings.setOwnColors(true, for: "Medicine")
        #expect(settings.hasOwnColors("Medicine"))
        #expect(settings.colorHex(for: .video, subjectID: "Medicine") == PlanRingSettings.defaultVideoColor)
        settings.setColorHex("#123456", for: .video, subjectID: "Medicine")
        #expect(settings.rings(for: medicine)[0].colorHex == "#123456")
        #expect(settings.videoColor == PlanRingSettings.defaultVideoColor)

        // A subject without its own colours follows the shared ones.
        settings.setColorHex("#ABCDEF", for: .video, subjectID: "Surgery")
        #expect(!settings.hasOwnColors("Surgery"))
        #expect(settings.rings(for: surgery)[0].colorHex == "#ABCDEF")
        #expect(settings.rings(for: medicine)[0].colorHex == "#123456")

        // Saved and read back by the widget.
        let decoded = try JSONDecoder().decode(PlanRingSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)

        // Turning it off returns the subject to the shared colours.
        settings.setOwnColors(false, for: "Medicine")
        #expect(settings.rings(for: medicine)[0].colorHex == "#ABCDEF")
    }

    @Test func rings_shadeFromTheTagColour() {
        let ortho = PlanWidgetSubject(id: "Ortho", name: "Orthopaedics", colorHex: "#858585", chapters: 10, videosDone: 5, qbanksDone: 2, cards: PlanWidgetCards(total: 100, seen: 40, review: 25))
        var settings = PlanRingSettings()
        // Darkest outside, lightest inside.
        #expect(settings.rings(for: ortho).map(\.colorHex) == ["#585858", "#707070", "#A0A0A0"])

        // Hidden rings leave the remaining ones spread dark to light.
        settings.hidden = [.qbank]
        let two = settings.rings(for: ortho).map(\.colorHex)
        #expect(two.count == 2)
        #expect(two[0] < two[1])

        // Own colours win, and the option can be turned off.
        settings.hidden = []
        settings.setOwnColors(true, for: "Ortho")
        #expect(settings.rings(for: ortho)[0].colorHex == PlanRingSettings.defaultVideoColor)
        settings.setOwnColors(false, for: "Ortho")
        settings.useTagColors = false
        #expect(settings.rings(for: ortho)[0].colorHex == PlanRingSettings.defaultVideoColor)

        // A coloured tag keeps its hue and stays valid at the brightest step.
        let red = PlanWidgetSubject(id: "R", name: "R", colorHex: "#EF5350", chapters: 10, videosDone: 0, qbanksDone: 0, cards: nil)
        settings.useTagColors = true
        let shades = settings.rings(for: red).map(\.colorHex)
        #expect(shades.count == 2)
        #expect(shades.allSatisfy { Color(planHex: $0) != nil })
    }

    @Test func pendingMarksAndTasks_removeOnlySettledItems() {
        PlanPendingMarks.clear()
        PlanPendingTasks.clear()
        defer {
            PlanPendingMarks.clear()
            PlanPendingTasks.clear()
        }

        let d1 = Date(timeIntervalSince1970: 1_800_000_000)
        let d2 = d1.addingTimeInterval(60)
        let m1 = PlanPendingMark(chapterID: "c1", kind: .video, date: d1)
        let m2 = PlanPendingMark(chapterID: "c2", kind: .qbank, date: d2)
        PlanPendingMarks.append(m1)
        PlanPendingMarks.append(m2)
        PlanPendingMarks.remove([m1])
        #expect(PlanPendingMarks.load() == [m2])

        let t1 = PlanPendingTaskDone(taskID: "t1", date: d1)
        let t2 = PlanPendingTaskDone(taskID: "t2", date: d2)
        PlanPendingTasks.append(t1)
        PlanPendingTasks.append(t2)
        PlanPendingTasks.remove([t1])
        #expect(PlanPendingTasks.load() == [t2])
    }

    @Test func snapshotApplyMark_andApplyTaskTick_updateTodayCounts() {
        var snapshot = PlanWidgetSnapshot.placeholder
        snapshot.snapshotDate = today
        snapshot.videosToday = 0
        snapshot.tasks = [
            PlanWidgetTask(id: "t1", title: "01 Diarrhea — Video", day: today, startMinutes: nil, endMinutes: nil, colorHex: nil, subjectName: "Medicine", done: false, chapterID: "c1", kind: .video, priority: 4),
            PlanWidgetTask(id: "t2", title: "Custom note", day: today, startMinutes: nil, endMinutes: nil, colorHex: nil, subjectName: nil, done: false, chapterID: nil, kind: nil, priority: 4),
        ]
        snapshot.applyMark(chapterID: "c1", kind: .video, now: today)
        #expect(snapshot.videosToday == 1)
        #expect(snapshot.tasksDone == 1)
        #expect(snapshot.tasksTotal == 2)

        snapshot.applyTaskTick(taskID: "t2", now: today)
        #expect(snapshot.tasksDone == 2)
    }

    @Test func dueCount_excludesNewByDefault() {
        let original = ReviewPreferences.includeNewInDueToday
        defer { ReviewPreferences.includeNewInDueToday = original }

        ReviewPreferences.includeNewInDueToday = false
        #expect(ReviewPreferences.dueCount(new: 50, learn: 3, review: 12) == 15)

        ReviewPreferences.includeNewInDueToday = true
        #expect(ReviewPreferences.dueCount(new: 50, learn: 3, review: 12) == 65)
    }

    @Test func planSettings_decodesLegacyJSONWithDefaults_andFormatsStudyMinutes() throws {
        let legacyJSON = """
        {
          "examName": "INICET",
          "dailyVideoGoal": 3,
          "dailyQBankGoal": 2,
          "unsuspendOnWatched": true,
          "currentRound": 2,
          "celebrations": false
        }
        """
        let decoded = try JSONDecoder().decode(PlanSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.examName == "INICET")
        #expect(decoded.dailyStudyMinutes == 360)
        #expect(decoded.studyStartMinutes == 8 * 60)
        #expect(decoded.studyEndMinutes == 24 * 60)
        #expect(decoded.trackedSubjectIDs.isEmpty)
        #expect(decoded.trackedSystemIDs.isEmpty)
        #expect(decoded.hiddenSystemIDs.isEmpty)
        #expect(decoded.videoPlaybackSpeed == 1.5)
        #expect(decoded.videoNotesBufferPercent == 25)
        #expect(decoded.videoRoundMinutes == 5)

        #expect(!PlanSettings.formatStudyMinute(1440).contains("next day"))
        #expect(PlanSettings.formatStudyMinute(1560).contains("next day"))
    }
}
