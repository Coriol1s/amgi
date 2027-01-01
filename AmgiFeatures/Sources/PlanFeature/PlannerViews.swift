//
//  PlannerViews.swift
//  PlanFeature
//
//  Todoist-style planning: Today / Week / Upcoming, task rows with ticks,
//  swipe and long-press to move, quick add with natural dates, and the
//  weekly review.
//

import AnkiKit
import AppCore
import AppShared
import SwiftUI
import Theme
import UI

// MARK: - Planner

enum PlannerRange: String, CaseIterable, Identifiable {
    case today = "Today"
    case week = "Week"
    case upcoming = "Upcoming"
    var id: String { rawValue }
}

struct PlannerView: View {
    let model: PlanModel
    @State var range: PlannerRange = .week
    var onStudyDeck: ((DeckID) -> Void)? = nil

    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var editing: TaskEditTarget?
    @State private var moving: PlanTask?
    @State private var autoPlanMessage: String?

    var body: some View {
        List {
            Section {
                Picker("Range", selection: $range) {
                    ForEach(PlannerRange.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            switch range {
            case .today: todaySections
            case .week: weekSections
            case .upcoming: upcomingSections
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Planner")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editing = .new(defaultDay: range == .today ? Date() : nil)
                } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Add task")
            }
        }
        .sheet(item: $editing) { target in
            NavigationStack { TaskComposerView(model: model, target: target, onStudyDeck: onStudyDeck) }
        }
        .sheet(item: $moving) { task in
            NavigationStack { MoveTaskView(model: model, task: task) }
                .presentationDetents([.medium, .large])
        }
        .alert(autoPlanMessage ?? "", isPresented: Binding(get: { autoPlanMessage != nil }, set: { if !$0 { autoPlanMessage = nil } })) {
            Button("OK", role: .cancel) { autoPlanMessage = nil }
        }
    }

    // MARK: Today

    @ViewBuilder
    private var todaySections: some View {
        let tasks = model.todayTasks
        Section {
            if tasks.isEmpty {
                Text("Nothing planned for today.")
                    .foregroundStyle(palette.textSecondary)
                Button("Plan the next 5 chapters this week") { runAutoPlan(nextWeek: false) }
                    .frame(minHeight: 44)
            }
            ForEach(tasks) { row($0) }
        } header: {
            Text(model.wrapUpDay.formatted(.dateTime.weekday(.wide).day().month(.wide)))
        }
    }

    // MARK: Week

    @ViewBuilder
    private var weekSections: some View {
        let days = PlanSchedule.week(containing: Date())
        let counts = PlanSchedule.plannedVersusDone(days, list: model.tasks, progress: model.state.progress)
        Section {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                HStack {
                    Text("Planned vs done").amgiFont(.bodyEmphasis)
                    Spacer()
                    Text("\(counts.done) of \(counts.planned)")
                        .amgiFont(.caption, .monospacedDigits)
                        .foregroundStyle(palette.textSecondary)
                }
                PlanBar(value: counts.planned > 0 ? Double(counts.done) / Double(counts.planned) : 0, color: palette.positive, height: 8)
                Button {
                    runAutoPlan(nextWeek: false)
                } label: {
                    Label("Auto-plan next 5 chapters", systemImage: "sparkles")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
            .padding(.vertical, AmgiSpacing.xs)
        }
        if Calendar.current.component(.weekday, from: Date()) == 1 {
            weeklyReview
        }
        ForEach(days, id: \.self) { day in
            let dayTasks = model.tasks(on: day)
            Section {
                if dayTasks.isEmpty {
                    Button {
                        editing = .new(defaultDay: day)
                    } label: {
                        Label("Add a task", systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .foregroundStyle(palette.textTertiary)
                    .dropDestination(for: String.self) { ids, _ in drop(ids, on: day) }
                }
                ForEach(dayTasks) { task in
                    row(task)
                        .dropDestination(for: String.self) { ids, _ in drop(ids, on: day) }
                }
            } header: {
                HStack {
                    Text(day.formatted(.dateTime.weekday(.wide).day()))
                    if Calendar.current.isDateInToday(day) {
                        Text("Today").foregroundStyle(palette.accent)
                    }
                    Spacer()
                    if !dayTasks.isEmpty {
                        Text("\(dayTasks.filter { model.isDone($0) }.count)/\(dayTasks.count)")
                            .monospacedDigit()
                    }
                }
            }
        }
    }

    /// Shown on Sundays: how last week went and a one-tap plan for next week.
    private var weeklyReview: some View {
        let cal = Calendar.current
        let lastWeek = PlanSchedule.week(containing: Date())
        let counts = PlanSchedule.plannedVersusDone(lastWeek, list: model.tasks, progress: model.state.progress)
        let start = lastWeek.first ?? Date()
        let finishedChapters = model.state.progress.chapters.values.filter {
            ($0.completedAt ?? .distantPast) >= start
        }.count
        return Section("Weekly review") {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                Text("This week you finished \(finishedChapters) chapter\(finishedChapters == 1 ? "" : "s") and \(counts.done) of \(counts.planned) planned tasks.")
                    .amgiFont(.body)
                if counts.planned > counts.done {
                    Text("\(counts.planned - counts.done) unfinished task\(counts.planned - counts.done == 1 ? "" : "s") will roll over to Monday.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                Button {
                    runAutoPlan(nextWeek: true)
                } label: {
                    Label("Plan next week", systemImage: "calendar.badge.plus")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(cal.component(.weekday, from: Date()) != 1)
            }
            .padding(.vertical, AmgiSpacing.xs)
        }
    }

    // MARK: Upcoming

    @ViewBuilder
    private var upcomingSections: some View {
        let groups = model.upcoming
        if groups.isEmpty {
            Section {
                Text("Nothing planned after today.")
                    .foregroundStyle(palette.textSecondary)
            }
        }
        ForEach(groups) { group in
            Section(group.day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))) {
                ForEach(group.tasks) { row($0) }
            }
        }
    }

    // MARK: Row

    private func row(_ task: PlanTask) -> some View {
        TaskRow(
            task: task,
            isDone: model.isDone(task),
            isOverdue: model.isOverdue(task),
            tagColor: model.color(for: task),
            tagName: model.tag(for: task)?.name,
            onToggle: { Task { await model.toggleTask(task) } },
            onPlay: { Task { await FocusModel.shared.start(task) } },
            isTiming: FocusModel.shared.isActive(task),
            isLast: model.isLastLeft(task)
        )
        .contentShape(Rectangle())
        .onTapGesture { editing = .edit(task) }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task { await model.toggleTask(task) }
            } label: {
                Label(model.isDone(task) ? "Undo" : "Done", systemImage: model.isDone(task) ? "arrow.uturn.backward" : "checkmark")
            }
            .tint(palette.positive)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                Task { await model.deleteTask(task) }
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                moving = task
            } label: {
                Label("Move", systemImage: "calendar")
            }
            .tint(palette.accent)
            Button {
                Task { await model.moveTask(task, to: Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))) }
            } label: {
                Label("Tomorrow", systemImage: "arrow.right")
            }
            .tint(palette.warning)
        }
        .contextMenu {
            Button("Today", systemImage: "sun.max") { Task { await model.moveTask(task, to: Date()) } }
            Button("Tomorrow", systemImage: "arrow.right") {
                Task { await model.moveTask(task, to: Calendar.current.date(byAdding: .day, value: 1, to: Date())) }
            }
            Button("Pick a Day…", systemImage: "calendar") { moving = task }
            Button("Edit…", systemImage: "pencil") { editing = .edit(task) }
            Button("Delete", systemImage: "trash", role: .destructive) { Task { await model.deleteTask(task) } }
        }
        .draggable(task.id)
    }

    /// iPad drag and drop: a task dropped on a day's row moves to that day.
    private func drop(_ ids: [String], on day: Date) -> Bool {
        let moved = model.tasks.tasks.filter { ids.contains($0.id) }
        guard !moved.isEmpty else { return false }
        Task { for task in moved { await model.moveTask(task, to: day) } }
        return true
    }

    private func runAutoPlan(nextWeek: Bool) {
        Task {
            let added = await model.autoPlan(count: 5, nextWeek: nextWeek)
            autoPlanMessage = added == 0
                ? "Everything up next is already planned."
                : "Added \(added) task\(added == 1 ? "" : "s") across the week."
        }
    }
}

