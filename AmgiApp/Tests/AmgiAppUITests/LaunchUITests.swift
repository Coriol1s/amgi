//
//  LaunchUITests.swift
//  AmgiAppUITests
//
//  Keeps the UI-test target alive: the app launches and stays running.
//

import XCTest

final class LaunchUITests: XCTestCase {
    @MainActor
    func testAppLaunches() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertEqual(app.state, .runningForeground)
    }
}
