//
//  Theme.swift
//  Theme
//
//  Created by Vladimir Gusev on 28.04.2026.
//

import Foundation

/// String-keyed identifier for a theme. Built-in themes ship as
/// `public static let` constants; user-created themes (future) register
/// new IDs through `ThemeRegistry` without touching this file.
public struct ThemeID: Hashable, Codable, Sendable, RawRepresentable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let vivid = ThemeID(rawValue: "vivid")
    public static let muted = ThemeID(rawValue: "muted")
    public static let sepia = ThemeID(rawValue: "sepia")
    public static let minimal = ThemeID(rawValue: "minimal")
    public static let midnightStudy = ThemeID(rawValue: "midnight_study")
    public static let abyssalInk = ThemeID(rawValue: "abyssal_ink")
    public static let nocturneVelvet = ThemeID(rawValue: "nocturne_velvet")
    public static let candlelitStudy = ThemeID(rawValue: "candlelit_study")
    public static let nocturnalCloister = ThemeID(rawValue: "nocturnal_cloister")
    public static let oxbloodFolio = ThemeID(rawValue: "oxblood_folio")
}

public enum Appearance: String, CaseIterable, Sendable {
    case system
    case light
    case dark
}

public enum CardFraming: String, CaseIterable, Sendable, Codable {
    case hairline
    case borderless

    public var displayName: String {
        switch self {
        case .hairline: "Hairline"
        case .borderless: "Borderless"
        }
    }
}
