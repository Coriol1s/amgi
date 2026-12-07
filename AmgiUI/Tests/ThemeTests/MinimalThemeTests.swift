//
//  MinimalThemeTests.swift
//  ThemeTests
//
//  Created by Vladimir Gusev on 14.07.2026.
//

import Testing
import SwiftUI
@testable import Theme

@Suite("Minimal theme")
struct MinimalThemeTests {

    @Test func bundleShipsTenThemes() {
        let ids = Set(ThemeRegistry.shared.allThemes().map(\.id))
        let expected: Set<String> = [
            "midnight_study", "abyssal_ink", "nocturne_velvet",
            "candlelit_study", "nocturnal_cloister", "oxblood_folio",
            "minimal", "muted", "sepia", "vivid",
        ]
        #expect(ids == expected)
    }

    @Test func minimalUsesRingAndMonogram() {
        let light = ThemeRegistry.shared.palette(id: .minimal, scheme: .light)
        #expect(light.elevation == .ring)
        #expect(light.deckGlyph == .monogram)
    }

    @Test func unknownIDFallsBackToMidnightStudy() {
        let fallback = ThemeRegistry.shared.palette(id: ThemeID(rawValue: "nope"), scheme: .light)
        let midnight = ThemeRegistry.shared.palette(id: .midnightStudy, scheme: .light)
        #expect(fallback == midnight)
    }

    @MainActor
    @Test func managerDefaultsToMidnightStudyWhenNothingStored() {
        let suite = UserDefaults(suiteName: "MinimalThemeTests-\(UUID().uuidString)")!
        let manager = ThemeManager(defaults: suite)
        #expect(manager.themeID == .midnightStudy)
        #expect(manager.cardFraming == .hairline)
    }

    @Test func minimalShadowsAreZeroed() {
        let light = ThemeRegistry.shared.palette(id: .minimal, scheme: .light)
        #expect(light.shadows.sm.opacity == 0)
        #expect(light.shadows.md.opacity == 0)
    }
}
