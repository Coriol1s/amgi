//
//  AppFontTests.swift
//  ThemeTests
//
//  Created by Vladimir Gusev on 14.05.2026.
//

import Testing
import SwiftUI
@testable import Theme

@Suite("AppFont")
struct AppFontTests {
    @Test func rawValues() {
        #expect(AppFont.editorial.rawValue == "editorial")
        #expect(AppFont.serif.rawValue == "serif")
        #expect(AppFont.system.rawValue == "system")
    }

    @Test func allCases() {
        #expect(AppFont.allCases == [.editorial, .serif, .system])
    }

    @Test func environmentDefault() {
        #expect(EnvironmentValues().appFont == .editorial)
    }
}
