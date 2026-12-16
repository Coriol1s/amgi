//
//  RingSettingsView.swift
//  SettingsFeature
//
//  Customises the Subject Rings widget: ring colours, order, which rings
//  show, thickness, what the flashcard ring counts, and the centre label.
//  Saved to the app group, where the widget reads it.
//

import AppCore
import AppShared
import SwiftUI
import Theme
import UIKit
import WidgetKit

struct RingSettingsView: View {
    @Environment(\.palette) private var palette
    @State private var settings = PlanRingSettings.load()
    @State private var previewSubjectID: String?
    @State private var syncingFromRepo = false

    private let subjects: [PlanWidgetSubject] = {
        let stored = (PlanWidgetSnapshotStore.read()?.subjects ?? []).filter { $0.chapters > 0 }
        return stored.isEmpty ? (PlanWidgetSnapshot.placeholder.subjects ?? []) : stored
    }()

    private var previewSubject: PlanWidgetSubject? {
        subjects.first { $0.id == previewSubjectID }
            ?? subjects.first(where: \.hasCards)
            ?? subjects.first
    }

    var body: some View {
        SettingsPage {
            preview
            ringsSection
            subjectSection
            styleSection
            SettingsFootnote("Pick the subject a widget shows by long-pressing it on the Home Screen and choosing Edit Widget. Or add Subject Rings 1 to 4 from the widget gallery and choose each one's subject above. A subject with no flashcards shows no flashcard ring; it appears once the subject has cards.")
            resetSection
        }
        .navigationTitle("Subject Rings")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let synced = await PlanRepository.loadRingSettings()
            if synced != settings {
                syncingFromRepo = true
                settings = synced
                syncingFromRepo = false
            }
        }
        .onChange(of: settings) { _, new in
            new.save()
            WidgetCenter.shared.reloadAllTimelines()
            guard !syncingFromRepo else { return }
            Task {
                await PlanRepository.saveRingSettings(new)
                PlanSyncHook.request(after: .seconds(2))
            }
        }
    }

    // MARK: Preview

    private var preview: some View {
        VStack(spacing: AmgiSpacing.md) {
            if let subject = previewSubject {
                PlanRingsView(rings: settings.rings(for: subject), thickness: settings.thickness) {
                    VStack(spacing: 2) {
                        Text(subject.name)
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.5)
                        if settings.showPercent {
                            let rings = settings.rings(for: subject)
                            let overall = rings.isEmpty ? 0 : rings.map { min(1, $0.fraction) }.reduce(0, +) / Double(rings.count)
                            Text("\(Int((overall * 100).rounded()))%")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    .foregroundStyle(palette.textPrimary)
                }
                .frame(width: 170, height: 170)
                .padding(AmgiSpacing.lg)
                .background(RoundedRectangle(cornerRadius: AmgiRadius.card, style: .continuous).fill(palette.surface))

                if subjects.count > 1 {
                    Picker("Preview subject", selection: Binding(
                        get: { previewSubject?.id ?? "" },
                        set: { previewSubjectID = $0 }
                    )) {
                        ForEach(subjects) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                    .tint(palette.textSecondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, AmgiSpacing.lg)
    }

    // MARK: Rings

    /// The subject whose own colours the pickers edit, when it has them.
    private var colorSubjectID: String? {
        guard let id = previewSubject?.id, settings.hasOwnColors(id) else { return nil }
        return id
    }

    private var ringsSection: some View {
        Group {
            SettingsSectionHeader(title: "Rings, outside to inside")
            SettingsGroup {
                if let subject = previewSubject {
                    SettingsToggleRow(
                        title: "Own colours for \(subject.name)",
                        systemImage: "paintpalette",
                        tone: .accent,
                        isOn: Binding(
                            get: { settings.hasOwnColors(subject.id) },
                            set: { settings.setOwnColors($0, for: subject.id) }
                        )
                    )
                    SettingsSeparator()
                }
                ForEach(Array(settings.order.enumerated()), id: \.element) { index, ring in
                    if index > 0 { SettingsSeparator() }
                    ringRow(ring, index: index)
                }
            }
            SettingsFootnote(colorFootnote)
        }
    }

    private var colorFootnote: String {
        guard let subject = previewSubject else { return "" }
        if colorSubjectID == nil, settings.useTagColors, subject.colorHex != nil {
            return "\(subject.name) takes shades of its tag colour, darkest outside. Turn on own colours to pick them yourself."
        }
        if colorSubjectID != nil {
            return "These colours are for \(subject.name) only. Pick another subject above to colour it, or turn this off to use the shared colours."
        }
        let own = subjects.filter { settings.hasOwnColors($0.id) }.count
        let suffix = own > 0 ? " \(own) subject\(own == 1 ? " has" : "s have") \(own == 1 ? "its" : "their") own." : ""
        return "These colours are shared by every subject without its own.\(suffix)"
    }

    private func ringRow(_ ring: PlanRingSettings.Ring, index: Int) -> some View {
        let shown = !settings.hidden.contains(ring)
        return HStack(spacing: AmgiSpacing.md) {
            Image(systemName: ring.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(planHex: settings.colorHex(for: ring, subjectID: colorSubjectID)) ?? palette.accent)
                .frame(width: 28)
            Text(ring.title)
                .amgiFont(.body)
                .foregroundStyle(shown ? palette.textPrimary : palette.textTertiary)
            Spacer(minLength: AmgiSpacing.sm)
            ColorPicker("\(ring.title) colour", selection: colorBinding(ring), supportsOpacity: false)
                .labelsHidden()
            Button { move(ring, by: -1) } label: { Image(systemName: "chevron.up") }
                .disabled(index == 0)
                .accessibilityLabel("Move \(ring.title) out")
            Button { move(ring, by: 1) } label: { Image(systemName: "chevron.down") }
                .disabled(index == settings.order.count - 1)
                .accessibilityLabel("Move \(ring.title) in")
            Toggle("Show \(ring.title) ring", isOn: Binding(
                get: { !settings.hidden.contains(ring) },
                set: { show in
                    if show { settings.hidden.remove(ring) } else { settings.hidden.insert(ring) }
                }
            ))
            .labelsHidden()
            .tint(palette.positive)
        }
        .buttonStyle(.borderless)
        .tint(palette.textSecondary)
        .padding(.horizontal, AmgiSpacing.lg)
        .padding(.vertical, AmgiSpacing.sm)
        .frame(minHeight: 44)
    }

    private func colorBinding(_ ring: PlanRingSettings.Ring) -> Binding<Color> {
        Binding(
            get: { Color(planHex: settings.colorHex(for: ring, subjectID: colorSubjectID)) ?? .red },
            set: { settings.setColorHex("#" + UIColor($0).amgiHexString(), for: ring, subjectID: colorSubjectID) }
        )
    }

    private func move(_ ring: PlanRingSettings.Ring, by offset: Int) {
        guard let i = settings.order.firstIndex(of: ring) else { return }
        let j = i + offset
        guard settings.order.indices.contains(j) else { return }
        settings.order.swapAt(i, j)
    }

    // MARK: Style

    private var subjectSection: some View {
        Group {
            SettingsSectionHeader(title: "Widget subjects")
            SettingsGroup {
                ForEach(1...PlanRingSettings.slotCount, id: \.self) { slot in
                    if slot > 1 { SettingsSeparator() }
                    SettingsPickerRow(title: "Subject Rings \(slot)", systemImage: "books.vertical", tone: .accent, selection: slotBinding(slot)) {
                        Text("First subject").tag(String?.none)
                        ForEach(subjects) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
            }
        }
    }

    private func slotBinding(_ slot: Int) -> Binding<String?> {
        Binding(
            get: { settings.slotSubjects[String(slot)] },
            set: { settings.slotSubjects[String(slot)] = $0 }
        )
    }

    private var styleSection: some View {
        Group {
            SettingsSectionHeader(title: "Style")
            SettingsGroup {
                SettingsPickerRow(title: "Thickness", systemImage: "circle.circle", tone: .accent, selection: $settings.thickness) {
                    ForEach(PlanRingSettings.Thickness.allCases) { Text($0.title).tag($0) }
                }
                SettingsSeparator()
                SettingsPickerRow(title: "Flashcard ring counts", systemImage: "rectangle.stack", tone: .review, selection: $settings.cardMeasure) {
                    ForEach(PlanRingSettings.CardMeasure.allCases) { Text($0.title).tag($0) }
                }
                SettingsSeparator()
                SettingsToggleRow(title: "Shade rings from the subject colour", systemImage: "paintbrush", tone: .accent, isOn: $settings.useTagColors)
                SettingsSeparator()
                SettingsToggleRow(title: "Show percentage in the centre", systemImage: "percent", tone: .link, isOn: $settings.showPercent)
            }
        }
    }

    private var resetSection: some View {
        Group {
            SettingsSectionHeader(title: "Reset")
            SettingsGroup {
                SettingsButtonRow(title: "Restore default rings", systemImage: "arrow.counterclockwise", tone: .neutral) {
                    settings = PlanRingSettings()
                }
            }
        }
    }
}
