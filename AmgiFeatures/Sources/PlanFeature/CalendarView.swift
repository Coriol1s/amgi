//
//  CalendarView.swift
//  PlanFeature
//
//  The Calendar tab, after Todoist's Upcoming view: a week strip, then the
//  chosen day as an hour-by-hour timeline. Timed tasks are blocks from start
//  to end in their subject's colour; untimed ones sit above the hours, and
//  overdue ones above those. The + button adds a task; tapping a task or an
//  empty hour opens the editor.
//

package import AnkiKit
import AppCore
import AppShared
import Dependencies
package import SwiftUI
import Theme
import UI

package struct CalendarView: View {
    let refreshID: UUID
    let onStudyDeck: (DeckID) -> Void

    package init(refreshID: UUID, onStudyDeck: @escaping (DeckID) -> Void) {
        self.refreshID = refreshID
        self.onStudyDeck = onStudyDeck
    }

    @Dependency(\.collectionStore) private var store
    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @State private var model = PlanModel.shared
    @State private var focus = FocusModel.shared
    @State private var selected = Calendar.current.startOfDay(for: Date())
    @State private var editing: TaskEditTarget?
    @State private var showWeek = false
    @State private var showMonth = false
    @State private var showPlanner = false
    @State private var showTags = false
    @State private var showPlanDay = false
    @State private var overdueOpen = true
    @State private var missedOpen = false
    @State private var message: String?
    @AppStorage("vitals.calendar.timeline") private var showTimeline = true
    @AppStorage("vitals.calendar.dynamicFlow") private var dynamicFlow = true
    @State private var dragState: TimelineDragState?
    @AppStorage("vitals.calendar.zoom") private var zoom: Double = 1
    @State private var pinchBase: Double?
    @State private var pinchZoom: Double?
    @State private var quickActionTask: PlanTask?

    /// Points per hour; pinch the timeline to zoom.
    private var hourHeight: CGFloat {
        let clamped = min(max(CGFloat(pinchZoom ?? zoom), Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        return Self.baseHourHeight * clamped
    }

    private struct TimelineDragState: Equatable {
        enum Mode: Equatable { case move, resize }
        let mode: Mode
        let taskID: String
        let originalStart: Int
        let originalDuration: Int
        var rawSnappedValue: Int
        var currentStart: Int
        var currentDuration: Int
        var previewChanges: [String: PlanSchedule.CalendarTimeChange]
    }

    private var dragSnapTrigger: String? {
        guard let dragState else { return nil }
        return "\(dragState.taskID)|\(dragState.currentStart)|\(dragState.currentDuration)"
    }

    static let baseHourHeight: CGFloat = 120
    static let zoomRange: ClosedRange<CGFloat> = 0.8...3
    /// How long a block is held before it lifts to move or resize. Shorter
    /// touches and swipes fall through to scrolling and the day swipe.
    static let holdSeconds: Double = 0.45
    /// A finger that moves further than this before the hold ends is scrolling.
    static let holdSlop: CGFloat = 18
    static let gutter: CGFloat = 56
    /// Shortest a planned block, or a block of studying, is drawn.
    static let plannedMinimumHeight: CGFloat = 24
    /// The week pager reaches this far either side of the current week.
    static let weekRange = -26...78

    package var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if showTimeline {
                timeline
            } else {
                agenda
            }
        }
        .background(palette.background)
        .overlay(alignment: .bottomTrailing) { addButton }
        .navigationTitle("Calendar")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task(id: LoadKey(generation: store.generation, refresh: refreshID)) {
            await model.loadIfNeeded(key: "\(store.generation)|\(refreshID)")
        }
        .task(id: selected) { await focus.loadSessions(on: selected) }
        .sensoryFeedback(.impact(weight: .medium), trigger: dragState != nil) { _, active in active }
        .sensoryFeedback(.selection, trigger: dragSnapTrigger) { old, new in old != nil && new != nil }
        .onChange(of: selected) { dragState = nil }
        .onDisappear { dragState = nil }
        .confirmationDialog(
            quickActionTask?.title ?? "",
            isPresented: Binding(get: { quickActionTask != nil }, set: { if !$0 { quickActionTask = nil } }),
            titleVisibility: .visible,
            presenting: quickActionTask
        ) { task in
            if !focus.isActive(task) {
                Button("Start timer") { Task { await focus.start(task) } }
            }
            Button("Mark done") { Task { await model.toggleTask(task) } }
            Button("Edit") { editing = .edit(task) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $editing) { target in
            NavigationStack {
                TaskComposerView(model: model, target: target, onStudyDeck: onStudyDeck)
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showPlanDay) {
            NavigationStack {
                PlanDaySheet(
                    model: model,
                    initialTarget: Calendar.current.isDateInTomorrow(selected) ? .tomorrow : .today
                )
            }
        }
        .sheet(isPresented: $showMonth) { monthPicker }
        .sheet(isPresented: $showWeek) {
            NavigationStack {
                WeekOverviewView(
                    model: model,
                    days: Self.stripDays(offset: 0),
                    selected: selected,
                    onSelect: { day in
                        select(day)
                        showWeek = false
                    },
                    onClose: { showWeek = false }
                )
            }
            .presentationDetents([.large])
        }
        .navigationDestination(isPresented: $showPlanner) { PlannerView(model: model, onStudyDeck: onStudyDeck) }
        .navigationDestination(isPresented: $showTags) { SubjectTagsView(model: model) }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        }
    }

    private struct LoadKey: Hashable {
        var generation: Int
        var refresh: UUID
    }

    private var isToday: Bool { Calendar.current.isDateInToday(selected) }
    private var missedToday: [PlanTask] { isToday ? model.missedTodayTasks : [] }
    private var hasUndoneTimedToday: Bool {
        isToday && timed.contains { !model.isDone($0) }
    }

    private var defaultNewBreakStartMinutes: Int {
        if isToday {
            let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
            let mins = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            return min(23 * 60 + 55, max(0, PlanSchedule.ceilToGrid(mins)))
        }
        return 12 * 60
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Go to Today", systemImage: "sun.max") { select(Date()) }
                Picker("View", selection: $showTimeline) {
                    Label("Timeline", systemImage: "calendar.day.timeline.left").tag(true)
                    Label("List", systemImage: "list.bullet").tag(false)
                }
                Toggle("Dynamic Flow (5-min auto-adjust)", systemImage: "arrow.up.and.down.text.horizontal", isOn: $dynamicFlow)
                Divider()
                Button("Add Break…", systemImage: "cup.and.saucer") {
                    editing = .new(defaultDay: selected, startMinutes: defaultNewBreakStartMinutes, isBreak: true)
                }
                Button("Plan Day…", systemImage: "calendar.badge.checkmark") { showPlanDay = true }
                Button("Rebalance Rest of Day", systemImage: "arrow.triangle.2.circlepath") {
                    Task { _ = await model.rebalanceRestOfDay() }
                }
                Button("Week & Upcoming", systemImage: "calendar") { showPlanner = true }
                Button("Auto-plan Next 5 Chapters", systemImage: "sparkles") {
                    Task {
                        let added = await model.autoPlan(count: 5)
                        message = added == 0
                            ? "Everything up next is already planned."
                            : "Added \(added) task\(added == 1 ? "" : "s") across the week."
                    }
                }
                Button("Subject Tags & Colours", systemImage: "tag") { showTags = true }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Calendar options")
        }
    }

    // MARK: Header: month and week strip

    private var header: some View {
        VStack(spacing: AmgiSpacing.sm) {
            HStack(spacing: AmgiSpacing.xs) {
                Button {
                    showMonth = true
                } label: {
                    HStack(spacing: 4) {
                        Text(selected.formatted(.dateTime.month(.abbreviated).year()))
                            .amgiFont(.cardTitle)
                        Image(systemName: "chevron.right")
                            .amgiFont(.captionBold)
                    }
                    .foregroundStyle(palette.textPrimary)
                    .frame(minHeight: 44)
                }
                .accessibilityLabel("Pick a date")
                Spacer()
                if hasUndoneTimedToday {
                    Button("Rebalance") {
                        Task { _ = await model.rebalanceRestOfDay() }
                    }
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.textPrimary)
                    .padding(.horizontal, AmgiSpacing.sm)
                    .frame(height: 32)
                    .background(Capsule().fill(palette.surfaceElevated))
                    .buttonStyle(.plain)
                }
                Button("This week") {
                    showWeek = true
                }
                .amgiFont(.captionBold)
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, AmgiSpacing.sm)
                .frame(height: 32)
                .background(Capsule().fill(palette.surfaceElevated))
                .buttonStyle(.plain)
                Button("Plan Day") {
                    showPlanDay = true
                }
                .amgiFont(.captionBold)
                .foregroundStyle(colorScheme == .dark ? palette.link : palette.accent)
                .padding(.horizontal, AmgiSpacing.sm)
                .frame(height: 32)
                .background(Capsule().fill(palette.accent.opacity(0.16)))
                .buttonStyle(.plain)
                if !isToday {
                    Button("Today") { select(Date()) }
                        .amgiFont(.bodyEmphasis)
                        .frame(minHeight: 44)
                }
            }
            .padding(.horizontal, AmgiSpacing.lg)

            let currentOffset = weekOffset(of: selected)
            let visibleDays: [Date] = (-1...1).flatMap { delta -> [Date] in
                let off = currentOffset + delta
                guard Self.weekRange.contains(off) else { return [] }
                return Self.stripDays(offset: off)
            }
            let weekTasksByDay = model.plannedTasksByDay(for: visibleDays)

            TabView(selection: weekBinding) {
                ForEach(Self.weekRange, id: \.self) { offset in
                    // Only the weeks next to the visible one are drawn; the
                    // rest are empty pages until swiped near.
                    Group {
                        if abs(offset - currentOffset) <= 1 {
                            weekRow(offset, tasksByDay: weekTasksByDay)
                        } else {
                            Color.clear
                        }
                    }
                    .tag(offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 72)
        }
        .padding(.top, AmgiSpacing.xs)
        .background(palette.surface)
    }

    /// The strip starts at today: page 0 is today and the six days after it.
    private static var thisWeekStart: Date {
        Calendar.current.startOfDay(for: Date())
    }

    private static func stripDays(offset: Int) -> [Date] {
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: 7 * offset, to: thisWeekStart) ?? thisWeekStart
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
    }

    private func weekOffset(of day: Date) -> Int {
        let days = Calendar.current.dateComponents(
            [.day], from: Self.thisWeekStart, to: Calendar.current.startOfDay(for: day)
        ).day ?? 0
        return Int((Double(days) / 7).rounded(.down))
    }

    /// Swiping the strip moves the selected day by whole weeks.
    private var weekBinding: Binding<Int> {
        Binding(
            get: { min(max(weekOffset(of: selected), Self.weekRange.lowerBound), Self.weekRange.upperBound) },
            set: { newOffset in
                let delta = newOffset - weekOffset(of: selected)
                guard delta != 0, let day = Calendar.current.date(byAdding: .day, value: 7 * delta, to: selected) else { return }
                selected = day
            }
        )
    }

    private func weekRow(_ offset: Int, tasksByDay: [Date: [PlanTask]]) -> some View {
        let cal = Calendar.current
        let days = Self.stripDays(offset: offset)
        return HStack(spacing: 0) {
            ForEach(days, id: \.self) { day in
                dayCell(day, planned: tasksByDay[cal.startOfDay(for: day)] ?? [])
            }
        }
        .padding(.horizontal, AmgiSpacing.sm)
    }

    private func dayCell(_ day: Date, planned: [PlanTask]) -> some View {
        let cal = Calendar.current
        let isSelected = cal.isDate(day, inSameDayAs: selected)
        let isToday = cal.isDateInToday(day)
        let studyPlanned = planned.filter { !$0.isBreak }
        let colors = Array(Set(studyPlanned.compactMap { model.tag(for: $0)?.id })).sorted().prefix(3)
        let hasTasks = !studyPlanned.isEmpty
        let selectedFill = colorScheme == .dark ? palette.accent.opacity(0.24) : palette.accent
        let selectedText = colorScheme == .dark ? palette.textPrimary : Color.white
        return Button {
            withAnimation(AmgiMotion.quick) { selected = cal.startOfDay(for: day) }
        } label: {
            VStack(spacing: 4) {
                Text(day.formatted(.dateTime.weekday(.narrow)))
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textSecondary)
                Text(day.formatted(.dateTime.day()))
                    .amgiFont(.bodyEmphasis, .monospacedDigits)
                    .foregroundStyle(isSelected ? selectedText : (isToday ? palette.accent : palette.textPrimary))
                    .frame(width: 38, height: 36)
                    .background(RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous).fill(isSelected ? selectedFill : Color.clear))
                HStack(spacing: 3) {
                    if colors.isEmpty, hasTasks {
                        Circle().fill(palette.textTertiary).frame(width: 5, height: 5)
                    }
                    ForEach(Array(colors), id: \.self) { id in
                        Circle()
                            .fill(model.color(for: model.subjectTags[id]) ?? palette.textTertiary)
                            .frame(width: 5, height: 5)
                    }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func select(_ day: Date) {
        withAnimation(AmgiMotion.quick) { selected = Calendar.current.startOfDay(for: day) }
    }

    private var monthPicker: some View {
        NavigationStack {
            DatePicker("Day", selection: Binding(get: { selected }, set: { select($0); showMonth = false }), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding()
                .navigationTitle("Go to Date")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { showMonth = false }
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: Day contents

    private var dayTasks: [PlanTask] { model.plannedTasks(on: selected) }
    private var untimed: [PlanTask] { dayTasks.filter { $0.startMinutes == nil } }
    private var timed: [PlanTask] { dayTasks.filter { $0.startMinutes != nil } }
    private var overdue: [PlanTask] { isToday ? model.overdueTasks : [] }

    private var dayTitle: String {
        let cal = Calendar.current
        let base = selected.formatted(.dateTime.day().month(.abbreviated).weekday(.wide))
        if cal.isDateInToday(selected) { return "Today · \(base)" }
        if cal.isDateInTomorrow(selected) { return "Tomorrow · \(base)" }
        return base
    }

    private func row(_ task: PlanTask) -> some View {
        TaskRow(
            task: task,
            isDone: model.isDone(task),
            isOverdue: model.isOverdue(task),
            tagColor: model.color(for: task),
            tagName: model.tag(for: task)?.name,
            onToggle: { Task { await model.toggleTask(task) } },
            onPlay: (task.isBreak || model.isDone(task)) ? nil : { Task { await focus.start(task) } },
            onOpenBreakStand: task.isBreak && !model.isDone(task) ? { BreakAlarmCoordinator.shared.openBreakStand(for: task) } : nil,
            isTiming: focus.isActive(task),
            isLast: model.isLastLeft(task)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if task.isBreak && !model.isDone(task) && isToday {
                BreakAlarmCoordinator.shared.openBreakStand(for: task)
            } else {
                editing = .edit(task)
            }
        }
        .contextMenu { taskMenu(task) }
    }

    @ViewBuilder
    private func taskMenu(_ task: PlanTask) -> some View {
        if task.isBreak {
            if !task.isBreakStarted && !model.isDone(task) {
                Button("Start Break Now", systemImage: "play.fill") {
                    Task {
                        await model.startBreak(taskID: task.id)
                        BreakAlarmCoordinator.shared.openBreakStand(for: task)
                    }
                }
            }
            Button("Open Break Stand", systemImage: "cup.and.saucer.fill") {
                BreakAlarmCoordinator.shared.openBreakStand(for: task)
            }
        }
        Button(model.isDone(task) ? "Mark Not Done" : "Mark Done", systemImage: "checkmark.circle") {
            Task { await model.toggleTask(task) }
        }
        Button("Edit…", systemImage: "pencil") { editing = .edit(task) }
        Button("Move to Next Free Slot", systemImage: "clock.arrow.2.circlepath") {
            Task { await model.rescheduleToFreeTime([task]) }
        }
        Button("Move to Tomorrow", systemImage: "arrow.right") {
            let base = task.day ?? selected
            Task { await model.moveTask(task, to: Calendar.current.date(byAdding: .day, value: 1, to: base)) }
        }
        Button("Delete", systemImage: "trash", role: .destructive) { Task { await model.deleteTask(task) } }
    }

    private func sectionHeader(_ title: String, trailing: (() -> AnyView)? = nil) -> some View {
        HStack {
            Text(title)
                .amgiFont(.captionBold)
                .foregroundStyle(palette.textSecondary)
            Spacer()
            trailing?()
        }
        .padding(.horizontal, AmgiSpacing.lg)
        .padding(.top, AmgiSpacing.md)
    }

    @ViewBuilder
    private var overdueSection: some View {
        if !overdue.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Overdue")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Button("Move to free time") {
                        Task { await model.rescheduleToFreeTime(overdue) }
                    }
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.danger)
                    .frame(minHeight: 44)
                    Button {
                        withAnimation(AmgiMotion.quick) { overdueOpen.toggle() }
                    } label: {
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(overdueOpen ? 0 : -90))
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(overdueOpen ? "Hide overdue" : "Show overdue")
                }
                if overdueOpen {
                    ForEach(overdue) { task in
                        row(task)
                        Divider().padding(.leading, 44)
                    }
                }
            }
            .padding(.horizontal, AmgiSpacing.lg)
        }
    }

    @ViewBuilder
    private var missedTodaySection: some View {
        if !missedToday.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Unfinished earlier today (\(missedToday.count))")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Button("Move to free time") {
                        Task { await model.rescheduleToFreeTime(missedToday) }
                    }
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.warning)
                    .frame(minHeight: 44)
                    Button {
                        withAnimation(AmgiMotion.quick) { missedOpen.toggle() }
                    } label: {
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(missedOpen ? 0 : -90))
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(missedOpen ? "Hide unfinished earlier today" : "Show unfinished earlier today")
                }
                if missedOpen {
                    ForEach(missedToday) { task in
                        row(task)
                        Divider().padding(.leading, 44)
                    }
                }
            }
            .padding(.horizontal, AmgiSpacing.lg)
        }
    }

    // MARK: Timeline

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(dayTitle)
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, AmgiSpacing.lg)
                        .padding(.top, AmgiSpacing.md)
                    overdueSection
                    missedTodaySection
                    if !untimed.isEmpty {
                        sectionHeader("ANY TIME")
                        VStack(spacing: 0) {
                            ForEach(untimed) { task in
                                row(task)
                                Divider().padding(.leading, 44)
                            }
                        }
                        .padding(.horizontal, AmgiSpacing.lg)
                    }
                    hourGrid
                        .padding(.top, AmgiSpacing.md)
                        .padding(.bottom, 96)
                }
            }
            .scrollDisabled(dragState != nil)
            .onAppear { scrollToStart(proxy, animated: false) }
            .onChange(of: selected) { scrollToStart(proxy, animated: true) }
            .simultaneousGesture(daySwipe)
        }
    }

    /// Swipe left or right across the timeline for the next or previous day.
    private var daySwipe: some Gesture {
        DragGesture(minimumDistance: 30)
            .onEnded { value in
                guard dragState == nil else { return }
                let dx = value.translation.width, dy = value.translation.height
                guard abs(dx) > 80, abs(dx) > abs(dy) * 2 else { return }
                if let day = Calendar.current.date(byAdding: .day, value: dx < 0 ? 1 : -1, to: selected) {
                    select(day)
                }
            }
    }

    private func scrollToStart(_ proxy: ScrollViewProxy, animated: Bool) {
        let first = timed.first?.startMinutes.map { $0 / 60 }
        let now = Calendar.current.component(.hour, from: Date())
        let hour = max(0, min(isToday ? min(now, first ?? now) - 1 : (first ?? 7), 20))
        if animated {
            withAnimation(AmgiMotion.standard) { proxy.scrollTo("hour-\(hour)", anchor: .top) }
        } else {
            proxy.scrollTo("hour-\(hour)", anchor: .top)
        }
    }

    private var hourGrid: some View {
        let h = hourHeight
        let startHour = max(0, min(23, model.state.settings.studyStartMinutes / 60))
        let rawEnd = model.state.settings.studyEndMinutes
        let endHour = rawEnd >= 24 * 60 ? 24 : max(startHour + 1, min(24, (rawEnd + 59) / 60))
        let displayedTimed = displayedTimedTasks
        return ZStack(alignment: .topLeading) {
            hourRowsStack(startHour: startHour, endHour: endHour)
            timelineOverlay(displayedTimed: displayedTimed)
        }
        .coordinateSpace(NamedCoordinateSpace.named("calendarTimeline"))
        .frame(height: 24 * h)
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    guard dragState == nil else { return }
                    let base = pinchBase ?? zoom
                    pinchBase = base
                    let proposed = CGFloat(base) * CGFloat(value.magnification)
                    pinchZoom = Double(min(max(proposed, Self.zoomRange.lowerBound), Self.zoomRange.upperBound))
                }
                .onEnded { _ in
                    if let pinchZoom { zoom = pinchZoom }
                    pinchZoom = nil
                    pinchBase = nil
                }
        )
        .padding(.trailing, AmgiSpacing.sm)
    }

    private var displayedTimedTasks: [PlanTask] {
        let cal = Calendar.current
        return timed.compactMap { task in
            guard let change = dragState?.previewChanges[task.id] else { return task }
            if let movedDay = change.day, !cal.isDate(movedDay, inSameDayAs: selected) {
                return nil
            }
            var copy = task
            copy.reminderMinutes = change.startMinutes
            copy.durationMinutes = change.durationMinutes
            return copy
        }
    }

    private func hourRowsStack(startHour: Int, endHour: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                hourRow(hour: hour, isOffHour: hour < startHour || hour >= endHour)
            }
        }
    }

    private func hourRow(hour: Int, isOffHour: Bool) -> some View {
        let h: CGFloat = hourHeight
        let offHourColor: Color = isOffHour
            ? palette.surface.opacity(colorScheme == .dark ? 0.55 : 0.35)
            : Color.clear
        let lineColor = palette.separator

        return HStack(alignment: .top, spacing: AmgiSpacing.sm) {
            ZStack(alignment: .topTrailing) {
                Text(hourLabel(hour))
                    .amgiFont(.micro, .monospacedDigits)
                    .foregroundStyle(palette.textTertiary)
                    .offset(y: -6)
                Text(":30")
                    .amgiFont(.micro, .monospacedDigits)
                    .foregroundStyle(palette.textTertiary.opacity(0.6))
                    .offset(y: h * 0.5 - 6)
            }
            .frame(width: Self.gutter - AmgiSpacing.sm, height: h, alignment: .topTrailing)

            Canvas { context, size in
                let stepY: CGFloat = h / 12.0
                var topPath = Path()
                topPath.move(to: CGPoint(x: 0, y: 0.25))
                topPath.addLine(to: CGPoint(x: size.width, y: 0.25))
                context.stroke(topPath, with: .color(lineColor), lineWidth: 0.5)

                for sub in 1..<12 {
                    let y: CGFloat = CGFloat(sub) * stepY
                    let isHalf = (sub == 6)
                    let isQuarter = (sub % 3 == 0)

                    var tick = Path()
                    tick.move(to: CGPoint(x: 0, y: y))
                    tick.addLine(to: CGPoint(x: isHalf ? 7 : (isQuarter ? 5 : 4), y: y))
                    context.stroke(
                        tick,
                        with: .color(lineColor.opacity(isQuarter ? 0.45 : 0.28)),
                        lineWidth: 0.5
                    )

                    var rule = Path()
                    rule.move(to: CGPoint(x: isHalf ? 7 : 5, y: y))
                    rule.addLine(to: CGPoint(x: size.width, y: y))
                    let opacity: Double = isHalf ? 0.45 : (isQuarter ? 0.22 : 0.08)
                    context.stroke(
                        rule,
                        with: .color(lineColor.opacity(opacity)),
                        lineWidth: 0.5
                    )
                }
            }
            .frame(maxWidth: .infinity, minHeight: h, maxHeight: h)
            .background(offHourColor)
            .allowsHitTesting(false)
        }
        .frame(height: h, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture(count: 1, coordinateSpace: LocalCoordinateSpace.local) { location in
            let stepHeight: CGFloat = hourHeight / 12.0
            let index = Int((location.y / stepHeight).rounded(.down))
            let subMinute = max(0, min(55, index * 5))
            editing = .new(defaultDay: selected, startMinutes: hour * 60 + subMinute)
        }
        .id("hour-\(hour)")
        .accessibilityElement()
        .accessibilityLabel("Add a task at \(hourLabel(hour))")
        .accessibilityAddTraits(.isButton)
    }

    private func timelineOverlay(displayedTimed: [PlanTask]) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            GeometryReader { geo in
                let width: CGFloat = geo.size.width - Self.gutter - AmgiSpacing.sm
                let byID = Dictionary(displayedTimed.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                if let activeDrag = dragState {
                    dragGuideLine(for: activeDrag, totalWidth: geo.size.width)
                        .zIndex(15)
                }
                ForEach(timelineSlots(tasks: displayedTimed, now: context.date), id: \.taskID) { slot in
                    if let task = byID[slot.taskID] {
                        slotView(task, slot: slot, width: width, now: context.date)
                            .zIndex(dragState?.taskID == task.id ? 20 : 1)
                    }
                }
                if isToday {
                    nowLine(width: geo.size.width)
                }
            }
        }
    }

    /// Slots for the day's timed tasks. Columns are assigned by the height a
    /// block is really drawn at, so short blocks that sit close together
    /// share the width instead of printing over each other.
    private func timelineSlots(tasks: [PlanTask], now: Date) -> [TimelineSlot] {
        let drawnMinutes = Int(((Self.plannedMinimumHeight + 3) / hourHeight * 60).rounded(.up))
        return PlanSchedule.timeline(tasks, minimumMinutes: max(PlanSchedule.gridStepMinutes, drawnMinutes))
    }

    /// One planned task on the timeline: its block (a dashed ghost once
    /// there's studying to show), 5-min move/resize gestures on undone blocks,
    /// and the blocks for what was studied.
    @ViewBuilder
    private func slotView(_ task: PlanTask, slot: TimelineSlot, width: CGFloat, now: Date) -> some View {
        let h = hourHeight
        let columnWidth = width / CGFloat(slot.columns)
        let x = Self.gutter + CGFloat(slot.column) * columnWidth
        let blockWidth = max(20, columnWidth - 2)
        let top = CGFloat(slot.start) / 60 * h
        let height = max(Self.plannedMinimumHeight, CGFloat(min(slot.end, 24 * 60) - slot.start) / 60 * h - 3)
        let color = task.isBreak ? FocusStyle.breakTeal : (model.color(for: task) ?? palette.accent)
        let studied = task.isBreak ? [] : focus.blocks(for: task, on: selected, now: now)
        let done = model.isDone(task)
        let isDraggingThis = dragState?.taskID == task.id
        let isInteractive = !done

        let startAction = playAction(for: task, done: done)

        let blockCore = TimelineBlock(
            task: task,
            color: color,
            isDone: done,
            height: height,
            width: blockWidth,
            trailingInset: studied.isEmpty ? 0 : 8,
            isDragging: isDraggingThis,
            showResizeHandle: isInteractive,
            playSymbol: runningSymbol(for: task, now: now),
            onPlay: startAction,
            menuContent: { taskMenu(task) }
        )
        .overlay {
            if isInteractive {
                BlockHoldOverlay(
                    holdSeconds: Self.holdSeconds,
                    slop: Self.holdSlop,
                    resizeZoneHeight: height >= 34 ? 22 : 14,
                    passThroughTrailing: 96,
                    onBegan: { resize in
                        beginDrag(mode: resize ? .resize : .move, task: task)
                    },
                    onMoved: { dy in
                        if dragState?.mode == .resize {
                            updateResizeDrag(task: task, translationY: dy)
                        } else {
                            updateMoveDrag(task: task, translationY: dy)
                        }
                    },
                    onEnded: { commitDrag() },
                    onCancelled: { dragState = nil }
                )
            }
        }
        .overlay(alignment: .topLeading) {
            if isDraggingThis, let dragState {
                liveDragBadge(for: dragState, color: color, top: top, blockHeight: height)
            }
        }
        .frame(width: blockWidth, height: height)
        .offset(x: x, y: top)
        .onTapGesture {
            guard dragState == nil else { return }
            if task.isBreak && !done && isToday {
                BreakAlarmCoordinator.shared.openBreakStand(for: task)
            } else if height < 34, !done, !task.isBreak {
                quickActionTask = task
            } else {
                editing = .edit(task)
            }
        }

        if isInteractive {
            blockCore
        } else {
            blockCore.contextMenu { taskMenu(task) }
        }

        ForEach(studied) { block in
            railView(task, block: block, color: color, x: x + blockWidth - 9)
        }
    }

    private func playAction(for task: PlanTask, done: Bool) -> (() -> Void)? {
        if task.isBreak || done { return nil }
        if focus.isActive(task) { return { Task { await focus.togglePause() } } }
        return { Task { await focus.start(task) } }
    }

    /// The pause or play glyph for a task whose timer is running here.
    private func runningSymbol(for task: PlanTask, now: Date) -> String {
        guard focus.isActive(task) else { return "play.fill" }
        return (focus.active?.isStopped(at: now) ?? true) ? "play.fill" : "pause.fill"
    }

    private func beginDrag(mode: TimelineDragState.Mode, task: PlanTask) {
        if dragState?.taskID == task.id, dragState?.mode == mode { return }
        guard let start = task.startMinutes else { return }
        let dur = max(5, task.durationMinutes ?? PlanTask.defaultDuration)
        withAnimation(AmgiMotion.quick) {
            dragState = TimelineDragState(
                mode: mode,
                taskID: task.id,
                originalStart: start,
                originalDuration: dur,
                rawSnappedValue: mode == .move ? start : dur,
                currentStart: start,
                currentDuration: dur,
                previewChanges: [:]
            )
        }
    }

    private func updateMoveDrag(task: PlanTask, translationY: CGFloat) {
        if dragState == nil || dragState?.taskID != task.id {
            beginDrag(mode: .move, task: task)
        }
        guard var current = dragState, current.taskID == task.id else { return }
        let deltaMinutes = Int((translationY / hourHeight * 60).rounded())
        let snapped = max(0, min(24 * 60 - PlanSchedule.gridStepMinutes, PlanSchedule.snapToGrid(current.originalStart + deltaMinutes)))
        guard snapped != current.rawSnappedValue || current.previewChanges.isEmpty else { return }

        let changes: [String: PlanSchedule.CalendarTimeChange]
        if dynamicFlow {
            changes = PlanSchedule.reflowAfterEdit(
                editedTaskID: current.taskID,
                oldStartMinutes: current.originalStart,
                oldDurationMinutes: current.originalDuration,
                newStartMinutes: snapped,
                newDurationMinutes: current.originalDuration,
                day: selected,
                allTasks: model.tasks.tasks,
                progress: model.state.progress,
                allowReorder: true
            )
        } else {
            changes = [
                current.taskID: PlanSchedule.CalendarTimeChange(
                    taskID: current.taskID,
                    startMinutes: snapped,
                    durationMinutes: current.originalDuration
                )
            ]
        }

        current.rawSnappedValue = snapped
        current.currentStart = changes[current.taskID]?.startMinutes ?? snapped
        current.currentDuration = changes[current.taskID]?.durationMinutes ?? current.originalDuration
        current.previewChanges = changes
        withAnimation(AmgiMotion.quick) {
            dragState = current
        }
    }

    private func updateResizeDrag(task: PlanTask, translationY: CGFloat) {
        if dragState == nil || dragState?.taskID != task.id {
            beginDrag(mode: .resize, task: task)
        }
        guard var current = dragState, current.taskID == task.id else { return }
        let deltaMinutes = Int((translationY / hourHeight * 60).rounded())
        let maxDuration = max(5, min(12 * 60, 24 * 60 - current.originalStart))
        let snappedDuration = max(5, min(maxDuration, PlanSchedule.snapToGrid(current.originalDuration + deltaMinutes)))
        guard snappedDuration != current.rawSnappedValue || current.previewChanges.isEmpty else { return }

        let changes: [String: PlanSchedule.CalendarTimeChange]
        if dynamicFlow {
            changes = PlanSchedule.reflowAfterEdit(
                editedTaskID: current.taskID,
                oldStartMinutes: current.originalStart,
                oldDurationMinutes: current.originalDuration,
                newStartMinutes: current.originalStart,
                newDurationMinutes: snappedDuration,
                day: selected,
                allTasks: model.tasks.tasks,
                progress: model.state.progress,
                allowReorder: false
            )
        } else {
            changes = [
                current.taskID: PlanSchedule.CalendarTimeChange(
                    taskID: current.taskID,
                    startMinutes: current.originalStart,
                    durationMinutes: snappedDuration
                )
            ]
        }

        current.rawSnappedValue = snappedDuration
        current.currentStart = changes[current.taskID]?.startMinutes ?? current.originalStart
        current.currentDuration = changes[current.taskID]?.durationMinutes ?? snappedDuration
        current.previewChanges = changes
        withAnimation(AmgiMotion.quick) {
            dragState = current
        }
    }

    private func commitDrag() {
        guard let current = dragState else { return }
        let changes = current.previewChanges
        let didChange = current.currentStart != current.originalStart || current.currentDuration != current.originalDuration
        dragState = nil
        guard didChange, !changes.isEmpty else { return }

        let otherCount = changes.keys.filter { $0 != current.taskID }.count
        let suffix = otherCount > 0 ? " · adjusted \(otherCount) other\(otherCount == 1 ? "" : "s")" : ""
        let toastMsg: String
        switch current.mode {
        case .move:
            toastMsg = "Moved to \(Self.clockText(current.currentStart))\(suffix)"
        case .resize:
            toastMsg = "Resized to \(current.currentDuration)m\(suffix)"
        }
        Task {
            await model.applyCalendarTimeChanges(changes, toastMessage: toastMsg)
        }
    }

    @ViewBuilder
    private func dragGuideLine(for drag: TimelineDragState, totalWidth: CGFloat) -> some View {
        let guideMinute = drag.mode == .move
            ? drag.currentStart
            : min(24 * 60, drag.currentStart + drag.currentDuration)
        let y = CGFloat(guideMinute) / 60 * hourHeight
        HStack(spacing: 4) {
            Text(Self.clockText(guideMinute))
                .amgiFont(.micro, .monospacedDigits)
                .foregroundStyle(Color.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(palette.accent))
            Rectangle()
                .fill(palette.accent.opacity(0.85))
                .frame(height: 1.5)
        }
        .frame(width: totalWidth)
        .offset(y: y - 10)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func liveDragBadge(for drag: TimelineDragState, color: Color, top: CGFloat, blockHeight: CGFloat) -> some View {
        let end = drag.currentStart + drag.currentDuration
        let otherCount = drag.previewChanges.keys.filter { $0 != drag.taskID }.count
        let delta = drag.mode == .move
            ? drag.currentStart - drag.originalStart
            : drag.currentDuration - drag.originalDuration
        let deltaText = delta == 0 ? "" : " (\(delta > 0 ? "+" : "")\(delta)m)"
        let shiftedText = (dynamicFlow && otherCount > 0) ? " · \(otherCount) shifted" : ""
        let yOffset: CGFloat = top < 40 ? (blockHeight + 4) : -28

        return Text("\(Self.clockText(drag.currentStart)) – \(Self.clockText(end))\(deltaText)\(shiftedText)")
            .amgiFont(.micro, .monospacedDigits)
            .foregroundStyle(Color.white)
            .lineLimit(1)
            .padding(.horizontal, AmgiSpacing.sm)
            .padding(.vertical, 4)
            .background(Capsule().fill(color))
            .offset(y: yOffset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private static func clockText(_ minutes: Int) -> String {
        let normalized = ((minutes % (24 * 60)) + 24 * 60) % (24 * 60)
        let date = Calendar.current.date(bySettingHour: normalized / 60, minute: normalized % 60, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// A thin bar on the edge of a task's block marking the time actually
    /// logged. It grows while the timer runs. Tap it to see or edit the
    /// logged time.
    private func railView(_ task: PlanTask, block: FocusBlock, color: Color, x: CGFloat) -> some View {
        let h = hourHeight
        let startMinute = minuteOfDay(block.start)
        let endMinute = max(startMinute + 1, minuteOfDay(block.end))
        let height = max(8, (endMinute - startMinute) / 60 * h - 2)
        let y = min(startMinute / 60 * h, 24 * h - height)
        return Capsule()
            .fill(block.isActive ? Color.orange : color)
            .overlay(Capsule().strokeBorder(palette.background.opacity(0.7), lineWidth: 1))
            .frame(width: 6, height: height)
            .frame(width: 20, height: height)
            .contentShape(Rectangle())
            .offset(x: x - 7, y: y)
            .zIndex(5)
            .onTapGesture {
                if block.isActive { focus.showSheet = true } else { editing = .edit(task) }
            }
            .accessibilityLabel("Logged \(FocusFormat.duration(block.seconds))")
            .accessibilityAddTraits(.isButton)
    }

    /// Minutes from the start of the selected day, 0…1440.
    private func minuteOfDay(_ date: Date) -> CGFloat {
        let start = Calendar.current.startOfDay(for: selected)
        return CGFloat(min(24 * 60, max(0, date.timeIntervalSince(start) / 60)))
    }

    private func nowLine(width: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let c = Calendar.current.dateComponents([.hour, .minute], from: context.date)
            let y = CGFloat((c.hour ?? 0) * 60 + (c.minute ?? 0)) / 60 * hourHeight
            HStack(spacing: 0) {
                Circle().fill(palette.accent).frame(width: 8, height: 8)
                Rectangle().fill(palette.accent.opacity(0.85)).frame(height: 1.5)
            }
            .frame(width: width - Self.gutter + 5)
            .offset(x: Self.gutter - 5, y: y - 4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func hourLabel(_ hour: Int) -> String {
        if hour == 12 { return "Midday" }
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return date.formatted(.dateTime.hour())
    }

    // MARK: List view

    private var agenda: some View {
        List {
            if !overdue.isEmpty {
                Section {
                    if overdueOpen {
                        ForEach(overdue) { row($0) }
                    }
                } header: {
                    HStack {
                        Text("Overdue")
                        Spacer()
                        Button("Move to free time") { Task { await model.rescheduleToFreeTime(overdue) } }
                            .foregroundStyle(palette.danger)
                    }
                }
            }
            if !missedToday.isEmpty {
                Section {
                    if missedOpen {
                        ForEach(missedToday) { row($0) }
                    }
                } header: {
                    HStack {
                        Text("Unfinished earlier today (\(missedToday.count))")
                        Spacer()
                        Button("Move to free time") { Task { await model.rescheduleToFreeTime(missedToday) } }
                            .foregroundStyle(palette.warning)
                        Button {
                            withAnimation(AmgiMotion.quick) { missedOpen.toggle() }
                        } label: {
                            Image(systemName: "chevron.down")
                                .rotationEffect(.degrees(missedOpen ? 0 : -90))
                        }
                        .accessibilityLabel(missedOpen ? "Hide unfinished earlier today" : "Show unfinished earlier today")
                    }
                }
            }
            Section(dayTitle) {
                if dayTasks.isEmpty {
                    Text("Nothing planned. Tap + to add a task.")
                        .foregroundStyle(palette.textSecondary)
                }
                ForEach(timed + untimed) { task in
                    row(task)
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                Task { await model.toggleTask(task) }
                            } label: {
                                Label("Done", systemImage: "checkmark")
                            }
                            .tint(palette.positive)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { await model.deleteTask(task) }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }
            Color.clear.frame(height: 72).listRowBackground(Color.clear)
        }
        .listStyle(.insetGrouped)
        .simultaneousGesture(daySwipe)
    }

    // MARK: Add

    private var addButton: some View {
        Button {
            editing = .new(defaultDay: selected)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? palette.link : Color.white)
                .frame(width: 56, height: 56)
                .background(Circle().fill(colorScheme == .dark ? palette.surfaceElevated : palette.accent))
                .amgiChromeShadow(Circle())
        }
        .padding(.trailing, AmgiSpacing.lg)
        .padding(.bottom, AmgiSpacing.lg)
        .accessibilityLabel("Add task")
    }
}

// MARK: - Timeline block

struct TimelineBlock<MenuContent: View>: View {
    let task: PlanTask
    let color: Color
    let isDone: Bool
    let height: CGFloat
    var width: CGFloat = 200
    /// Room kept on the right for the logged-time rail.
    var trailingInset: CGFloat = 0
    var isDragging: Bool = false
    var showResizeHandle: Bool = false
    /// ▶ before the timer starts, ❚❚ or ▶ while it runs here.
    var playSymbol: String = "play.fill"
    /// Starts or pauses the timer; nil hides the button.
    var onPlay: (() -> Void)? = nil
    @ViewBuilder var menuContent: () -> MenuContent

    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var scheme

    /// Crisp readable title in dark mode; slightly darkened in light mode.
    private var textColor: Color {
        scheme == .dark ? palette.textPrimary : color.mix(with: .black, by: 0.35)
    }

    private var subtitleColor: Color {
        scheme == .dark ? palette.textSecondary : color.mix(with: .black, by: 0.25)
    }

    private var titleFont: AmgiFont {
        height >= 56 ? .bodyEmphasis : .captionBold
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: AmgiRadius.small, style: .continuous)
    }

    var body: some View {
        plannedBody
        .scaleEffect(isDragging ? 1.015 : 1.0)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var plannedBody: some View {
        HStack(alignment: height < 34 ? .center : .top, spacing: 0) {
            Capsule()
                .fill(color)
                .frame(width: 4)
                .padding(.vertical, height < 34 ? 3 : 4)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: height >= 48 ? 4 : 1) {
                HStack(spacing: 4) {
                    if isDone {
                        Image(systemName: "checkmark.circle.fill")
                    } else if task.isBreak {
                        Image(systemName: "cup.and.saucer.fill")
                    } else if let kind = task.kind, height >= 40 {
                        Image(systemName: kind.symbol)
                    }
                    Text(task.title)
                        .strikethrough(isDone)
                        .lineLimit(height >= 90 ? 3 : (height >= 56 ? 2 : 1))
                    if height < 48, width >= 150, let start = task.startMinutes {
                        Text(time(start))
                            .amgiFont(.micro, .monospacedDigits)
                            .foregroundStyle(subtitleColor)
                            .lineLimit(1)
                    }
                }
                .amgiFont(titleFont)
                .foregroundStyle(textColor)
                if height >= 48, let start = task.startMinutes, let end = task.endMinutes {
                    Label("\(time(start)) – \(time(end))", systemImage: "clock")
                        .amgiFont(.micro, .monospacedDigits)
                        .foregroundStyle(subtitleColor)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, height >= 40 ? 6 : 2)
            .padding(.bottom, height < 34 ? 5 : (height >= 40 ? 6 : 2))
            Spacer(minLength: 0)
            if !isDone && !isDragging && height >= 20 && width >= 96 {
                Menu {
                    menuContent()
                } label: {
                    Image(systemName: "ellipsis")
                        .amgiFont(.captionBold)
                        .foregroundStyle(subtitleColor)
                        .frame(width: 28, height: min(height, 26))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Task options")
                .frame(maxHeight: .infinity)
            }
            if task.isBreak && !isDone && height >= 36 {
                Image(systemName: "timer")
                    .amgiFont(.captionBold)
                    .foregroundStyle(color)
                    .padding(.trailing, 8)
                    .frame(maxHeight: .infinity)
            } else if let onPlay, height >= 26 {
                PlayCircle(color: color, size: height >= 44 ? 36 : max(20, height - 8), symbol: playSymbol, action: onPlay)
                    .padding(.trailing, 6)
                    .frame(maxHeight: .infinity)
            }
        }
        .padding(.trailing, trailingInset)
        .frame(maxHeight: .infinity, alignment: height < 34 ? .center : .top)
        .background(
            color.opacity(
                isDragging ? 0.26 : (isDone ? 0.08 : (task.isBreak ? (scheme == .dark ? 0.14 : 0.10) : 0.16))
            )
        )
        .clipShape(shape)
        .overlay {
            if isDragging {
                shape.strokeBorder(color, lineWidth: 2)
            } else if task.isBreak {
                shape.strokeBorder(
                    color.opacity(isDone ? 0.25 : 0.55),
                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])
                )
            }
        }
        .overlay(alignment: .bottom) {
            if showResizeHandle {
                resizeGrabber
            }
        }
        .opacity(isDone ? 0.55 : 1)
    }

    private var resizeGrabber: some View {
        Capsule()
            .fill(color.opacity(isDragging ? 0.9 : 0.55))
            .frame(width: 26, height: 3)
            .padding(.bottom, 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func time(_ minutes: Int) -> String {
        let date = Calendar.current.date(bySettingHour: (minutes / 60) % 24, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}

// MARK: - Timer pieces on the timeline

/// The subject-coloured ▶ that starts a task's timer.
struct PlayCircle: View {
    let color: Color
    var size: CGFloat = 36
    var symbol: String = "play.fill"
    let action: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundStyle(palette.background)
                .offset(x: size * 0.03)
                .frame(width: size, height: size)
                .background(Circle().fill(color))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(symbol == "pause.fill" ? "Pause timer" : "Start timer")
    }
}

/// Diagonal stripes for a ghost block.
struct HatchPattern: View {
    let color: Color
    var spacing: CGFloat = 9

    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += spacing
            }
            context.stroke(path, with: .color(color), lineWidth: 1.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A stretch actually studied: solid, in the subject's colour, with the time
/// logged and, while it's running, a pause button.
struct FocusStudiedBlock: View {
    let title: String
    let subject: String?
    let color: Color
    let block: FocusBlock
    let isStopped: Bool
    let onToggle: () -> Void

    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var scheme

    private var subtitle: String {
        [subject, "\(FocusFormat.duration(block.seconds)) logged"].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: AmgiSpacing.sm) {
            Capsule()
                .fill(color)
                .frame(width: 4)
                .padding(.vertical, 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .amgiFont(.caption)
                    .foregroundStyle(scheme == .dark ? color : color.mix(with: .black, by: 0.35))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if block.isActive {
                Button(action: onToggle) {
                    Image(systemName: isStopped ? "play.fill" : "pause.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(palette.background.opacity(0.55)))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isStopped ? "Resume timer" : "Pause timer")
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 4)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: AmgiRadius.small, style: .continuous)
                .fill(color.mix(with: palette.background, by: scheme == .dark ? 0.5 : 0.35))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(subtitle)")
    }
}


/// The next seven days at a glance, today first. Tapping a day opens it in the calendar.
private struct WeekOverviewView: View {
    let model: PlanModel
    let days: [Date]
    let selected: Date
    let onSelect: (Date) -> Void
    let onClose: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        let byDay = model.plannedTasksByDay(for: days)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AmgiSpacing.md) {
                ForEach(days, id: \.self) { day in
                    dayCard(day, tasks: byDay[Calendar.current.startOfDay(for: day)] ?? [])
                }
            }
            .padding(AmgiSpacing.lg)
        }
        .background(palette.background)
        .navigationTitle("This week")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done", action: onClose) }
        }
    }

    private func dayCard(_ day: Date, tasks: [PlanTask]) -> some View {
        let cal = Calendar.current
        let isToday = cal.isDateInToday(day)
        let ordered = tasks.sorted {
            ($0.startMinutes ?? Int.max, $0.createdAt) < ($1.startMinutes ?? Int.max, $1.createdAt)
        }
        let study = ordered.filter { !$0.isBreak }
        let minutes = study.reduce(0) { $0 + ($1.durationMinutes ?? PlanTask.defaultDuration) }
        let doneCount = study.filter { model.isDone($0) }.count
        return Button {
            onSelect(day)
        } label: {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                HStack {
                    Text(day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(isToday ? palette.accent : palette.textPrimary)
                    if isToday {
                        Text("Today")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.accent)
                    }
                    Spacer()
                    Text(study.isEmpty ? "Free" : "\(doneCount)/\(study.count) · \(minutes / 60)h \(minutes % 60)m")
                        .amgiFont(.caption, .monospacedDigits)
                        .foregroundStyle(palette.textSecondary)
                }
                ForEach(ordered) { task in
                    row(task)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AmgiSpacing.md)
            .background(
                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                    .fill(palette.surfaceElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                    .strokeBorder(Calendar.current.isDate(day, inSameDayAs: selected) ? palette.accent : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    private func row(_ task: PlanTask) -> some View {
        let done = model.isDone(task)
        let color = task.isBreak ? FocusStyle.breakTeal : (model.color(for: task) ?? palette.accent)
        let time: String = {
            guard let start = task.startMinutes else { return "Any time" }
            return PlanSettings.formatStudyMinute(start)
        }()
        return HStack(spacing: AmgiSpacing.sm) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 3, height: 26)
            Text(time)
                .amgiFont(.micro, .monospacedDigits)
                .foregroundStyle(palette.textSecondary)
                .frame(width: 62, alignment: .leading)
            Text(task.title)
                .strikethrough(done)
                .amgiFont(.caption)
                .foregroundStyle(done ? palette.textTertiary : palette.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if done {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(palette.positive)
                    .font(.system(size: 13))
            }
        }
    }
}
