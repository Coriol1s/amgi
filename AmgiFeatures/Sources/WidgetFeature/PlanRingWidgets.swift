//
//  PlanRingWidgets.swift
//  WidgetFeature
//
//  Subject Rings (Fitness-style rings for one subject's videos, QBanks and
//  flashcards; long-press the widget to pick the subject) and Plan Progress
//  (the whole syllabus, subject by subject).
//

public import AppCore
import AppIntents
import Foundation
public import SwiftUI
import Theme
public import WidgetKit

// MARK: - Data for the Subject Rings widget
//
// The picker itself (entity, query, intent, provider and the widget) lives in
// the widget extension target, not here: the system only finds a picker's
// code reliably when it is compiled into the extension that owns the widget.

public struct SubjectRingsEntry: TimelineEntry {
    public var date: Date
    public var subject: PlanWidgetSubject?
    public var settings: PlanRingSettings
    /// True before the app has written any subject data.
    public var needsApp: Bool

    public init(date: Date, subject: PlanWidgetSubject?, settings: PlanRingSettings, needsApp: Bool) {
        self.date = date
        self.subject = subject
        self.settings = settings
        self.needsApp = needsApp
    }
}

public struct SubjectRingsChoice: Sendable, Equatable {
    public let id: String
    public let name: String
}

public enum SubjectRingsData {
    public static let kind: String = PlanWidgetKind.rings

    /// The subjects the picker offers: the ones with chapters in the syllabus.
    public static func choices() -> [SubjectRingsChoice] {
        (PlanWidgetSnapshotStore.read()?.subjects ?? [])
            .filter { $0.chapters > 0 }
            .map { SubjectRingsChoice(id: $0.id, name: $0.name) }
    }

    public static var placeholder: SubjectRingsEntry {
        SubjectRingsEntry(date: .now, subject: PlanWidgetSnapshot.placeholder.subjects?.first, settings: PlanRingSettings(), needsApp: false)
    }

    /// The entry for the picked subject (nil: the Settings default, then the first).
    public static func entry(subjectID: String?) -> SubjectRingsEntry {
        let subjects = PlanWidgetSnapshotStore.read()?.subjects
        let settings = PlanRingSettings.load()
        let chosen = subjects?.first { $0.id == subjectID }
            ?? subjects?.first { $0.id == settings.defaultSubjectID }
            ?? subjects?.first { $0.chapters > 0 }
        return SubjectRingsEntry(date: .now, subject: chosen, settings: settings, needsApp: subjects == nil)
    }
}

// MARK: - Numbered Subject Rings widgets
//
// Each shows the subject chosen for it in Settings → Subject Rings, so
// different widgets can show different subjects without the Edit Widget
// picker.

struct SlotRingsProvider: TimelineProvider {
    let slot: Int

    func placeholder(in context: Context) -> SubjectRingsEntry {
        SubjectRingsEntry(date: .now, subject: PlanWidgetSnapshot.placeholder.subjects?.first, settings: PlanRingSettings(), needsApp: false)
    }

    func getSnapshot(in context: Context, completion: @escaping (SubjectRingsEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SubjectRingsEntry>) -> Void) {
        completion(Timeline(entries: [entry()], policy: .after(Date().addingTimeInterval(3600))))
    }

    private func entry() -> SubjectRingsEntry {
        let subjects = PlanWidgetSnapshotStore.read()?.subjects
        let settings = PlanRingSettings.load()
        let wanted = settings.slotSubjects[String(slot)] ?? settings.defaultSubjectID
        let chosen = subjects?.first { $0.id == wanted } ?? subjects?.first { $0.chapters > 0 }
        return SubjectRingsEntry(date: .now, subject: chosen, settings: settings, needsApp: subjects == nil)
    }
}

// Each name and description below is written out in full. WidgetKit crashes the whole extension
// on a name built with \( ), which takes every Vitals widget out of the gallery.
// `scripts/check-widget-names.py` guards this in the build.

@MainActor
private func slotRingsConfiguration(_ slot: Int) -> some WidgetConfiguration {
    StaticConfiguration(kind: "VitalsSubjectRingsSlot\(slot)", provider: SlotRingsProvider(slot: slot)) { entry in
        SubjectRingsView(entry: entry)
    }
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
}

public struct PlanSubjectRingsSlot1Widget: Widget {
    public init() {}
    public var body: some WidgetConfiguration {
        slotRingsConfiguration(1)
            .configurationDisplayName("Subject Rings 1")
            .description("Rings for the subject chosen for widget 1 in Settings, Subject Rings.")
    }
}

