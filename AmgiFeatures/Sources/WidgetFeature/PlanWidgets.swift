//
//  PlanWidgets.swift
//  WidgetFeature
//
//  Exam countdown (home and lock screen) and Up Next (with Watched / QBank
//  buttons that open Vitals and mark the chapter).
//

import AppCore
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
                    if let url = PlanLink.mark(chapterID: next.chapterID, kind: .video) {
                        Link(destination: url) {
                            Label("Watched", systemImage: "checkmark")
                                .amgiFont(.captionBold)
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.accent))
                                .foregroundStyle(.white)
                        }
                    }
                    if let url = PlanLink.mark(chapterID: next.chapterID, kind: .qbank) {
                        Link(destination: url) {
                            Label("QBank", systemImage: "checkmark")
                                .amgiFont(.captionBold)
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.warning.opacity(0.15)))
                                .foregroundStyle(palette.warning)
                        }
                    }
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
