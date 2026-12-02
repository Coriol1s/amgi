//
//  PlanWidgets.swift
//  WidgetFeature
//
//  Exam countdown (home and lock screen) and Up Next (with Watched / QBank
//  buttons that open Vitals and mark the chapter).
//

import AppCore
import AppIntents
import Foundation
public import SwiftUI
import Theme
import WidgetKit

private enum PlanWidgetKind {
    static let countdown = "VitalsCountdownWidget"
    static let upNext = "VitalsUpNextWidget"
}

private struct PlanEntry: TimelineEntry {
    var date: Date
    var snapshot: PlanWidgetSnapshot?
}

private struct PlanProvider: TimelineProvider {
    func placeholder(in context: Context) -> PlanEntry {
        PlanEntry(date: .now, snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (PlanEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : PlanEntry(date: .now, snapshot: PlanWidgetSnapshotStore.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PlanEntry>) -> Void) {
        let now = Date()
        let snapshot = PlanWidgetSnapshotStore.read()
        // One entry now and one at each of the next few midnights, so the
        // day count ticks down without the app running.
        var entries = [PlanEntry(date: now, snapshot: snapshot)]
        var day = Calendar.current.startOfDay(for: now)
        for _ in 0..<7 {
            guard let next = Calendar.current.date(byAdding: .day, value: 1, to: day) else { break }
            entries.append(PlanEntry(date: next, snapshot: snapshot))
            day = next
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

// MARK: - Countdown

public struct PlanCountdownWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: PlanWidgetKind.countdown, provider: PlanProvider()) { entry in
            PlanCountdownView(entry: entry)
        }
        .configurationDisplayName("Exam Countdown")
        .description("Days until your exam, your syllabus progress and streak.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct PlanCountdownView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetFamily) private var family
    let entry: PlanEntry

    var body: some View {
        let palette = ThemeManager.shared.palette(for: colorScheme)
        let snapshot = entry.snapshot
        let days = snapshot?.daysLeft(now: entry.date)
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        Text(days.map { "\($0)" } ?? "–")
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .minimumScaleFactor(0.6)
                        Text("DAYS").font(.system(size: 9, weight: .semibold))
                    }
                }
                .accessibilityLabel("\(days ?? 0) days until \(snapshot?.examName ?? "exam")")
            case .accessoryInline:
                Text(days.map { "\(snapshot?.examName ?? "Exam") in \($0) days" } ?? "Set your exam date")
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Text(days.map { "\(snapshot?.examName ?? "Exam") · \($0) days" } ?? "Set your exam date")
                        .font(.headline)
                    if let next = snapshot?.next {
                        Text("Next: \(next.chapterName)").font(.caption).lineLimit(1)
                    }
                    if let snapshot {
                        Text("\(snapshot.videosToday)/\(snapshot.videoGoal) videos · \(snapshot.cardsDue) cards due")
                            .font(.caption).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default:
                VStack(alignment: .leading, spacing: 4) {
                    Text((snapshot?.examName ?? "Exam").uppercased())
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                    Spacer(minLength: 0)
                    if let days {
                        Text("\(days)")
                            .amgiFont(size: 48, weight: .bold, tracking: -1.5, relativeTo: .largeTitle)
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                        Text(days == 1 ? "day left" : "days left")
                            .amgiFont(.captionBold)
                    } else {
                        Text("Set your exam date in Vitals")
                            .amgiFont(.caption)
                    }
                    Spacer(minLength: 0)
                    if let snapshot {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(palette.border)
                                Capsule().fill(palette.accent)
                                    .frame(width: geo.size.width * max(0, min(1, snapshot.syllabusFraction)))
                            }
                        }
                        .frame(height: 5)
                        Text("Syllabus \(Int((snapshot.syllabusFraction * 100).rounded()))% · \(snapshot.streak)-day streak")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .foregroundStyle(palette.textPrimary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .containerBackground(palette.surface, for: .widget)
        .widgetURL(PlanLink.open)
    }
}

// MARK: - Up next

public struct PlanUpNextWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: PlanWidgetKind.upNext, provider: PlanProvider()) { entry in
            PlanUpNextView(entry: entry)
        }
        .configurationDisplayName("Up Next")
        .description("Your next chapter, with buttons to mark the video or QBank done.")
        .supportedFamilies([.systemMedium])
    }
}

private struct PlanUpNextView: View {
    @Environment(\.colorScheme) private var colorScheme
    let entry: PlanEntry

