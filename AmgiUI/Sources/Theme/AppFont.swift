//
//  AppFont.swift
//  Theme
//
//  Created by Vladimir Gusev on 14.05.2026.
//

public import SwiftUI

/// User-selectable typeface preference. Resolved through `\.appFont`
/// environment, consumed by `AmgiFont` so every `.amgiFont(...)` call
/// site picks up the user's choice. Orthogonal to theme and appearance.
public enum AppFont: String, CaseIterable, Sendable, Codable {
    case editorial // New York serif headings + SF Pro body (default)
    case serif     // New York serif everywhere
    case system    // SF Pro everywhere

    public var displayName: String {
        switch self {
        case .editorial: "Serif Headings + Sans"
        case .serif: "All Serif"
        case .system: "System Sans"
        }
    }
}

private struct AppFontKey: EnvironmentKey {
    static let defaultValue: AppFont = .editorial
}

public extension EnvironmentValues {
    var appFont: AppFont {
        get { self[AppFontKey.self] }
        set { self[AppFontKey.self] = newValue }
    }
}