// MARK: - Row view

struct TaskRow: View {
    let task: PlanTask
    let isDone: Bool
    let isOverdue: Bool
    var tagColor: Color? = nil
    var tagName: String? = nil
    let onToggle: () -> Void
    /// Starts the task's timer; nil hides the play button.
    var onPlay: (() -> Void)? = nil
    /// Opens Keep-Awake Break Stand for break rows.
    var onOpenBreakStand: (() -> Void)? = nil
    /// The task's timer is the one running.
    var isTiming: Bool = false
    /// The only task left today.
    var isLast: Bool = false

    @Environment(\.palette) private var palette

    private var tint: Color {
        if task.isBreak { return FocusStyle.breakTeal }
        if let tagColor { return tagColor }
        if let kind = task.kind {
            switch kind {
            case .video: return palette.accent
            case .qbank: return palette.warning
            case .notes: return palette.info
            case .flashcards: return palette.cardStateMature
            }
        }
        switch task.priority {
        case 1: return palette.danger
        case 2: return palette.warning
        case 3: return palette.accent
        default: return palette.textTertiary
        }
    }

    var body: some View {
        HStack(spacing: AmgiSpacing.sm) {
            PlanCheckButton(isOn: isDone, label: task.title, tint: tint, rewardKey: task.isBreak ? nil : RewardKey.item(task), action: onToggle)
                .padding(.leading, -AmgiSpacing.sm)
            VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
                HStack(spacing: AmgiSpacing.xs) {
                    if task.isBreak {
                        Image(systemName: "cup.and.saucer.fill")
                            .amgiFont(.caption)
                            .foregroundStyle(FocusStyle.breakTeal)
                    }
                    Text(task.title)
                        .amgiFont(.body)
                        .strikethrough(isDone)
                        .foregroundStyle(isDone ? palette.textTertiary : palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: AmgiSpacing.sm) {
                    if isLast { LastOneLabel(color: tint) }
                    if isOverdue, let day = task.day {
                        Label(day.formatted(.dateTime.day().month(.abbreviated)), systemImage: "exclamationmark.circle")
                            .foregroundStyle(palette.danger)
                    }
                    if let start = task.startMinutes, let end = task.endMinutes {
                        Label("\(timeText(start)) – \(timeText(end))", systemImage: "clock")
                    }
                    if task.isBreak, let dur = task.durationMinutes {
                        Label("\(dur)m break", systemImage: "cup.and.saucer.fill")
                    }
                    if task.repeats != .never {
                        Label(task.repeats.title, systemImage: "repeat")
                    }
                    if let kind = task.kind {
                        Label(kind.title, systemImage: kind.symbol)
                    }
                    if let tagName {
                        Label(tagName, systemImage: "tag.fill")
                            .foregroundStyle(tagColor ?? palette.textSecondary)
                    }
                }
                .amgiFont(.micro)
                .foregroundStyle(palette.textSecondary)
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if task.isBreak {
                if !isDone {
                    Button {
                        (onOpenBreakStand ?? { BreakAlarmCoordinator.shared.openBreakStand(for: task) })()
                    } label: {
                        Image(systemName: "timer")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(FocusStyle.breakTeal)
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open Break Stand")
                }
            } else if isTiming {
                Image(systemName: "waveform.path.ecg")
                    .foregroundStyle(tint)
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("Timer running")
            } else if let onPlay, !isDone {
                PlayCircle(color: tint, size: 30, action: onPlay)
            }
        }
        .frame(minHeight: 44)
        .modifier(LastOneGlow(isLast: isLast, color: tint))
    }

    private func timeText(_ minutes: Int) -> String {
        let date = Calendar.current.date(bySettingHour: (minutes / 60) % 24, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}

// MARK: - Move

struct MoveTaskView: View {
    let model: PlanModel
    let task: PlanTask

    @Environment(\.dismiss) private var dismiss
    @State private var day = Date()

    var body: some View {
        List {
            Section {
                quick("Today", "sun.max", offset: 0)
                quick("Tomorrow", "arrow.right", offset: 1)
                quick("In 2 days", "arrow.right.to.line", offset: 2)
                quick("Next week", "calendar.badge.clock", offset: 7)
                Button {
                    Task { await model.moveTask(task, to: nil) }
                    dismiss()
                } label: {
                    Label("No date", systemImage: "tray").frame(minHeight: 44)
                }
            }
            Section("Pick a day") {
                DatePicker("Day", selection: $day, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                Button("Move to \(day.formatted(.dateTime.weekday(.wide).day().month()))") {
                    Task { await model.moveTask(task, to: day) }
                    dismiss()
                }
                .frame(minHeight: 44)
            }
        }
        .navigationTitle("Move Task")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
        .onAppear { day = task.day ?? Date() }
    }

    private func quick(_ title: String, _ symbol: String, offset: Int) -> some View {
        Button {
            let target = Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: Date()))
            Task { await model.moveTask(task, to: target) }
            dismiss()
        } label: {
            Label(title, systemImage: symbol).frame(minHeight: 44)
        }
    }
}
