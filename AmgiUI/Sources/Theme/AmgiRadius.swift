//
//  AmgiRadius.swift
//  Theme
//
//  Created by Vladimir Gusev on 14.07.2026.
//

public import CoreGraphics

/// Central corner-radius tokens for the Minimal design language
/// (R23). Design-language values, shared by every theme — not palette
/// slots. A per-theme override can be added later without breaking
/// theme JSONs.
public enum AmgiRadius {
    /// Small chips, thumbnails, and cover art corners.
    public static let small: CGFloat = 8
    /// Inner tiles, list-card surfaces, insets.
    public static let inset: CGFloat = 10
    /// Hero cards and top-level card chrome.
    public static let hero: CGFloat = 12
    /// Buttons, chips, small glyph tiles.
    public static let control: CGFloat = 10
    /// Floating tab pill.
    public static let pill: CGFloat = 28
    /// Native review-card surface.
    public static let card: CGFloat = 16
}
