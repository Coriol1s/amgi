//
//  PlanTaskWidgets.swift
//  WidgetFeature
//
//  Today's Tasks (a checklist you can tick from the home screen) and Today
//  Timeline (the Calendar tab's day view, blocks in each subject's colour).
//

import AppCore
import AppIntents
import Foundation
public import SwiftUI
import Theme
import WidgetKit

// MARK: - Today's Tasks

public struct PlanTasksWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: PlanWidgetKind.tasks, provider: PlanProvider()) { entry in
            PlanTasksView(entry: entry)
        }
        .configurationDisplayName("Today's Tasks")
        .description("Today's tasks from your calendar. Tap the circle to tick one off.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct PlanTasksView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetFamily) private var family
    let entry: PlanEntry

    private var limit: Int {
        switch family {
        case .systemSmall: 3
        case .systemMedium: 4
        default: 10
        }
    }

    var body: some View {
        let palette = ThemeManager.shared.palette(for: colorScheme)
        let tasks = entry.snapshot?.tasks?.forDay(entry.date) ?? []
        let done = tasks.filter(\.done).count
        // Undone first, so the shown rows are the ones left to do.
        let shown = Array(tasks.prefix(limit))
        VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(family == .systemSmall ? "TODAY" : "TODAY'S TASKS")
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textSecondary)
                Spacer(minLength: 4)
                if !tasks.isEmpty {
                    Text("\(done)/\(tasks.count)")
                        .amgiFont(.captionBold)
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(done)))
                        .foregroundStyle(done == tasks.count ? palette.positive : palette.textSecondary)
                }
            }
            if family == .systemLarge, !tasks.isEmpty {
                PlanBar(fraction: Double(done) / Double(tasks.count), color: palette.positive, track: palette.border)
            }
            if entry.snapshot?.tasks == nil {
                PlanEmptyNote(text: "Open Vitals once to load your tasks")
            } else if tasks.isEmpty {
                PlanEmptyNote(text: "Nothing planned today")
            } else if done == tasks.count, family == .systemSmall {
                VStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(palette.positive)
                    Text("All done").amgiFont(.captionBold)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForEach(shown) { task in
                    TaskRow(
                        task: task,
                        now: entry.date,
                        showTime: family != .systemSmall,
                        isLast: tasks.count > 1 && tasks.count - done == 1 && !task.done
                    )
                }
                if tasks.count > shown.count {
                    Text("+\(tasks.count - shown.count) more")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .planWidgetChrome(url: PlanLink.calendar)
    }
}

/// A task with a tick button in its subject's colour.
struct TaskRow: View {
    @Environment(\.palette) private var palette
    let task: PlanWidgetTask
    let now: Date
    var showTime: Bool
    /// The only task left today.
    var isLast = false