public struct PlanSubjectRingsSlot2Widget: Widget {
    public init() {}
    public var body: some WidgetConfiguration {
        slotRingsConfiguration(2)
            .configurationDisplayName("Subject Rings 2")
            .description("Rings for the subject chosen for widget 2 in Settings, Subject Rings.")
    }
}

public struct PlanSubjectRingsSlot3Widget: Widget {
    public init() {}
    public var body: some WidgetConfiguration {
        slotRingsConfiguration(3)
            .configurationDisplayName("Subject Rings 3")
            .description("Rings for the subject chosen for widget 3 in Settings, Subject Rings.")
    }
}

public struct PlanSubjectRingsSlot4Widget: Widget {
    public init() {}
    public var body: some WidgetConfiguration {
        slotRingsConfiguration(4)
            .configurationDisplayName("Subject Rings 4")
            .description("Rings for the subject chosen for widget 4 in Settings, Subject Rings.")
    }
}

public struct PlanRingsWidgets: WidgetBundle {
    public init() {}

    public var body: some Widget {
        PlanSubjectRingsSlot1Widget()
        PlanSubjectRingsSlot2Widget()
        PlanSubjectRingsSlot3Widget()
        PlanSubjectRingsSlot4Widget()
    }
}

public struct SubjectRingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetFamily) private var family
    let entry: SubjectRingsEntry

    public init(entry: SubjectRingsEntry) {
        self.entry = entry
    }

    public var body: some View {
        let palette = ThemeManager.shared.palette(for: colorScheme)
        Group {
            if let subject = entry.subject {
                let rings = entry.settings.rings(for: subject)
                switch family {
                case .systemMedium:
                    HStack(spacing: 14) {
                        ringStack(subject, rings: rings, palette: palette)
                        legend(subject, rings: rings, palette: palette)
                    }
                case .systemLarge:
                    VStack(spacing: 14) {
                        ringStack(subject, rings: rings, palette: palette)
                        legend(subject, rings: rings, palette: palette)
                    }
                default:
                    ringStack(subject, rings: rings, palette: palette)
                }
            } else {
                PlanEmptyNote(text: entry.needsApp ? "Open Vitals once to load your subjects" : "Add a subject in Vitals")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .planWidgetChrome()
    }

    private func ringStack(_ subject: PlanWidgetSubject, rings: [PlanRingValue], palette: Palette) -> some View {
        PlanRingsView(rings: rings, thickness: entry.settings.thickness) {
            VStack(spacing: 1) {
                Text(subject.name)
                    .font(.system(size: family == .systemLarge ? 17 : 13, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                if entry.settings.showPercent {
                    Text(planPercent(overall(rings)))
                        .font(.system(size: family == .systemLarge ? 13 : 10, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                }
            }
        }
    }

    private func overall(_ rings: [PlanRingValue]) -> Double {
        guard !rings.isEmpty else { return 0 }
        return rings.map { min(1, $0.fraction) }.reduce(0, +) / Double(rings.count)
    }

    private func legend(_ subject: PlanWidgetSubject, rings: [PlanRingValue], palette: Palette) -> some View {
        VStack(alignment: .leading, spacing: family == .systemLarge ? 10 : 7) {
            ForEach(rings) { value in
                let color = Color(planHex: value.colorHex) ?? palette.accent
                HStack(spacing: 8) {
                    Image(systemName: value.ring.symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(color)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(value.ring.title.uppercased())
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                        Text(detail(value.ring, subject))
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)
                    Text(planPercent(value.fraction))
                        .amgiFont(.captionBold)
                        .monospacedDigit()
                }
            }
            if !subject.hasCards {
                Text("No flashcards yet")
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detail(_ ring: PlanRingSettings.Ring, _ subject: PlanWidgetSubject) -> String {
        switch ring {
        case .video: return "\(subject.videosDone)/\(subject.chapters)"
        case .qbank: return "\(subject.qbanksDone)/\(subject.resolvedQBankTotal)"
        case .flashcards:
            guard let cards = subject.cards else { return "–" }
            let done = entry.settings.cardMeasure == .seen ? cards.seen : cards.review
            return "\(done.formatted())/\(cards.total.formatted())"
        }
    }
}

// MARK: - Plan Progress

public struct PlanProgressWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: PlanWidgetKind.progress, provider: PlanProvider()) { entry in
            PlanProgressView(entry: entry)
        }
        .configurationDisplayName("Plan Progress")
        .description("Your whole syllabus, overall and subject by subject, with your pace.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct PlanProgressView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetFamily) private var family
    let entry: PlanEntry

    var body: some View {
        let palette = ThemeManager.shared.palette(for: colorScheme)
        let snapshot = entry.snapshot
        let subjects = (snapshot?.subjects ?? []).filter { $0.chapters > 0 }
        Group {
            if let snapshot {
                switch family {
                case .systemSmall:
                    VStack(spacing: 6) {
                        overallRing(snapshot, palette: palette)
                        footer(snapshot, palette: palette)
                    }
                case .systemMedium:
                    HStack(spacing: 16) {
                        VStack(spacing: 6) {
                            overallRing(snapshot, palette: palette)
                            footer(snapshot, palette: palette)
                        }
                        .frame(maxWidth: 120)
                        subjectBars(subjects, limit: 4, palette: palette)
                    }
                default:
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 14) {
                            overallRing(snapshot, palette: palette)
                                .frame(width: 84, height: 84)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("SYLLABUS · \(snapshot.examName.uppercased())")
                                    .amgiFont(.micro)
                                    .foregroundStyle(palette.textSecondary)
                                if let pace = snapshot.pace {
                                    Text(pace.label)
                                        .amgiFont(.bodyEmphasis)
                                        .foregroundStyle(paceColor(pace.status, palette: palette))
                                    if let needed = pace.neededPerDay, pace.status != .done {
                                        Text("Need \(needed.formatted(.number.precision(.fractionLength(1)))) chapters/day · doing \(pace.recentPerDay.formatted(.number.precision(.fractionLength(1))))")
                                            .amgiFont(.micro)
                                            .foregroundStyle(palette.textSecondary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                    }
                                }
                                if let days = snapshot.daysLeft(now: entry.date) {
                                    Text("\(days) days to the exam")
                                        .amgiFont(.micro)
                                        .foregroundStyle(palette.textSecondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        subjectBars(subjects, limit: 9, palette: palette)
                        Spacer(minLength: 0)
                    }
                }
            } else {
                PlanEmptyNote(text: "Open Vitals once to load your plan")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .planWidgetChrome()
    }

    private func overallRing(_ snapshot: PlanWidgetSnapshot, palette: Palette) -> some View {
        let fraction = max(0, min(1, snapshot.syllabusFraction))
        return ZStack {
            Circle().stroke(palette.accent.opacity(0.2), lineWidth: 9)
            Circle()
                .trim(from: 0, to: max(0.001, fraction))
                .stroke(palette.accent, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(planPercent(snapshot.syllabusFraction))
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
        }
        .padding(5)
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Syllabus \(planPercent(snapshot.syllabusFraction)) done")
    }

    private func footer(_ snapshot: PlanWidgetSnapshot, palette: Palette) -> some View {
        VStack(spacing: 0) {
            if let pace = snapshot.pace {
                Text(pace.label)
                    .amgiFont(.captionBold)
                    .foregroundStyle(paceColor(pace.status, palette: palette))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            if let days = snapshot.daysLeft(now: entry.date) {
                Text("\(days) days left")
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textSecondary)
            }
        }
    }

    private func inProgressFirst(_ subjects: [PlanWidgetSubject]) -> [PlanWidgetSubject] {
        func rank(_ s: PlanWidgetSubject) -> Int { s.fraction > 0 && s.fraction < 1 ? 0 : 1 }
        return subjects.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    @ViewBuilder
    private func subjectBars(_ subjects: [PlanWidgetSubject], limit: Int, palette: Palette) -> some View {
        if subjects.isEmpty {
            PlanEmptyNote(text: "Add subjects in Vitals")
        } else {
            // Medium: the subjects in progress first, so the four shown are
            // the ones being worked on.
            let ordered = family == .systemMedium ? inProgressFirst(subjects) : subjects
            VStack(alignment: .leading, spacing: family == .systemLarge ? 7 : 6) {
                ForEach(ordered.prefix(limit)) { subject in
                    let color = subject.colorHex.flatMap(Color.init(planHex:)) ?? palette.accent
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(subject.name)
                                .amgiFont(.captionBold)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(planPercent(subject.fraction))
                                .amgiFont(.micro)
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                        }
                        PlanBar(fraction: subject.fraction, color: color, track: color.opacity(0.18), height: family == .systemLarge ? 6 : 5)
                    }
                }
                if subjects.count > limit {
                    Text("+\(subjects.count - limit) more subjects")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
