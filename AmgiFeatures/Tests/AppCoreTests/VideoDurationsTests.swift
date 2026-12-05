//
//  VideoDurationsTests.swift
//  AppCoreTests
//
//  Tests for on-device Marrow lecture duration parsing, OCR layout pairing,
//  text/CSV import, chapter matching across numbering differences, and
//  configurable playback-speed/buffer duration suggestions.
//

import Foundation
import Testing
@testable import AppCore

@Suite struct VideoDurationsTests {
    @Test func parseDurationMinutes_parsesFormatsAndRejectsClockTimes() {
        #expect(LectureDurationExtractor.parseDurationMinutes("5 Min") == 5)
        #expect(LectureDurationExtractor.parseDurationMinutes("40 Min") == 40)
        #expect(LectureDurationExtractor.parseDurationMinutes("4.6 | 54 Min") == 54)
        #expect(LectureDurationExtractor.parseDurationMinutes("1 hr 12 min") == 72)
        #expect(LectureDurationExtractor.parseDurationMinutes("1h 15m") == 75)
        #expect(LectureDurationExtractor.parseDurationMinutes("1.5 hr") == 90)

        // Status bar times, standalone ratings, and zero minutes must not parse as durations.
        #expect(LectureDurationExtractor.parseDurationMinutes("2:12 AM Sun 6 Dec") == nil)
        #expect(LectureDurationExtractor.parseDurationMinutes("4.6") == nil)
        #expect(LectureDurationExtractor.parseDurationMinutes("0 Min") == nil)

        // Colon formats when enabled (e.g. structured text / CSV lists).
        #expect(LectureDurationExtractor.parseDurationMinutes("1:15:00", allowColon: true) == 75)
        #expect(LectureDurationExtractor.parseDurationMinutes("45:00", allowColon: true) == 45)
    }

    @Test func extractEntries_fromMarrowScreenshotLayout() {
        let lines: [LectureOCRLine] = [
            // Status bar & top subject title
            LectureOCRLine(text: "2:12 AM Sun 6 Dec Marrow", minX: 0.01, minY: 0.01, maxX: 0.30, maxY: 0.03),
            LectureOCRLine(text: "Medicine", minX: 0.45, minY: 0.05, maxX: 0.55, maxY: 0.08),
            LectureOCRLine(text: "All Paused Completed Unattempted", minX: 0.20, minY: 0.11, maxX: 0.80, maxY: 0.14),
            LectureOCRLine(text: "14/204 videos watched", minX: 0.20, minY: 0.17, maxX: 0.40, maxY: 0.19),
            LectureOCRLine(text: "Dr. Rakesh S Nair", minX: 0.20, minY: 0.20, maxX: 0.35, maxY: 0.22),
            // System header
            LectureOCRLine(text: "GASTROENTEROLOGY - E8", minX: 0.21, minY: 0.29, maxX: 0.42, maxY: 0.31),
            // Card 1: inline fragments on same rating/duration line
            LectureOCRLine(text: "How to Approach Medicine", minX: 0.29, minY: 0.34, maxX: 0.50, maxY: 0.36),
            LectureOCRLine(text: "4.5", minX: 0.30, minY: 0.37, maxX: 0.33, maxY: 0.39),
            LectureOCRLine(text: "5 Min", minX: 0.35, minY: 0.37, maxX: 0.40, maxY: 0.39),
            // Card 3: single-line title + duration
            LectureOCRLine(text: "Diarrhea", minX: 0.29, minY: 0.59, maxX: 0.38, maxY: 0.61),
            LectureOCRLine(text: "4.6 40 Min", minX: 0.30, minY: 0.63, maxX: 0.40, maxY: 0.65),
            // Card 4: wrapped 2-line title + duration
            LectureOCRLine(text: "Physiology of GIT Absorption and", minX: 0.29, minY: 0.72, maxX: 0.55, maxY: 0.74),
            LectureOCRLine(text: "Selective Malabsorption", minX: 0.29, minY: 0.75, maxX: 0.50, maxY: 0.77),
            LectureOCRLine(text: "4.6 | 54 Min", minX: 0.30, minY: 0.78, maxX: 0.40, maxY: 0.80),
        ]

        let extracted = LectureDurationExtractor.extractEntries(from: lines)
        #expect(extracted.count == 3)
        #expect(extracted[0].title == "How to Approach Medicine")
        #expect(extracted[0].minutes == 5)
        #expect(extracted[0].contextHints == ["Medicine", "Gastroenterology"])

        #expect(extracted[1].title == "Diarrhea")
        #expect(extracted[1].minutes == 40)

        #expect(extracted[2].title == "Physiology of GIT Absorption and Selective Malabsorption")
        #expect(extracted[2].minutes == 54)
    }