    var body: some View {
        let color = task.colorHex.flatMap(Color.init(planHex:)) ?? palette.accent
        let overdue = task.isOverdue(on: now)
        HStack(spacing: 8) {
            Button(intent: TickTaskFromWidgetIntent(taskID: task.id)) {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(color)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(task.done)
            .accessibilityLabel(task.done ? "\(task.title), done" : "Tick \(task.title)")
            VStack(alignment: .leading, spacing: 0) {
                Text(task.title)
                    .amgiFont(.caption)
                    .strikethrough(task.done)
                    .foregroundStyle(task.done ? palette.textTertiary : palette.textPrimary)
                    .lineLimit(1)
                if showTime, let subtitle = subtitle(overdue: overdue) {
                    Text(subtitle)
                        .amgiFont(.micro)
                        .foregroundStyle(overdue ? palette.danger : palette.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .background {
            if isLast {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(color.opacity(0.18))
                    .padding(.horizontal, -5)
                    .padding(.vertical, -3)
            }
        }
    }

    private func subtitle(overdue: Bool) -> String? {
        var parts: [String] = []
        if isLast { parts.append("Last one") }
        if overdue { parts.append("Overdue") }
        if let start = task.startMinutes {
            parts.append(timeRange(start: start, end: task.endMinutes))
        }
        if let subject = task.subjectName { parts.append(subject) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

func clockText(_ minutes: Int) -> String {
    let m = ((minutes % (24 * 60)) + 24 * 60) % (24 * 60)
    var c = DateComponents()
    c.hour = m / 60
    c.minute = m % 60
    let date = Calendar.current.date(from: c) ?? Date()
    return date.formatted(date: .omitted, time: .shortened)
}

func timeRange(start: Int, end: Int?) -> String {
    guard let end else { return clockText(start) }
    return "\(clockText(start))–\(clockText(end))"
}

/// Runs in the widget: queues the tick for the app to save and shows it
/// straight away.
struct TickTaskFromWidgetIntent: AppIntent {
    static let title: LocalizedStringResource = "Tick Task"
    static let isDiscoverable = false

    @Parameter(title: "Task") var taskID: String

    init() {}

    init(taskID: String) {
        self.taskID = taskID
    }

    func perform() async throws -> some IntentResult {
        guard var snapshot = PlanWidgetSnapshotStore.read(),
              let task = snapshot.tasks?.first(where: { $0.id == taskID }),
              !task.done
        else { return .result() }
        if let chapterID = task.chapterID, let kind = task.kind {
            // Syllabus task: done means the chapter's item is done.
            PlanPendingMarks.append(PlanPendingMark(chapterID: chapterID, kind: kind))
            snapshot.applyMark(chapterID: chapterID, kind: kind)
        } else {
            PlanPendingTasks.append(PlanPendingTaskDone(taskID: taskID))
            snapshot.applyTaskTick(taskID: taskID)
        }
        try? PlanWidgetSnapshotStore.write(snapshot)
        // Rewarded when Vitals is next opened.
        PendingRewards.append(PendingReward(
            title: task.title,
            taskID: taskID,
            chapterID: task.chapterID,
            kind: task.kind,
            subjectName: task.subjectName,
            colorHex: task.colorHex
        ))
        return .result()
    }
}

// MARK: - Today Timeline

public struct PlanTimelineWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        StaticConfiguration(kind: PlanWidgetKind.timeline, provider: PlanProvider()) { entry in
            PlanTimelineView(entry: entry)
        }
        .configurationDisplayName("Today Timeline")
        .description("Today's calendar, with time blocks in each subject's colour.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct PlanTimelineView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetFamily) private var family
    let entry: PlanEntry

    var body: some View {
        let palette = ThemeManager.shared.palette(for: colorScheme)
        let all = entry.snapshot?.tasks?.forDay(entry.date) ?? []
        // Overdue tasks keep yesterday's time; they belong in the list, not
        // on today's grid.
        let timed = all.filter { $0.isTimed && !$0.isOverdue(on: entry.date) }
        let untimed = all.count - timed.count
        let nowMinutes = minutes(of: entry.date)
        let window = TimelineWindow.make(tasks: timed, now: nowMinutes, large: family == .systemLarge)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.date.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)).uppercased())
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textSecondary)
                Spacer(minLength: 4)
                if let next = timed.first(where: { !$0.done && ($0.endMinutes ?? 0) > nowMinutes }) {
                    Text(next.startMinutes.map { $0 <= nowMinutes ? "Now: \(next.title)" : "Next \(clockText($0))" } ?? "")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.accent)
                        .lineLimit(1)
                }
            }
            if entry.snapshot?.tasks == nil {
                PlanEmptyNote(text: "Open Vitals once to load your calendar")
            } else {
                TimelineGrid(tasks: timed, window: window, now: nowMinutes)
                if untimed > 0 {
                    Text("+\(untimed) without a time")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .planWidgetChrome(url: PlanLink.calendar)
    }

    private func minutes(of date: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
}

/// The hours a timeline widget shows, in minutes after midnight.
struct TimelineWindow: Equatable {
    var start: Int
    var end: Int

    var span: Int { max(60, end - start) }

    /// Medium: three hours from the current hour. Large: from the earlier of
    /// now and the first task to the later of now and the last task, at
    /// least six hours, whole hours, within the day.
    static func make(tasks: [PlanWidgetTask], now: Int, large: Bool) -> TimelineWindow {
        let nowHour = (now / 60) * 60
        guard large else {
            let start = max(0, min(nowHour, 21 * 60))
            return TimelineWindow(start: start, end: start + 3 * 60)
        }
        let first = tasks.compactMap(\.startMinutes).min() ?? nowHour
        let last = tasks.compactMap(\.endMinutes).max() ?? (nowHour + 60)
        var start = (min(first, nowHour) / 60) * 60
        var end = ((max(last, now + 30) + 59) / 60) * 60
        if end - start < 6 * 60 {
            end = start + 6 * 60
        }
        if end > 24 * 60 {
            start = max(0, start - (end - 24 * 60))
            end = 24 * 60
        }
        return TimelineWindow(start: start, end: end)
    }
}

private struct TimelineGrid: View {
    @Environment(\.palette) private var palette
    let tasks: [PlanWidgetTask]
    let window: TimelineWindow
    let now: Int

    private let labelWidth: CGFloat = 34

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            let width = geo.size.width - labelWidth
            let perMinute = height / CGFloat(window.span)
            let hours = stride(from: window.start, through: window.end, by: 60).map { $0 }
            let labelEvery = window.span > 10 * 60 ? 2 : 1
            ZStack(alignment: .topLeading) {
                ForEach(Array(hours.enumerated()), id: \.element) { index, hour in
                    let y = CGFloat(hour - window.start) * perMinute
                    if index % labelEvery == 0, hour < window.end {
                        Text(hourLabel(hour))
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(palette.textTertiary)
                            .frame(width: labelWidth - 4, alignment: .trailing)
                            .offset(y: y - 5)
                    }
                    Rectangle()
                        .fill(palette.separator)
                        .frame(width: width, height: 0.5)
                        .offset(x: labelWidth, y: y)
                }
                ForEach(TimelineLayout.slots(tasks, minimumMinutes: Int((13 / perMinute).rounded(.up)))) { slot in
                    let top = CGFloat(max(slot.start, window.start) - window.start) * perMinute
                    let bottom = CGFloat(min(slot.end, window.end) - window.start) * perMinute
                    if bottom > top {
                        let columnWidth = width / CGFloat(slot.columns)
                        TimelineBlockView(task: slot.task, compact: bottom - top < 26)
                            .frame(width: max(0, columnWidth - 2), height: max(12, bottom - top - 1))
                            .offset(x: labelWidth + CGFloat(slot.column) * columnWidth, y: top)
                    }
                }
                if now >= window.start, now <= window.end {
                    let y = CGFloat(now - window.start) * perMinute
                    HStack(spacing: 0) {
                        Circle().fill(palette.danger).frame(width: 7, height: 7)
                        Rectangle().fill(palette.danger).frame(height: 1.5)
                    }
                    .frame(width: width + 4)
                    .offset(x: labelWidth - 4, y: y - 3.5)
                }
            }
        }
        .clipped()
    }

    private func hourLabel(_ minutes: Int) -> String {
        var c = DateComponents()
        c.hour = (minutes / 60) % 24
        let date = Calendar.current.date(from: c) ?? Date()
        return date.formatted(.dateTime.hour())
    }
}

private struct TimelineBlockView: View {
    @Environment(\.palette) private var palette
    let task: PlanWidgetTask
    let compact: Bool

    var body: some View {
        let color = task.colorHex.flatMap(Color.init(planHex:)) ?? palette.accent
        HStack(spacing: 0) {
            Rectangle().fill(color).frame(width: 3)
            VStack(alignment: .leading, spacing: 0) {
                Text(task.title)
                    .font(.system(size: compact ? 9 : 11, weight: .semibold))
                    .strikethrough(task.done)
                    .lineLimit(compact ? 1 : 2)
                if !compact, let start = task.startMinutes {
                    Text(timeRange(start: start, end: task.endMinutes))
                        .font(.system(size: 9))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, compact ? 0 : 2)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(color.opacity(task.done ? 0.12 : 0.25))
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .opacity(task.done ? 0.6 : 1)
    }
}

/// Places overlapping tasks side by side, as the Calendar tab does.
enum TimelineLayout {
    struct Slot: Identifiable {
        var task: PlanWidgetTask
        var start: Int
        var end: Int
        /// Where the block stops being drawn, which can be past `end`.
        var drawEnd: Int
        var column: Int
        var columns: Int

        var id: String { task.id }
    }

    /// `minimumMinutes` is how much time the shortest drawn block covers, so
    /// a block drawn taller than its time still gets its own column.
    static func slots(_ tasks: [PlanWidgetTask], minimumMinutes: Int = 0) -> [Slot] {
        let timed = tasks.compactMap { task -> Slot? in
            guard let start = task.startMinutes else { return nil }
            let end = max(start + 5, task.endMinutes ?? start + 30)
            return Slot(task: task, start: start, end: end, drawEnd: max(end, start + minimumMinutes), column: 0, columns: 1)
        }
        .sorted { ($0.start, -$0.drawEnd) < ($1.start, -$1.drawEnd) }

        var result: [Slot] = []
        var cluster: [Slot] = []
        var clusterEnd = Int.min
        func close() {
            let columns = (cluster.map(\.column).max() ?? 0) + 1
            result.append(contentsOf: cluster.map { var s = $0; s.columns = columns; return s })
            cluster = []
        }
        for var slot in timed {
            if !cluster.isEmpty, slot.start >= clusterEnd {
                close()
                clusterEnd = Int.min
            }
            var column = 0
            while cluster.contains(where: { $0.column == column && $0.drawEnd > slot.start }) { column += 1 }
            slot.column = column
            cluster.append(slot)
            clusterEnd = max(clusterEnd, slot.drawEnd)
        }
        if !cluster.isEmpty { close() }
        return result
    }
}
