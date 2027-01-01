//
//  BodyMapTests.swift
//  AppCoreTests
//

import Foundation
import Testing
@testable import AppCore

@Suite
struct BodyMapTests {
    private let names = [
        "Gastroenterology", "Hematology", "Pulmonology", "Cardiology", "ECG", "Rheumatology",
        "Neurology", "Nephrology", "Acid-Base", "Endocrinology", "Hepatology", "Infectious Diseases",
    ]

    private func medicine(_ name: String = "Medicine") -> PlanSubject {
        PlanSubject(id: "m", name: name, source: .manual, systems: names.map { system in
            PlanSystem(id: system, name: system, chapters: [PlanChapter(id: system + "1", name: "1"), PlanChapter(id: system + "2", name: "2")])
        })
    }

    @Test func everySystemHasItsOwnOrgan() {
        #expect(Set(names.compactMap(BodySystem.match)).count == 12)
        #expect(BodySystem.match("01_Respiratory System") == .pulmonology)
        #expect(BodySystem.match("Haematology") == .hematology)
        #expect(BodySystem.match("Adrenal Disorders") == .endocrinology)
        #expect(BodySystem.match("General") == nil)
    }

    @Test func onlyMedicineGetsAMap() {
        #expect(BodyMap(subject: medicine(), progress: PlanProgress())?.entries.count == 12)
        #expect(BodyMap(subject: medicine("Forensic Medicine"), progress: PlanProgress()) == nil)
        #expect(BodyMap(subject: medicine("Surgery"), progress: PlanProgress()) == nil)
    }

    @Test func progressFillsAnOrgan() throws {
        var progress = PlanProgress()
        for id in ["Cardiology1", "Cardiology2"] {
            progress[id].set(.video, done: true)
            progress[id].set(.qbank, done: true)
        }
        progress["Nephrology1"].set(.video, done: true)
        let map = try #require(BodyMap(subject: medicine(), progress: progress))
        #expect(map.entries[.cardiology]?.isDone == true)
        #expect(map.entries[.nephrology]?.fraction == 0.25)
        #expect(map.systemsDone == 1)
        #expect(!map.isComplete)
        #expect(map.organ(ofSystem: "Cardiology") == .cardiology)
        #expect(map.byNearestToDone.first == .nephrology)
        #expect(map.byNearestToDone.last == .cardiology)
    }
}
