//
//  ThemeManager.swift
//  Theme
//
//  Created by Vladimir Gusev on 28.04.2026.
//

public import Foundation
public import SwiftUI

/// Main-actor isolated rather than `@unchecked Sendable`: `themeID` and
/// `appearance` are mutable, observable, and reachable from a global
/// singleton, so the old annotation asserted a safety that wasn't there —
/// and suppressed the one check that would have caught a cross-actor write
/// corrupting the observation registrar.
@MainActor
@Observable
public final class ThemeManager {
    public static let shared = ThemeManager()

    public var themeID: ThemeID {
        didSet { defaults.set(themeID.rawValue, forKey: Keys.themeID) }
    }

    public var appearance: Appearance {
        didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) }
    }

    public var cardFraming: CardFraming {
        didSet { defaults.set(cardFraming.rawValue, forKey: Keys.cardFraming) }
    }

    private let defaults: UserDefaults
    private let registry: ThemeRegistry

    public init(defaults: UserDefaults = .amgiAppGroup, registry: ThemeRegistry = .shared) {
        self.defaults = defaults
        self.registry = registry
        let storedRaw = defaults.string(forKey: Keys.themeID)
            ?? defaults.string(forKey: Keys.legacyTheme)
        var resolvedTheme = storedRaw.map(ThemeID.init(rawValue:)) ?? .midnightStudy
        let storedAppearance = defaults.string(forKey: Keys.appearance).flatMap(Appearance.init(rawValue:))
        var resolvedFraming = defaults.string(forKey: Keys.cardFraming).flatMap(CardFraming.init(rawValue:)) ?? .hairline

        // One-time upgrade on the live app group container: move users off the old
        // Minimal/System defaults onto Midnight Study + Hairline + Editorial serif headings.
        if defaults === UserDefaults.amgiAppGroup,
           !defaults.bool(forKey: Keys.midnightStudyMigrationV1) {
            resolvedTheme = .midnightStudy
            defaults.set(resolvedTheme.rawValue, forKey: Keys.themeID)
            if defaults.string(forKey: Keys.cardFraming) == nil {
                resolvedFraming = .hairline
                defaults.set(resolvedFraming.rawValue, forKey: Keys.cardFraming)
            }
            let fontRaw = UserDefaults.standard.string(forKey: "appFont")
            if fontRaw == nil || fontRaw == AppFont.system.rawValue {
                UserDefaults.standard.set(AppFont.editorial.rawValue, forKey: "appFont")
            }
            defaults.set(true, forKey: Keys.midnightStudyMigrationV1)
        }

        self.themeID = resolvedTheme
        self.appearance = storedAppearance ?? .system
        self.cardFraming = resolvedFraming
    }

    public func palette(for systemScheme: ColorScheme) -> Palette {
        let resolved: ColorScheme
        switch appearance {
        case .system: resolved = systemScheme
        case .light: resolved = .light
        case .dark: resolved = .dark
        }
        return registry.palette(id: themeID, scheme: resolved)
    }

    private enum Keys {
        static let themeID = "theme.id"
        static let legacyTheme = "theme.selection"
        static let appearance = "theme.appearance"
        static let cardFraming = "theme.cardFraming"
        static let midnightStudyMigrationV1 = "theme.midnightStudyDefaultAppliedV1"
    }
}
