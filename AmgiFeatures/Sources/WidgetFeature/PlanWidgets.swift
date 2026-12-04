//
//  PlanWidgets.swift
//  WidgetFeature
//
//  Exam countdown, Up Next (with Watched / QBank buttons that mark the
//  chapter) and Today's Goals, each in small, medium and large, plus the
//  timeline provider and pieces every Vitals widget shares.
//

import AppCore
import AppIntents
import Foundation
public import SwiftUI
import Theme
import WidgetKit

enum PlanWidgetKind {
    static let countdown = "VitalsCountdownWidget"
    static let upNext = "VitalsUpNextWidget"
    static let today = "VitalsTodayWidget"
    static let tasks = "VitalsTasksWidget"
    static let timeline = "VitalsTimelineWidget"
    static let rings = "VitalsSubjectRingsWidget"
    static let progress = "VitalsPlanProgressWidget"
}

struct PlanEntry: TimelineEntry {
    var date: Date
    var snapshot: PlanWidgetSnapshot?
}

/// One entry every 15 minutes for the next day, so the timeline's "now"
/// line moves, tasks turn overdue and the day turns over at midnight without
/// the app running.
struct PlanProvider: TimelineProvider {
    func placeholder(in context: Context) -> PlanEntry {
        PlanEntry(date: .now, snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (PlanEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : PlanEntry(date: .now, snapshot: PlanWidgetSnapshotStore.read() ?? .placeholder))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PlanEntry>) -> Void) {
        let snapshot = PlanWidgetSnapshotStore.read()
        completion(Timeline(entries: Self.entryDates(from: Date()).map { PlanEntry(date: $0, snapshot: snapshot) }, policy: .atEnd))
    }

    static func entryDates(from now: Date, calendar: Calendar = .current) -> [Date] {
        var dates = [now]
        let minute = calendar.component(.minute, from: now)
        let base = calendar.date(bySettingHour: calendar.component(.hour, from: now), minute: 0, second: 0, of: now) ?? now
        var next = calendar.date(byAdding: .minute, value: (minute / 15 + 1) * 15, to: base) ?? now
        let end = now.addingTimeInterval(24 * 60 * 60)
        while next <= end {
            dates.append(next)
            next = next.addingTimeInterval(15 * 60)
        }
        return dates
    }
}

// MARK: - Shared pieces

extension PlanWidgetSnapshot {
    /// Counts belong to the snapshot's day; a new day starts at zero.
    func isSameDay(as date: Date) -> Bool {
        Calendar.current.isDate(snapshotDate, inSameDayAs: date)
    }
}

struct PlanBar: View {
    let fraction: Double
    let color: Color
    let track: Color
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(color)
                    .frame(width: geo.size.width * max(0, min(1, fraction)))
            }
        }
        .frame(height: height)
    }
}

struct PlanEmptyNote: View {
    @Environment(\.palette) private var palette
    let text: String

