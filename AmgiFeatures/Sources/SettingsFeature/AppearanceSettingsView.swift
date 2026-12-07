//
//  AppearanceSettingsView.swift
//  SettingsFeature
//
//  Created by Vladimir Gusev on 28.04.2026.
//

import SwiftUI
import AppCore
import Theme
import UI
import Sharing

struct AppearanceSettingsView: View {
    @Bindable var manager: ThemeManager
    @Shared(.appStorage(AppearancePreferences.Keys.appFont))
    private var appFontRaw: String = AppFont.editorial.rawValue

    var body: some View {
        SettingsPage {
            SettingsSectionHeader(title: "Theme")
            themePickerRow

            SettingsSectionHeader(title: "Framing")
            SettingsGroup {
                Picker("Card Framing", selection: $manager.cardFraming) {
                    ForEach(CardFraming.allCases, id: \.self) { framing in
                        Text(framing.displayName).tag(framing)
                    }
                }
                .pickerStyle(.segmented)
                .padding(AmgiSpacing.md)
            }
            SettingsFootnote("Hairline adds fine architectural borders around cards; Borderless blends surfaces straight into the canvas.")

            #if os(iOS)
            SettingsSectionHeader(title: "App Icon")
            AppIconPicker()
            #endif

            SettingsSectionHeader(title: "Appearance")
            SettingsGroup {
                Picker("Appearance", selection: $manager.appearance) {
                    Text("System").tag(Appearance.system)
                    Text("Light").tag(Appearance.light)
                    Text("Dark").tag(Appearance.dark)
                }
                .pickerStyle(.segmented)
                .padding(AmgiSpacing.md)
            }

            SettingsSectionHeader(title: "Type")
            SettingsGroup {
                SettingsPickerRow(
                    title: "Font Style",
                    systemImage: "textformat",
                    tone: .accent,
                    selection: Binding($appFontRaw)
                ) {
                    ForEach(AppFont.allCases, id: \.self) { option in
                        Text(option.displayName).tag(option.rawValue)
                    }
                }
            }
            SettingsFootnote("Serif Headings pairs Apple New York serif titles and display numbers with clean sans-serif body text.")

            SettingsSectionHeader(title: "Preview")
            PreviewCard()
                .padding(.horizontal, AmgiSpacing.lg)
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Theme cards draw their own selected/unselected frame, so they sit
    /// directly on the page — nesting them in a `SettingsGroup` would put a
    /// second border around every card.
    @ViewBuilder
    private var themePickerRow: some View {
        let themes = ThemeRegistry.shared.allThemes()
        VStack(spacing: AmgiSpacing.md) {
            ForEach(themes, id: \.id) { data in
                let id = ThemeID(rawValue: data.id)
                ThemeCard(
                    themeID: id,
                    label: data.displayName,
                    subtitle: subtitle(for: data.id),
                    isSelected: manager.themeID == id
                ) {
                    manager.themeID = id
                }
            }
        }
        .padding(.horizontal, AmgiSpacing.lg)
    }

    private func subtitle(for id: String) -> String? {
        switch id {
        case "midnight_study": "Black & midnight blue · Dark Academia"
        case "abyssal_ink": "Deep black & Prussian blue"
        case "nocturne_velvet": "Obsidian ink & tarnished silver"
        case "candlelit_study": "Mahogany, parchment & brass"
        case "nocturnal_cloister": "Oxford pine, stone & gold"
        case "oxblood_folio": "Walnut, burgundy & bronze"
        default: nil
        }
    }
}

private struct ThemeCard: View {
    let themeID: ThemeID
    let label: String
    let subtitle: String?
    let isSelected: Bool
    let onTap: () -> Void

    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.palette) private var palette

    var body: some View {
        let preview = ThemeRegistry.shared.palette(id: themeID, scheme: systemScheme)
        Button(action: onTap) {
            HStack(spacing: AmgiSpacing.md) {
                VStack(spacing: 4) {
                    bar(color: preview.background)
                    bar(color: preview.surface)
                    bar(color: preview.accent)
                }
                .padding(AmgiSpacing.sm)
                .background(preview.surface, in: RoundedRectangle(cornerRadius: AmgiRadius.small))
                .frame(width: 80)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(preview.accent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(AmgiSpacing.md)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: AmgiRadius.inset)
                    .stroke(isSelected ? preview.accent : preview.border, lineWidth: isSelected ? 2 : 1)
            )
        }
        .buttonStyle(.pressScale)
    }
}

private extension ThemeCard {
    func bar(color: Color) -> some View {
        RoundedRectangle(cornerRadius: 3).fill(color).frame(height: 10)
    }
}

private struct PreviewCard: View {
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
            Text("Preview")
                .amgiFont(.cardTitle)
                .foregroundStyle(palette.textPrimary)
            Text("Body text in the active palette.")
                .amgiFont(.body)
                .foregroundStyle(palette.textSecondary)

            HStack(spacing: AmgiSpacing.sm) {
                badge("Positive", color: palette.positive)
                badge("Warning", color: palette.warning)
                badge("Danger", color: palette.danger)
            }

            Button("Primary action") {}
                .buttonStyle(AmgiPrimaryButtonStyle())
        }
        .padding(AmgiSpacing.lg)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: AmgiRadius.inset))
    }
}

private extension PreviewCard {
    func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .amgiFont(.captionBold)
            .foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.15), in: Capsule())
    }
}

#if DEBUG

#Preview("Vivid Light") {
    NavigationStack { AppearanceSettingsView(manager: ThemeManager(defaults: UserDefaults(suiteName: "preview-vivid-light")!)) }
        .environment(\.palette, ThemeRegistry.shared.palette(id: .vivid, scheme: .light))
        .preferredColorScheme(.light)
}

#Preview("Muted Dark") {
    NavigationStack { AppearanceSettingsView(manager: ThemeManager(defaults: UserDefaults(suiteName: "preview-muted-dark")!)) }
        .environment(\.palette, ThemeRegistry.shared.palette(id: .muted, scheme: .dark))
        .preferredColorScheme(.dark)
}
#endif
