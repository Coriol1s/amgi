//
//  FocusTests.swift
//  AppCoreTests
//

import Foundation
import Testing
@testable import AppCore

@Suite struct FocusTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func focus(planned: TimeInterval = 3600) -> ActiveFocus {
        ActiveFocus(
            id: "s1", taskID: "t1", taskDay: nil, title: "01 Diarrhea",
            subjectName: "Medicine", colorHex: "#EF5350", kind: .video,
            chapterID: "c1", subjectTagID: "Medicine", plannedSeconds: planned, now: t0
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
}