    var body: some View {
        Text(text)
            .amgiFont(.caption)
            .foregroundStyle(palette.textSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The widget's background, palette and tap target.
struct PlanWidgetChrome: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var url: URL? = PlanLink.open

    func body(content: Content) -> some View {
        let palette = ThemeManager.shared.palette(for: colorScheme)
        content
            .foregroundStyle(palette.textPrimary)
            .environment(\.palette, palette)
            .containerBackground(palette.surface, for: .widget)
            .widgetURL(url)
    }
}

extension View {
    func planWidgetChrome(url: URL? = PlanLink.open) -> some View {
        modifier(PlanWidgetChrome(url: url))
    }
}

func planPercent(_ fraction: Double) -> String {
    "\(Int((max(0, min(1, fraction)) * 100).rounded()))%"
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
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct PlanCountdownView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetFamily) private var family
    let entry: PlanEntry

    var body: some View {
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
            case .systemMedium:
                HStack(spacing: 16) {
                    hero(snapshot: snapshot, days: days)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    details(snapshot: snapshot, rows: 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .planWidgetChrome()
            case .systemLarge:
                VStack(alignment: .leading, spacing: 14) {
                    hero(snapshot: snapshot, days: days)
                    details(snapshot: snapshot, rows: 5)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .planWidgetChrome()
            default:
                hero(snapshot: snapshot, days: days)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .planWidgetChrome()
            }
        }
        .modifier(AccessoryChrome(isAccessory: family.isAccessory))
    }

    private func hero(snapshot: PlanWidgetSnapshot?, days: Int?) -> some View {
        let palette = ThemeManager.shared.palette(for: colorScheme)
        return VStack(alignment: .leading, spacing: 4) {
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
                PlanBar(fraction: snapshot.syllabusFraction, color: palette.accent, track: palette.border)
                Text("Syllabus \(planPercent(snapshot.syllabusFraction)) · \(snapshot.streak)-day streak")
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    @ViewBuilder
    private func details(snapshot: PlanWidgetSnapshot?, rows: Int) -> some View {
        let palette = ThemeManager.shared.palette(for: colorScheme)
        if let snapshot {
            let sameDay = snapshot.isSameDay(as: entry.date)
            VStack(alignment: .leading, spacing: 8) {
                if let pace = snapshot.pace {
                    Label(pace.label, systemImage: "gauge.with.dots.needle.50percent")
                        .amgiFont(.captionBold)
                        .foregroundStyle(paceColor(pace.status, palette: palette))
                }
                Label("\(sameDay ? snapshot.videosToday : 0)/\(snapshot.videoGoal) videos today", systemImage: "play.rectangle")
                Label("\(sameDay ? snapshot.qbanksToday : 0)/\(snapshot.qbankGoal) QBanks today", systemImage: "list.bullet.clipboard")
                Label("\(snapshot.cardsDue) cards due", systemImage: "rectangle.stack")
                let upcoming = Array((snapshot.upcoming ?? snapshot.next.map { [$0] } ?? []).prefix(rows))
                if !upcoming.isEmpty, rows > 2 {
                    Divider().padding(.vertical, 2)
                    Text("UP NEXT").amgiFont(.micro).foregroundStyle(palette.textSecondary)
                    ForEach(upcoming, id: \.chapterID) { item in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.chapterName).amgiFont(.captionBold).lineLimit(1)
                            Text("\(item.subjectName) · \(item.systemName)")
                                .amgiFont(.micro)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .amgiFont(.caption)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }
}

func paceColor(_ status: PlanWidgetPace.Status, palette: Palette) -> Color {
    switch status {
    case .onTrack, .done: palette.positive
    case .slightlyBehind: palette.warning
    case .behind: palette.danger
    case .noTarget: palette.textSecondary
    }
}

extension WidgetFamily {
    var isAccessory: Bool {
        switch self {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline: true
        default: false
        }
    }
}

/// Lock-screen widgets get a plain background; the home-screen ones set
/// their own through `planWidgetChrome`.
private struct AccessoryChrome: ViewModifier {
    let isAccessory: Bool

    func body(content: Content) -> some View {
        if isAccessory {
            content
                .containerBackground(.clear, for: .widget)
                .widgetURL(PlanLink.open)
        } else {
            content
        }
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
        .description("Your next chapters, with buttons to mark the video or QBank done.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct PlanUpNextView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetFamily) private var family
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
                        .lineLimit(family == .systemSmall ? 3 : 2)
                        .minimumScaleFactor(0.85)
                }
                Spacer(minLength: 4)
                if family != .systemSmall, let days = snapshot?.daysLeft(now: entry.date) {
                    Text("\(days) days")
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.accent)
                }
            }
            Spacer(minLength: 0)
            if let next = snapshot?.next {
                if family == .systemSmall {
                    markButton(chapterID: next.chapterID, kind: .video, title: "Watched", filled: true, palette: palette)
                } else {
                    HStack(spacing: 8) {
                        markButton(chapterID: next.chapterID, kind: .video, title: "Watched", filled: true, palette: palette)
                        markButton(chapterID: next.chapterID, kind: .qbank, title: "QBank", filled: false, palette: palette)
                    }
                }
            }
            if family == .systemLarge, let snapshot {
                let later = Array((snapshot.upcoming ?? []).filter { $0.chapterID != snapshot.next?.chapterID }.prefix(3))
                if !later.isEmpty {
                    Divider()
                    Text("THEN").amgiFont(.micro).foregroundStyle(palette.textSecondary)
                    ForEach(later, id: \.chapterID) { item in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(item.chapterName).amgiFont(.captionBold).lineLimit(1)
                                Text("\(item.subjectName) · \(item.systemName)")
                                    .amgiFont(.micro)
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Button(intent: MarkFromWidgetIntent(chapterID: item.chapterID, kind: .video)) {
                                Image(systemName: "checkmark.circle")
                                    .font(.title3)
                                    .foregroundStyle(palette.accent)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Mark \(item.chapterName) watched")
                        }
                    }
                }
            }
            if family != .systemSmall, let snapshot {
                let sameDay = snapshot.isSameDay(as: entry.date)
                Text("Today: \(sameDay ? snapshot.videosToday : 0)/\(snapshot.videoGoal) videos · \(sameDay ? snapshot.qbanksToday : 0)/\(snapshot.qbankGoal) QBanks · \(snapshot.cardsDue) cards due")
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .planWidgetChrome()
    }

    private func markButton(chapterID: String, kind: PlanItemKind, title: String, filled: Bool, palette: Palette) -> some View {
        Button(intent: MarkFromWidgetIntent(chapterID: chapterID, kind: kind)) {
            Label(title, systemImage: "checkmark")
                .amgiFont(.captionBold)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(filled ? palette.accent : palette.warning.opacity(0.15)))
                .foregroundStyle(filled ? Color.white : palette.warning)
        }
        .buttonStyle(.plain)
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
            snapshot.applyMark(chapterID: chapterID, kind: kind)
            try? PlanWidgetSnapshotStore.write(snapshot)
        }
        return .result()
    }
}

extension PlanWidgetSnapshot {
    /// What the app will do with a pending mark, done to the snapshot now so
    /// every widget shows it at once.
    mutating func applyMark(chapterID: String, kind: PlanItemKind, now: Date = Date()) {
        if !isSameDay(as: now) {
            videosToday = 0
            qbanksToday = 0
            snapshotDate = now
        }
        if kind == .video { videosToday += 1 } else if kind == .qbank { qbanksToday += 1 }
        if kind == .video || next?.chapterID == chapterID {
            let remaining = (upcoming ?? []).filter { $0.chapterID != chapterID }
            next = remaining.first
            upcoming = remaining
        }
        // A QBank mark also marks the video, as the app does.
        let kinds: Set<PlanItemKind> = kind == .qbank ? [.qbank, .video] : [kind]
        if var list = tasks {
            for i in list.indices {
                guard list[i].chapterID == chapterID, let k = list[i].kind, kinds.contains(k) else { continue }
                list[i].done = true
            }
            tasks = list
            let today = list.forDay(now)
            tasksDone = today.filter(\.done).count
            tasksTotal = today.count
        }
    }
}

// MARK: - Today's goals

public struct PlanTodayWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: PlanWidgetKind.today, provider: PlanProvider()) { entry in
            PlanTodayView(entry: entry)
        }
        .configurationDisplayName("Today's Goals")
        .description("Videos, QBanks and tasks done today.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
    }
}

private struct PlanTodayView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetFamily) private var family
    let entry: PlanEntry