    @Test func match_matchesByTitleNotNumber_andAggregatesFrames() {
        let syllabus = PlanSyllabus(subjects: [
            PlanSubject(id: "sub-med", name: "Medicine", source: .tags, systems: [
                PlanSystem(id: "sys-gi", name: "Gastroenterology", chapters: [
                    PlanChapter(id: "ch1", name: "01 Diarrhea"),
                    PlanChapter(id: "ch2", name: "02 Physiology of GIT absorption and selective malabsorption"),
                    PlanChapter(id: "ch3", name: "03 Clinical features and tests for malabsorption"),
                ]),
            ]),
        ])

        // Simulate multiple video frames where Diarrhoea appeared 3 times (twice 40m, once 46m OCR glitch)
        // plus an intro lecture ("How to Approach Medicine") not present in the Anki syllabus.
        let entries = [
            ExtractedLectureEntry(title: "How to Approach Medicine", minutes: 5, contextHints: ["Medicine", "Gastroenterology"]),
            ExtractedLectureEntry(title: "Diarrhoea", minutes: 40, contextHints: ["Medicine", "Gastroenterology"]),
            ExtractedLectureEntry(title: "Diarrhea", minutes: 46, contextHints: ["Medicine", "Gastroenterology"]),
            ExtractedLectureEntry(title: "Diarrhea", minutes: 40, contextHints: ["Medicine", "Gastroenterology"]),
            ExtractedLectureEntry(title: "Physiology of GIT Absorption and Selective Malabsorption", minutes: 54, contextHints: ["Medicine", "Gastroenterology"]),
        ]

        let report = LectureDurationExtractor.match(entries: entries, in: syllabus)
        #expect(report.matched.count == 2)
        #expect(report.matched[0].chapterID == "ch1")
        #expect(report.matched[0].minutes == 40)
        #expect(report.matched[1].chapterID == "ch2")
        #expect(report.matched[1].minutes == 54)

        #expect(report.unmatched.count == 1)
        #expect(report.unmatched[0].title == "How to Approach Medicine")
    }

    @Test func parseTextList_handlesCSVAndDelimitedFormats() {
        let input = """
        Topic, Duration
        Medicine > Gastroenterology
        Diarrhea, 40 min
        Anemia, 25
        Ascites - 1h 10m
        Jaundice (1:05:00)
        """
        let parsed = LectureDurationExtractor.parseTextList(input)
        #expect(parsed.count == 4)
        #expect(parsed[0].title == "Diarrhea")
        #expect(parsed[0].minutes == 40)
        #expect(parsed[0].contextHints == ["Medicine", "Gastroenterology"])
        #expect(parsed[1].title == "Anemia")
        #expect(parsed[1].minutes == 25)
        #expect(parsed[2].title == "Ascites")
        #expect(parsed[2].minutes == 70)
        #expect(parsed[3].title == "Jaundice")
        #expect(parsed[3].minutes == 65)
    }

    @Test func suggestedVideoMinutes_respectsSpeedBufferAndRounding() {
        let defaults = PlanSettings() // 1.5x, +25%, round to 5 min
        #expect(defaults.suggestedVideoMinutes(forRawMinutes: 40) == 35)
        #expect(defaults.suggestedVideoMinutes(forRawMinutes: 54) == 45)

        let relaxed = PlanSettings(videoPlaybackSpeed: 1.0, videoNotesBufferPercent: 25, videoRoundMinutes: 15)
        #expect(relaxed.suggestedVideoMinutes(forRawMinutes: 40) == 60)
        #expect(relaxed.suggestedVideoMinutes(forRawMinutes: 54) == 75)
    }
}
