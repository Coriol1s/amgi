//
//  PlannerViews.swift
//  PlanFeature
//
//  Todoist-style planning: Today / Week / Upcoming, task rows with ticks,
//  swipe and long-press to move, quick add with natural dates, and the
//  weekly review.
//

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
    @State var range: PlannerRange = .today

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
            NavigationStack { TaskEditView(model: model, target: target) }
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
            Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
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
            onToggle: { Task { await model.toggleTask(task) } }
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
    let onToggle: () -> Void

    @Environment(\.palette) private var palette

    private var tint: Color {
        if let kind = task.kind {
            switch kind {
            case .video: return palette.accent
            case .qbank: return palette.warning
            case .notes: return palette.info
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
            PlanCheckButton(isOn: isDone, label: task.title, tint: tint, action: onToggle)
                .padding(.leading, -AmgiSpacing.sm)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title)
                    .amgiFont(.body)
                    .strikethrough(isDone)
                    .foregroundStyle(isDone ? palette.textTertiary : palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: AmgiSpacing.sm) {
                    if isOverdue, let day = task.day {
                        Label("From \(day.formatted(.dateTime.weekday(.abbreviated)))", systemImage: "exclamationmark.circle")
                            .foregroundStyle(palette.danger)
                    }
                    if let minutes = task.reminderMinutes {
                        Label(timeText(minutes), systemImage: "bell")
                    }
                    if task.repeats != .never {
                        Label(task.repeats.title, systemImage: "repeat")
                    }
                    if let kind = task.kind {
                        Text(kind.title)
                    }
                }
                .amgiFont(.micro)
                .foregroundStyle(palette.textSecondary)
                .labelStyle(.titleAndIcon)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
    }

    private func timeText(_ minutes: Int) -> String {
        let date = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}

// MARK: - Add / edit

enum TaskEditTarget: Identifiable {
    case new(defaultDay: Date?)
    case edit(PlanTask)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let task): task.id
        }
    }
}

struct TaskEditView: View {
    let model: PlanModel
    let target: TaskEditTarget

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var title = ""
    @State private var hasDay = true
    @State private var day = Date()
    @State private var hasReminder = false
    @State private var reminder = Date()
    @State private var priority = 4
    @State private var repeats: PlanTaskRepeat = .never
    @State private var chapterChoice: ChapterChoice?
    @FocusState private var titleFocused: Bool

    struct ChapterChoice: Hashable {
        var chapterID: String
        var name: String
        var kind: PlanItemKind
    }

    private var isNew: Bool { if case .new = target { true } else { false } }

    var body: some View {
        Form {
            Section {
                TextField("e.g. Renal 05 QBank tomorrow", text: $title, axis: .vertical)
                    .focused($titleFocused)
                    .onChange(of: title) { _, text in
                        guard isNew else { return }
                        let parsed = QuickAddParser.parse(text)
                        if let parsedDay = parsed.day { day = parsedDay; hasDay = true }
                    }
                if isNew, chapterChoice == nil {
                    Menu {
                        if let next = model.nextVideo {
                            Button("Next video: \(next.chapterName)") {
                                chapterChoice = ChapterChoice(chapterID: next.chapterID, name: next.chapterName, kind: .video)
                            }
                        }
                        if let next = PlanMath.next(in: model.state, preferring: .qbank) {
                            Button("Next QBank: \(next.chapterName)") {
                                chapterChoice = ChapterChoice(chapterID: next.chapterID, name: next.chapterName, kind: .qbank)
                            }
                        }
                    } label: {
                        Label("Use the next syllabus item", systemImage: "books.vertical")
                            .frame(minHeight: 44)
                    }
                }
                if let choice = chapterChoice {
                    HStack {
                        Label("\(choice.name) — \(choice.kind.title)", systemImage: "books.vertical")
                        Spacer()
                        Button("Remove", systemImage: "xmark.circle.fill") { chapterChoice = nil }
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                    }
                    Text("Ticking this task marks the chapter's \(choice.kind.title.lowercased()) done, and the other way round.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
            } footer: {
                if isNew {
                    Text("End with today, tomorrow, a weekday, \"in 3 days\" or \"next week\" to set the day.")
                }
            }
            Section("When") {
                Toggle("Planned day", isOn: $hasDay)
                if hasDay {
                    DatePicker("Day", selection: $day, displayedComponents: .date)
                    Toggle("Reminder", isOn: $hasReminder)
                    if hasReminder {
                        DatePicker("Time", selection: $reminder, displayedComponents: .hourAndMinute)
                    }
                    if chapterChoice == nil {
                        Picker("Repeat", selection: $repeats) {
                            ForEach(PlanTaskRepeat.allCases) { Text($0.title).tag($0) }
                        }
                    }
                }
            }
            if chapterChoice == nil {
                Section("Priority") {
                    Picker("Priority", selection: $priority) {
                        Text("P1").tag(1)
                        Text("P2").tag(2)
                        Text("P3").tag(3)
                        Text("None").tag(4)
                    }
                    .pickerStyle(.segmented)
                }
            }
            if case .edit(let task) = target {
                Section {
                    Button("Delete Task", role: .destructive) {
                        Task { await model.deleteTask(task) }
                        dismiss()
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
        .navigationTitle(isNew ? "New Task" : "Edit Task")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "Add" : "Save") { save() }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty && chapterChoice == nil)
            }
        }
        .onAppear(perform: populate)
    }

    private func populate() {
        switch target {
        case .new(let defaultDay):
            hasDay = defaultDay != nil
            day = defaultDay ?? Date()
            titleFocused = true
        case .edit(let task):
            title = task.title
            hasDay = task.day != nil
            day = task.day ?? Date()
            if let minutes = task.reminderMinutes {
                hasReminder = true
                reminder = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
            }
            priority = task.priority
            repeats = task.repeats
            if let id = task.chapterID, let kind = task.kind {
                chapterChoice = ChapterChoice(chapterID: id, name: model.state.syllabus.location(of: id)?.chapter.name ?? task.title, kind: kind)
            }
        }
    }

    private func save() {
        let cal = Calendar.current
        let parsed = isNew ? QuickAddParser.parse(title) : (title: title, day: nil)
        var finalTitle = parsed.title.trimmingCharacters(in: .whitespaces)
        if let choice = chapterChoice, finalTitle.isEmpty {
            finalTitle = "\(choice.name) — \(choice.kind == .video ? "video" : "QBank")"
        }
        let comps = cal.dateComponents([.hour, .minute], from: reminder)
        let minutes = hasDay && hasReminder ? (comps.hour ?? 0) * 60 + (comps.minute ?? 0) : nil
        let plannedDay = hasDay ? cal.startOfDay(for: day) : nil

        switch target {
        case .new:
            let task = PlanTask(
                title: finalTitle,
                day: plannedDay,
                reminderMinutes: minutes,
                priority: chapterChoice == nil ? priority : 4,
                repeats: chapterChoice == nil && hasDay ? repeats : .never,
                chapterID: chapterChoice?.chapterID,
                kind: chapterChoice?.kind
            )
            Task {
                if minutes != nil { _ = await PlanNotifications.requestAuthorization() }
                await model.addTasks([task])
            }
        case .edit(var task):
            task.title = finalTitle
            task.day = plannedDay
            task.reminderMinutes = minutes
            task.priority = priority
            task.repeats = hasDay ? repeats : .never
            task.chapterID = chapterChoice?.chapterID
            task.kind = chapterChoice?.kind
            let edited = task
            Task {
                if minutes != nil { _ = await PlanNotifications.requestAuthorization() }
                await model.editTask(edited)
            }
        }
        dismiss()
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
