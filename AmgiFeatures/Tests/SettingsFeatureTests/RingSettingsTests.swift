//
//  RingSettingsTests.swift
//  SettingsFeatureTests
//

import AppCore
import Testing
@testable import SettingsFeature

@Suite struct RingSettingsTests {
    @MainActor
    @Test func ringSettingsScreenBuildsWithNoWidgetData() {
        // No snapshot in tests: the preview falls back to sample subjects.
        _ = RingSettingsView().body
    }

    @Test func defaultsAreFitnessStyleWithAllRings() {
        let settings = PlanRingSettings()
        #expect(settings.order == [.video, .qbank, .flashcards])
        #expect(settings.hidden.isEmpty)
        #expect(settings.cardMeasure == .seen)
    }
}
