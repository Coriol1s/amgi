//
//  RewardsTests.swift
//  AppCoreTests
//

import Foundation
import Testing
@testable import AppCore

@Suite
struct RewardsTests {
    private func subject(modules: [PlanQBankModule] = []) -> PlanSubject {
        PlanSubject(id: "Medicine", name: "Medicine", source: .manual, systems: [
            PlanSystem(id: "endo", name: "Endocrine", chapters: [PlanChapter(id: "a", name: "A"), PlanChapter(id: "b", name: "B")]),
            PlanSystem(id: "cardio", name: "Cardiology", chapters: [PlanChapter(id: "c", name: "C")]),
        ], qbankModules: modules)
    }

    private func progress(videos: [String], qbanks: [String] = []) -> PlanProgress {
        var p = PlanProgress()
        for id in Set(videos + qbanks) {
            var chapter = ChapterProgress()
            if videos.contains(id) { chapter.set(.video, done: true) }
            if qbanks.contains(id) { chapter.set(.qbank, done: true) }
            p[id] = chapter
        }
        return p
    }

    @Test func finished_picksTheBiggestLevel() {
        let syllabus = PlanSyllabus(subjects: [subject()])
        let none = progress(videos: ["a"])
        let a = progress(videos: ["a"], qbanks: ["a"])
        #expect(RewardMath.finished(chapterID: "a", before: PlanProgress(), after: none, in: syllabus) == nil)
        #expect(RewardMath.finished(chapterID: "a", before: none, after: a, in: syllabus) == .chapter)
        #expect(RewardMath.finished(chapterID: "a", before: a, after: a, in: syllabus) == nil)
        let ab = progress(videos: ["a", "b"], qbanks: ["a", "b"])
        #expect(RewardMath.finished(chapterID: "b", before: a, after: ab, in: syllabus) == .system)
        let all = progress(videos: ["a", "b", "c"], qbanks: ["a", "b", "c"])
        #expect(RewardMath.finished(chapterID: "c", before: ab, after: all, in: syllabus) == .subject)
        // A one-chapter system counts as a chapter.
        let c = progress(videos: ["c"], qbanks: ["c"])
        #expect(RewardMath.finished(chapterID: "c", before: PlanProgress(), after: c, in: syllabus) == .chapter)
    }

    @Test func independentQBanks_videoFinishesTheChapterButNotTheSubject() {
        let withModules = subject(modules: [PlanQBankModule(id: "m", title: "Thyroid")])
        let syllabus = PlanSyllabus(subjects: [withModules])
        #expect(RewardMath.finished(chapterID: "a", before: PlanProgress(), after: progress(videos: ["a"]), in: syllabus) == .chapter)
        var all = progress(videos: ["a", "b", "c"])
        #expect(!RewardMath.isSubjectDone(withModules, progress: all))
        all[qbankModule: "m"] = QBankModuleProgress(completedAt: Date())
        #expect(RewardMath.isSubjectDone(withModules, progress: all))
    }

    @Test func lastChapter_onlyWhenExactlyOneIsLeft() {
        let s = subject()
        #expect(RewardMath.lastChapterID(of: s.systems[0], in: s, progress: PlanProgress()) == nil)
        #expect(RewardMath.lastChapterID(of: s.systems[0], in: s, progress: progress(videos: ["a"], qbanks: ["a"])) == "b")
        #expect(RewardMath.lastChapterID(of: s.systems[1], in: s, progress: PlanProgress()) == nil)
    }

    @Test func payoff_showsThePercentageThatMoved() {
        let before = progress(videos: ["a"])
        let state = PlanState(syllabus: PlanSyllabus(subjects: [subject()]), progress: progress(videos: ["a"], qbanks: ["a"]))
        #expect(RewardMath.payoff(subjectID: "Medicine", before: before, state: state)?.hasPrefix("Medicine ") == true)
        #expect(RewardMath.payoff(subjectID: "Medicine", before: state.progress, state: state) == nil)
    }

    @Test func daysAhead_neverNegative() {
        #expect(RewardMath.daysAhead(PlanPace(remainingChapters: 20, daysToTarget: 12, neededPerDay: 2, recentPerDay: 2, status: .onTrack)) == 2)
        #expect(RewardMath.daysAhead(PlanPace(remainingChapters: 40, daysToTarget: 12, neededPerDay: 4, recentPerDay: 2, status: .behind)) == nil)
    }

    @Test func ledger_paysOncePerDay() {
        var ledger = RewardLedger()
        let day = Date(timeIntervalSince1970: 0)
        let first = ledger.claim("x", on: day)
        let again = ledger.claim("x", on: day)
        let nextDay = ledger.claim("x", on: day.addingTimeInterval(86_400))
        #expect(first && !again && nextDay)
    }

    @Test func settings_decodeOldAndUnknownValues() throws {
        let decoded = try JSONDecoder().decode(RewardSettings.self, from: Data(#"{"strength":"huge","sound":false}"#.utf8))
        #expect(decoded.strength == .strong)
        #expect(!decoded.sound)
        #expect(decoded.finale)
    }

    @Test func trace_staysInBoundsAndEndsAtTheBeat() {
        for total in 1...12 {
            for quarter in 0...(total * 4) {
                let beats = Double(quarter) / 4
                let points = RewardMath.trace(beats: beats, total: total)
                #expect(points.allSatisfy { $0.x >= 0 && $0.x <= 1.000001 && $0.y >= -0.2801 && $0.y <= 1 })
                #expect(zip(points, points.dropFirst()).allSatisfy { $0.x <= $1.x + 1e-9 })
                #expect(abs((points.last?.x ?? 0) - beats / Double(total)) < 1e-9)
            }
        }
    }

    @Test func sounds_areValidWAVs() {
        for sound in [RewardSound.tick(0), .tick(99), .timer, .chapter, .finale] {
            let data = sound.wav(gain: 0.5)
            #expect(data.prefix(4) == Data("RIFF".utf8))
            #expect(data.count > 10_000)
            #expect((data.count - 44) % 2 == 0)
        }
    }
}