    var body: some View {
        let palette = ThemeManager.shared.palette(for: colorScheme)
        let snapshot = entry.snapshot
        let heading = snapshot?.next.map { "UP NEXT · " + $0.systemName.uppercased() } ?? "UP NEXT"
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading)
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                    Text(snapshot?.next?.chapterName ?? "Nothing planned")
                        .amgiFont(.bodyEmphasis)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                if let days = snapshot?.daysLeft(now: entry.date) {
                    Text("\(days) days")
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.accent)
                }
            }
            Spacer(minLength: 0)
            if let next = snapshot?.next {
                HStack(spacing: 8) {
                    Button(intent: MarkFromWidgetIntent(chapterID: next.chapterID, kind: .video)) {
                        Label("Watched", systemImage: "checkmark")
                            .amgiFont(.captionBold)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.accent))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    Button(intent: MarkFromWidgetIntent(chapterID: next.chapterID, kind: .qbank)) {
                        Label("QBank", systemImage: "checkmark")
                            .amgiFont(.captionBold)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.warning.opacity(0.15)))
                            .foregroundStyle(palette.warning)
                    }
                    .buttonStyle(.plain)
                }
            }
            if let snapshot {
                Text("Today: \(snapshot.videosToday)/\(snapshot.videoGoal) videos · \(snapshot.qbanksToday)/\(snapshot.qbankGoal) QBanks · \(snapshot.cardsDue) cards due")
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .foregroundStyle(palette.textPrimary)
        .containerBackground(palette.surface, for: .widget)
        .widgetURL(PlanLink.open)
    }
}

// MARK: - Tick from the widget

/// Runs in the widget: records the mark for the app to save, and moves the
/// widget on to the next chapter straight away.
struct MarkFromWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Mark Chapter Done"
    static let isDiscoverable = false

    @Parameter(title: "Chapter") var chapterID: String
    @Parameter(title: "Item") var kindRaw: String

    init() {}

    init(chapterID: String, kind: PlanItemKind) {
        self.chapterID = chapterID
        self.kindRaw = kind.rawValue
    }

    func perform() async throws -> some IntentResult {
        let kind = PlanItemKind(rawValue: kindRaw) ?? .video
        PlanPendingMarks.append(PlanPendingMark(chapterID: chapterID, kind: kind))
        if var snapshot = PlanWidgetSnapshotStore.read() {
            if kind == .video { snapshot.videosToday += 1 } else { snapshot.qbanksToday += 1 }
            if kind == .video || snapshot.next?.chapterID == chapterID {
                let upcoming = (snapshot.upcoming ?? []).filter { $0.chapterID != chapterID }
                snapshot.next = upcoming.first
                snapshot.upcoming = upcoming
            }
            try? PlanWidgetSnapshotStore.write(snapshot)
        }
        return .result()
    }
}

// MARK: - Today's goals (lock screen)

public struct PlanTodayWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: "VitalsTodayWidget", provider: PlanProvider()) { entry in
            PlanTodayView(entry: entry)
        }
        .configurationDisplayName("Today's Goals")
        .description("Videos, QBanks and tasks done today.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .systemSmall])
    }
}

private struct PlanTodayView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetFamily) private var family
    let entry: PlanEntry

    var body: some View {
        let palette = ThemeManager.shared.palette(for: colorScheme)
        let s = entry.snapshot
        // Counts are for the snapshot's day; a new day starts at zero.
        let sameDay = s.map { Calendar.current.isDate($0.snapshotDate, inSameDayAs: entry.date) } ?? false
        let videos = sameDay ? (s?.videosToday ?? 0) : 0
        let qbanks = sameDay ? (s?.qbanksToday ?? 0) : 0
        let fraction = sameDay ? (s?.goalFraction ?? 0) : 0
        Group {
            switch family {
            case .accessoryCircular:
                Gauge(value: fraction) {
                    Image(systemName: "checkmark")
                } currentValueLabel: {
                    Text("\(Int((fraction * 100).rounded()))%")
                }
                .gaugeStyle(.accessoryCircular)
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Text("Today").font(.headline)
                    Text("\(videos)/\(s?.videoGoal ?? 0) videos · \(qbanks)/\(s?.qbankGoal ?? 0) QBanks").font(.caption)
                    if let total = s?.tasksTotal, total > 0, sameDay {
                        Text("\(s?.tasksDone ?? 0)/\(total) tasks").font(.caption)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default:
                VStack(alignment: .leading, spacing: 6) {
                    Text("TODAY").amgiFont(.micro).foregroundStyle(palette.textSecondary)
                    Gauge(value: fraction) { EmptyView() }
                        .gaugeStyle(.accessoryLinearCapacity)
                        .tint(palette.positive)
                    Label("\(videos)/\(s?.videoGoal ?? 0) videos", systemImage: "play.rectangle")
                    Label("\(qbanks)/\(s?.qbankGoal ?? 0) QBanks", systemImage: "list.bullet.clipboard")
                    if let total = s?.tasksTotal, total > 0, sameDay {
                        Label("\(s?.tasksDone ?? 0)/\(total) tasks", systemImage: "checklist")
                    }
                    Spacer(minLength: 0)
                }
                .amgiFont(.caption)
                .foregroundStyle(palette.textPrimary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .containerBackground(palette.surface, for: .widget)
        .widgetURL(PlanLink.open)
    }
}