    var body: some View {
        let palette = ThemeManager.shared.palette(for: colorScheme)
        let s = entry.snapshot
        let sameDay = s?.isSameDay(as: entry.date) ?? false
        let videos = sameDay ? (s?.videosToday ?? 0) : 0
        let qbanks = sameDay ? (s?.qbanksToday ?? 0) : 0
        let fraction = sameDay ? (s?.goalFraction ?? 0) : 0
        let todayTasks = s?.tasks?.forDay(entry.date) ?? []
        let tasksDone = todayTasks.filter(\.done).count
        Group {
            switch family {
            case .accessoryCircular:
                Gauge(value: fraction) {
                    Image(systemName: "checkmark")
                } currentValueLabel: {
                    Text(planPercent(fraction))
                }
                .gaugeStyle(.accessoryCircular)
                .containerBackground(.clear, for: .widget)
                .widgetURL(PlanLink.open)
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Text("Today").font(.headline)
                    Text("\(videos)/\(s?.videoGoal ?? 0) videos · \(qbanks)/\(s?.qbankGoal ?? 0) QBanks").font(.caption)
                    if !todayTasks.isEmpty {
                        Text("\(tasksDone)/\(todayTasks.count) tasks").font(.caption)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .containerBackground(.clear, for: .widget)
                .widgetURL(PlanLink.open)
            case .systemMedium, .systemLarge:
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("TODAY").amgiFont(.micro).foregroundStyle(palette.textSecondary)
                        Spacer()
                        Text(planPercent(fraction)).amgiFont(.captionBold).foregroundStyle(palette.positive)
                    }
                    PlanBar(fraction: fraction, color: palette.positive, track: palette.border, height: 6)
                    HStack(alignment: .top, spacing: 8) {
                        stat("\(videos)/\(s?.videoGoal ?? 0)", "Videos", "play.rectangle", palette)
                        stat("\(qbanks)/\(s?.qbankGoal ?? 0)", "QBanks", "list.bullet.clipboard", palette)
                        stat("\(tasksDone)/\(todayTasks.count)", "Tasks", "checklist", palette)
                        stat("\(s?.cardsDue ?? 0)", "Cards due", "rectangle.stack", palette)
                    }
                    if family == .systemLarge {
                        Divider()
                        if todayTasks.isEmpty {
                            PlanEmptyNote(text: "No tasks planned for today")
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(todayTasks.prefix(7)) { task in
                                    TaskRow(task: task, now: entry.date, showTime: true)
                                }
                                if todayTasks.count > 7 {
                                    Text("+\(todayTasks.count - 7) more")
                                        .amgiFont(.micro)
                                        .foregroundStyle(palette.textSecondary)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .planWidgetChrome()
            default:
                VStack(alignment: .leading, spacing: 6) {
                    Text("TODAY").amgiFont(.micro).foregroundStyle(palette.textSecondary)
                    PlanBar(fraction: fraction, color: palette.positive, track: palette.border)
                    Label("\(videos)/\(s?.videoGoal ?? 0) videos", systemImage: "play.rectangle")
                    Label("\(qbanks)/\(s?.qbankGoal ?? 0) QBanks", systemImage: "list.bullet.clipboard")
                    if !todayTasks.isEmpty {
                        Label("\(tasksDone)/\(todayTasks.count) tasks", systemImage: "checklist")
                    }
                    Spacer(minLength: 0)
                }
                .amgiFont(.caption)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .planWidgetChrome()
            }
        }
    }

    private func stat(_ value: String, _ label: String, _ symbol: String, _ palette: Palette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(systemName: symbol)
                .amgiFont(.caption)
                .foregroundStyle(palette.textSecondary)
            Text(value)
                .amgiFont(size: 20, weight: .bold, relativeTo: .title3)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .amgiFont(.micro)
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
