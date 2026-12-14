//
//  PlanDaySheet.swift
//  PlanFeature
//
//  10-second Plan Day composer with a Today / Tomorrow switch, live capacity
//  guardrail bar, and one-tap slotting into free calendar windows.
//

import AppCore
import AppShared
import Foundation
import SwiftUI
import Theme
import UI

struct PlanDayEditTarget: Identifiable {
    let id: String
}

struct PlanDaySheet: View {
    let model: PlanModel
    var initialTarget: PlanReminderTargetDay

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var target: PlanReminderTargetDay = .today
    @State private var draftItems: [PlanDayDraftItem] = []
    @State private var selectedIDs: Set<String> = []
    @State private var manuallyAddedIDs: Set<String> = []
    @State private var dynamicItemIDs: Set<String> = []
    @State private var editedItemIDs: Set<String> = []
    @State private var durationOverrides: [String: Int] = [:]
    @State private var pinnedStartOverrides: [String: Int] = [:]
    @State private var suppressedAutoBreakAfterIDs: Set<String> = []
    @State private var editingTarget: PlanDayEditTarget?
    @State private var showAddTaskSheet = false
    @State private var showBreakComposer = false
    @State private var dragTargetID: String?
    @State private var didInitialize = false
    /// Which view is up when the day already has tasks: the planner for the rest of the day (the
    /// default, with what's planned shown checked) or a read-only list of what's planned.
    @State private var showingExisting = false
    @State private var alreadyPlannedExpanded = true
    /// Adds more suggestions of each kind: a few lectures ahead in every system, more QBank
    /// modules and revisions, and flashcards left over from lectures already watched.
    @State private var showMoreOptions = false
    /// An already-planned task opened for editing from this screen.
    @State private var editingPlanned: TaskEditTarget?

    private var targetDay: Date {
        let today = Calendar.current.startOfDay(for: Date())
        switch target {
        case .today: return today
        case .tomorrow: return Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today
        }
    }

    private var isTodayTarget: Bool {
        target == .today
    }

    private func day(for target: PlanReminderTargetDay) -> Date {
        let today = Calendar.current.startOfDay(for: Date())
        switch target {
        case .today: return today
        case .tomorrow: return Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today
        }
    }

    private func hasPlannedTasks(on target: PlanReminderTargetDay) -> Bool {
        !model.plannedTasks(on: day(for: target)).isEmpty
    }

    private var existingOnTarget: [PlanTask] {
        model.plannedTasks(on: targetDay)
    }

    private func effectiveDuration(for item: PlanDayDraftItem) -> Int {
        max(5, durationOverrides[item.id] ?? item.durationMinutes)
    }

    private var alreadyPlannedMinutes: Int {
        existingOnTarget
            .filter { !$0.isBreak }
            .reduce(0) { $0 + ($1.durationMinutes ?? PlanTask.defaultDuration) }
    }

    private var checkedMinutes: Int {
        draftItems
            .filter { selectedIDs.contains($0.id) && !$0.isBreak }
            .reduce(0) { $0 + effectiveDuration(for: $1) }
    }

    private var checkedStudyCount: Int {
        draftItems.filter { selectedIDs.contains($0.id) && !$0.isBreak }.count
    }

    private var checkedBreakCount: Int {
        draftItems.filter { selectedIDs.contains($0.id) && $0.isBreak }.count
    }

    private var totalPlannedMinutes: Int { alreadyPlannedMinutes + checkedMinutes }

    private var paceRequiredMinutes: Int? {
        model.currentProjection?.requiredDailyMinutes
    }

    private var videoGoal: Int { max(0, model.state.settings.dailyVideoGoal) }
    private var qbankGoal: Int { max(0, model.state.settings.dailyQBankGoal) }
    private var studyGoalMinutes: Int { max(0, model.state.settings.dailyStudyMinutes) }

    private var primaryTargetMinutes: Int {
        max(
            60,
            studyGoalMinutes > 0 ? studyGoalMinutes : (paceRequiredMinutes ?? 240)
        )
    }

    private var doneTodayCounts: (videos: Int, qbanks: Int) {
        guard isTodayTarget else { return (0, 0) }
        // Planning today: only work since today's study start counts, not the tail of yesterday's study day.
        let todayStart = Calendar.current.startOfDay(for: Date())
        let window = PlanMath.studyDayWindow(of: todayStart, studyStartMinutes: model.state.settings.studyStartMinutes)
        return PlanMath.today(model.state.progress, now: todayStart, window: window)
    }

    private var plannedVideoCount: Int {
        let existingUndone = existingOnTarget.filter {
            !$0.isBreak && !$0.isDone(in: model.state.progress) && ($0.kind == .video || ($0.isChapterTask && $0.kind == nil))
        }.count
        let checkedNew = draftItems.filter { item in
            selectedIDs.contains(item.id) && !item.isBreak && item.kind == .video
        }.count
        return doneTodayCounts.videos + existingUndone + checkedNew
    }

    private var plannedQBankCount: Int {
        let existingUndone = existingOnTarget.filter {
            !$0.isBreak && !$0.isDone(in: model.state.progress) && ($0.isQBankModuleTask || $0.kind == .qbank)
        }.count
        let checkedNew = draftItems.filter { item in
            selectedIDs.contains(item.id) && !item.isBreak && (item.qbankModuleID != nil || item.kind == .qbank)
        }.count
        return doneTodayCounts.qbanks + existingUndone + checkedNew
    }

    private var relevanceContext: (
        scheduledChapters: Set<String>,
        selectedDraftChapters: Set<String>,
        optionDraftChapters: Set<String>,
        activeScopes: Set<String>,
        usedQBankIDs: Set<String>,
        usedChapterIDs: Set<String>
    ) {
        var scheduled = Set(existingOnTarget.compactMap(\.chapterID))
        var selectedChapters = Set<String>()
        var optionChapters = Set<String>()
        var scopes = Set<String>()

        for task in existingOnTarget where !task.isBreak {
            if let cid = task.chapterID, let loc = model.state.syllabus.location(of: cid) {
                scopes.insert("\(loc.subject.id)|\(loc.system.id)")
            }
            if let qbID = task.qbankModuleID,
               let qLoc = model.state.syllabus.qbankLocation(of: qbID),
               let sid = qLoc.subject.resolvedSystemID(for: qLoc.module) {
                scopes.insert("\(qLoc.subject.id)|\(sid)")
            }
        }

        for item in draftItems where !item.isBreak {
            if let sID = item.subjectID, let sysID = item.systemID {
                scopes.insert("\(sID)|\(sysID)")
            }
            if case .carryOver = item.category {
                if let cid = item.chapterID { scheduled.insert(cid) }
            } else if let cid = item.chapterID {
                if selectedIDs.contains(item.id) {
                    selectedChapters.insert(cid)
                } else {
                    optionChapters.insert(cid)
                }
            }
        }

        let usedQBanks = Set(draftItems.compactMap(\.qbankModuleID))
            .union(existingOnTarget.compactMap(\.qbankModuleID))
        let usedChapters = scheduled.union(selectedChapters).union(optionChapters)
        return (scheduled, selectedChapters, optionChapters, scopes, usedQBanks, usedChapters)
    }

    private func chapterCardCount(_ ch: PlanChapter) -> Int? {
        guard !ch.allTags.isEmpty else { return 0 }
        return model.chapterCards[ch.id]?.total
    }

    private var missingCardCountChapters: [PlanChapter] {
        var seen = Set<String>()
        var out: [PlanChapter] = []
        func consider(_ ch: PlanChapter) {
            guard !ch.allTags.isEmpty,
                  model.chapterCards[ch.id] == nil,
                  seen.insert(ch.id).inserted else { return }
            out.append(ch)
        }
        for item in draftItems {
            guard let cid = item.chapterID,
                  let loc = model.state.syllabus.location(of: cid) else { continue }
            consider(loc.chapter)
            if let idx = loc.system.chapters.firstIndex(where: { $0.id == cid }),
               idx + 1 < loc.system.chapters.count {
                consider(loc.system.chapters[idx + 1])
            }
        }
        return out
    }

    private var missingCardCountKey: String {
        missingCardCountChapters.map(\.id).sorted().joined(separator: ",")
    }

    /// Previews exact free slots each checked draft item will receive on commit.
    private var previewSlotsByDraftID: [String: PlanSchedule.FreeSlot] {
        let checked = draftItems.filter { selectedIDs.contains($0.id) }
        guard !checked.isEmpty else { return [:] }

        var inputs: [PlanSchedule.PlanDaySlotInput] = []
        var excludedIDs: Set<String> = []
        for item in checked {
            inputs.append(
                PlanSchedule.PlanDaySlotInput(
                    id: item.id,
                    durationMinutes: effectiveDuration(for: item),
                    pinnedStartMinutes: pinnedStartOverrides[item.id]
                )
            )
            if case .carryOver(let taskID) = item.category {
                excludedIDs.insert(taskID)
            }
        }

        return PlanSchedule.slotPlanDayItems(
            inputs,
            day: targetDay,
            existingTasks: model.tasks.tasks,
            excludingTaskIDs: excludedIDs,
            studyStartMinutes: model.state.settings.studyStartMinutes,
            studyEndMinutes: model.state.settings.studyEndMinutes
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: AmgiSpacing.lg) {
                dayToggleHeader
                if !existingOnTarget.isEmpty {
                    viewModePicker
                }
                if showingExisting && !existingOnTarget.isEmpty {
                    existingPlanCard
                    existingActions
                } else {
                    capacityCard
                    if !existingOnTarget.isEmpty {
                        alreadyPlannedCard
                    }
                    checklistCard
                    commitButton
                }
            }
            .padding(AmgiSpacing.lg)
        }
        .background(palette.background)
        .navigationTitle("Plan Day")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingExisting = false
                    showAddTaskSheet = true
                } label: {
                    Label("Add Task", systemImage: "plus")
                }
            }
        }
        .sheet(item: $editingPlanned, onDismiss: refreshDraftKeepingSelection) { target in
            NavigationStack {
                TaskComposerView(model: model, target: target)
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showAddTaskSheet) {
            NavigationStack {
                PlanDayAddTaskSheet(
                    model: model,
                    draftItems: draftItems,
                    existingOnTarget: existingOnTarget,
                    scheduledChapters: relevanceContext.scheduledChapters,
                    selectedDraftChapters: relevanceContext.selectedDraftChapters,
                    optionDraftChapters: relevanceContext.optionDraftChapters,
                    activeScopes: relevanceContext.activeScopes,
                    onAdd: { item in
                        appendManualDraft(item)
                    }
                )
            }
        }
        .sheet(isPresented: $showBreakComposer) {
            NavigationStack {
                PlanDayBreakComposerSheet(
                    defaultDuration: model.state.settings.defaultBreakMinutes,
                    placementHint: breakPlacementHintText,
                    initialPinMinutes: suggestedBreakPinMinutes,
                    onConfirm: { title, duration, pinnedStartMinutes in
                        insertCustomBreak(title: title, duration: duration, pinnedStartMinutes: pinnedStartMinutes)
                    }
                )
            }
        }
        .sheet(item: $editingTarget) { editTarget in
            if let item = draftItems.first(where: { $0.id == editTarget.id }) {
                let idx = draftItems.firstIndex(where: { $0.id == editTarget.id }) ?? 0
                NavigationStack {
                    PlanDayEditItemSheet(
                        item: item,
                        currentDuration: effectiveDuration(for: item),
                        currentPinnedStart: pinnedStartOverrides[item.id],
                        previewSlotStart: previewSlotsByDraftID[item.id]?.startMinutes,
                        canMoveUp: idx > 0,
                        canMoveDown: idx + 1 < draftItems.count,
                        canRemove: item.isBreak || manuallyAddedIDs.contains(item.id),
                        onSave: { newTitle, newDuration, newPinnedStart in
                            applyItemEdit(
                                id: item.id,
                                title: newTitle,
                                duration: newDuration,
                                pinnedStart: newPinnedStart
                            )
                        },
                        onMoveUp: {
                            moveDraftItem(id: item.id, offset: -1)
                        },
                        onMoveDown: {
                            moveDraftItem(id: item.id, offset: 1)
                        },
                        onRemove: {
                            removeDraftItem(item)
                        }
                    )
                }
            }
        }
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            target = initialTarget
            showingExisting = false
            rebuildDraft()
        }
        .onChange(of: target) { _, _ in
            showingExisting = false
            rebuildDraft()
        }
        .task(id: missingCardCountKey) {
            let missing = missingCardCountChapters
            guard !missing.isEmpty else { return }
            await model.loadCardCounts(chapters: missing)
            if didInitialize {
                reconcileDraft()
            }
        }
        .onChange(of: model.chapterCards) { _, _ in
            guard didInitialize else { return }
            reconcileDraft()
        }
    }

    private var dayToggleHeader: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
            Picker("Plan for", selection: $target) {
                Text("Today").tag(PlanReminderTargetDay.today)
                Text("Tomorrow").tag(PlanReminderTargetDay.tomorrow)
            }
            .pickerStyle(.segmented)

            Text(targetDay.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                .amgiFont(.caption)
                .foregroundStyle(palette.textSecondary)
                .padding(.horizontal, AmgiSpacing.xs)
        }
    }

    // MARK: - What's already planned

    /// Switches between planning more of the day and looking at what's already planned.
    private var viewModePicker: some View {
        Picker("View", selection: $showingExisting.animation(AmgiMotion.quick)) {
            Text(isTodayTarget ? "Plan rest of day" : "Plan more").tag(false)
            Text(isTodayTarget ? "Today's plan" : "Tomorrow's plan").tag(true)
        }
        .pickerStyle(.segmented)
    }

    /// The day's existing tasks, shown checked above the suggestions so it's clear what's
    /// covered and where the free time starts.
    private var alreadyPlannedCard: some View {
        let tasks = existingOnTarget
        let study = tasks.filter { !$0.isBreak }
        let studyMinutes = study.reduce(0) { $0 + ($1.durationMinutes ?? PlanTask.defaultDuration) }
        let lastEnd = tasks.compactMap(\.endMinutes).max()
        var summary = "\(study.count) task\(study.count == 1 ? "" : "s") · \(durationLabel(studyMinutes))"
        if let lastEnd { summary += " · until \(PlanSettings.formatStudyMinute(lastEnd))" }

        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                Button {
                    withAnimation(AmgiMotion.quick) { alreadyPlannedExpanded.toggle() }
                } label: {
                    HStack(spacing: AmgiSpacing.sm) {
                        Text("Already planned")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Text(summary)
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textSecondary)
                            .multilineTextAlignment(.trailing)
                        Image(systemName: alreadyPlannedExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if alreadyPlannedExpanded {
                    ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                        if index > 0 { Divider() }
                        plannedCheckedRow(task)
                    }
                }
            }
        }
    }

    /// A planned task on this screen. The check unplans it (or marks a finished one not done);
    /// tapping the rest of the row edits it.
    private func plannedCheckedRow(_ task: PlanTask) -> some View {
        let done = model.isDone(task)
        return HStack(spacing: AmgiSpacing.md) {
            Button {
                uncheckPlanned(task)
            } label: {
                Image(systemName: task.isBreak ? "cup.and.saucer.fill" : "checkmark.circle.fill")
                    .foregroundStyle(task.isBreak ? FocusStyle.breakTeal : (done ? palette.positive : palette.accent))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(done ? "Mark \(task.title) not done" : "Remove \(task.title) from the plan")

            Button {
                editingPlanned = .edit(task)
            } label: {
                HStack(spacing: AmgiSpacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.title)
                            .strikethrough(done)
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(done ? palette.textTertiary : palette.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(existingTimeLabel(task))
                            .amgiFont(.micro, .monospacedDigits)
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer(minLength: AmgiSpacing.sm)
                    Text(durationLabel(task.durationMinutes ?? PlanTask.defaultDuration))
                        .amgiFont(.captionBold, .monospacedDigits)
                        .foregroundStyle(palette.textSecondary)
                    Image(systemName: "pencil")
                        .font(.caption)
                        .foregroundStyle(palette.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edit")
        }
        .padding(.vertical, 2)
    }

    /// Unchecking a planned task takes it off the calendar (it goes back to the suggestions);
    /// unchecking a finished one marks it not done. A running break is opened to edit instead.
    private func uncheckPlanned(_ task: PlanTask) {
        if task.isBreak && task.isBreakStarted && !model.isDone(task) {
            editingPlanned = .edit(task)
            return
        }
        Task {
            if model.isDone(task) {
                await model.toggleTask(task)
            } else {
                await model.deleteTask(task)
                model.toast = "Removed \(task.title) from the plan"
            }
            refreshDraftKeepingSelection()
        }
    }

    /// Rebuilds the suggestions after the calendar changed, keeping what you had checked.
    private func refreshDraftKeepingSelection() {
        guard didInitialize else { return }
        let kept = selectedIDs
        let manual = draftItems.filter { manuallyAddedIDs.contains($0.id) }
        rebuildDraft()
        draftItems.append(contentsOf: manual.filter { m in !draftItems.contains(where: { $0.id == m.id }) })
        manuallyAddedIDs = Set(manual.map(\.id))
        selectedIDs = kept.intersection(Set(draftItems.map(\.id)))
        reconcileDraft()
    }

    private var existingPlanCard: some View {
        let tasks = existingOnTarget
        let study = tasks.filter { !$0.isBreak }
        let doneCount = study.filter { model.isDone($0) }.count
        let studyMinutes = study.reduce(0) { $0 + ($1.durationMinutes ?? PlanTask.defaultDuration) }
        let breakCount = tasks.filter(\.isBreak).count
        var summary = "\(study.count) task\(study.count == 1 ? "" : "s") · \(durationLabel(studyMinutes))"
        if doneCount > 0 { summary += " · \(doneCount) done" }
        if breakCount > 0 { summary += " · \(breakCount) break\(breakCount == 1 ? "" : "s")" }

        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                HStack {
                    Text(isTodayTarget ? "Today's plan" : "Tomorrow's plan")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Text(summary)
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                        .multilineTextAlignment(.trailing)
                }
                ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                    if index > 0 { Divider() }
                    existingRow(task)
                }
            }
        }
    }

    private func existingRow(_ task: PlanTask) -> some View {
        let done = model.isDone(task)
        let iconName = done ? "checkmark.circle.fill" : (task.isBreak ? "cup.and.saucer.fill" : "circle")
        let iconColor: Color = done ? palette.positive : (task.isBreak ? FocusStyle.breakTeal : palette.textTertiary)
        return HStack(spacing: AmgiSpacing.md) {
            Button {
                if task.isBreak && !done {
                    editingPlanned = .edit(task)
                } else {
                    Task { await model.toggleTask(task) }
                }
            } label: {
                Image(systemName: iconName)
                    .foregroundStyle(iconColor)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                editingPlanned = .edit(task)
            } label: {
                HStack(spacing: AmgiSpacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.title)
                            .strikethrough(done)
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(done ? palette.textTertiary : palette.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(existingTimeLabel(task))
                            .amgiFont(.micro, .monospacedDigits)
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer(minLength: AmgiSpacing.sm)
                    Text(durationLabel(task.durationMinutes ?? PlanTask.defaultDuration))
                        .amgiFont(.captionBold, .monospacedDigits)
                        .foregroundStyle(palette.textSecondary)
                    Image(systemName: "pencil")
                        .font(.caption)
                        .foregroundStyle(palette.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
    }

    private func existingTimeLabel(_ task: PlanTask) -> String {
        var label: String
        if let start = task.startMinutes, let end = task.endMinutes {
            label = "\(PlanSettings.formatStudyMinute(start)) – \(PlanSettings.formatStudyMinute(end))"
        } else {
            label = "No time set"
        }
        if task.isBreak && !model.isDone(task) {
            label += task.isBreakStarted ? " · running" : " · start it when you sit down"
        }
        return label
    }

    private var existingActions: some View {
        VStack(spacing: AmgiSpacing.sm) {
            Button {
                withAnimation(AmgiMotion.quick) { showingExisting = false }
            } label: {
                Text(isTodayTarget ? "Plan the rest of the day" : "Add more tasks")
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.background)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Capsule().fill(palette.accent))
            }
            .buttonStyle(.plain)

            if isTodayTarget {
                Button {
                    Task { _ = await model.rebalanceRestOfDay() }
                } label: {
                    Label("Rebalance rest of day", systemImage: "arrow.triangle.2.circlepath")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(Capsule().fill(palette.surfaceElevated))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var capacityCard: some View {
        let ratio = Double(totalPlannedMinutes) / Double(max(1, primaryTargetMinutes))
        let videosMet = videoGoal == 0 || plannedVideoCount >= videoGoal
        let qbanksMet = qbankGoal == 0 || plannedQBankCount >= qbankGoal
        let studyMet = studyGoalMinutes == 0 || totalPlannedMinutes >= studyGoalMinutes
        let allGoalsMet = (videoGoal > 0 || qbankGoal > 0 || studyGoalMinutes > 0) && videosMet && qbanksMet && studyMet

        let barColor: Color = if ratio > 1.25 {
            palette.warning
        } else if allGoalsMet || ratio >= 0.75 {
            palette.positive
        } else {
            palette.accent
        }
        let statusLabel: String = if ratio > 1.25 {
            "Heavy load"
        } else if allGoalsMet {
            "Goals met"
        } else if ratio >= 0.75 {
            "On target"
        } else {
            "Under goal"
        }

        let targetSummaryText: String = {
            if studyGoalMinutes > 0, let pace = paceRequiredMinutes, pace > 0, abs(pace - studyGoalMinutes) >= 15 {
                return "Goal \(durationLabel(studyGoalMinutes)) · Pace \(durationLabel(pace))"
            }
            if studyGoalMinutes > 0 {
                return "\(durationLabel(studyGoalMinutes)) daily goal"
            }
            return "\(durationLabel(primaryTargetMinutes)) pace needed"
        }()

        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                HStack {
                    Text("Daily Goals & Load")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Text(statusLabel)
                        .amgiFont(.captionBold)
                        .foregroundStyle(barColor)
                }

                if videoGoal > 0 || qbankGoal > 0 || studyGoalMinutes > 0 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AmgiSpacing.xs) {
                            if videoGoal > 0 {
                                goalChip(
                                    label: "\(plannedVideoCount)/\(videoGoal) videos",
                                    symbol: "play.rectangle.fill",
                                    met: videosMet,
                                    accent: palette.accent
                                )
                            }
                            if qbankGoal > 0 {
                                goalChip(
                                    label: "\(plannedQBankCount)/\(qbankGoal) QBanks",
                                    symbol: "checklist",
                                    met: qbanksMet,
                                    accent: palette.warning
                                )
                            }
                            if studyGoalMinutes > 0 {
                                goalChip(
                                    label: "\(durationLabel(totalPlannedMinutes))/\(durationLabel(studyGoalMinutes))",
                                    symbol: "clock.fill",
                                    met: studyMet,
                                    accent: palette.info
                                )
                            }
                        }
                    }
                }

                HStack {
                    Text("\(durationLabel(totalPlannedMinutes)) planned")
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Text(targetSummaryText)
                        .foregroundStyle(palette.textSecondary)
                }
                .amgiFont(.caption, .monospacedDigits)

                PlanBar(value: min(1, ratio), color: barColor, height: 8)

                if alreadyPlannedMinutes > 0 || (isTodayTarget && (doneTodayCounts.videos + doneTodayCounts.qbanks) > 0) {
                    let parts: [String] = [
                        alreadyPlannedMinutes > 0 ? "\(durationLabel(alreadyPlannedMinutes)) already on calendar" : nil,
                        (isTodayTarget && (doneTodayCounts.videos + doneTodayCounts.qbanks) > 0)
                            ? "\(doneTodayCounts.videos)v · \(doneTodayCounts.qbanks)q done today"
                            : nil,
                    ].compactMap { $0 }
                    Text("Includes \(parts.joined(separator: " and ")).")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textTertiary)
                }
            }
        }
    }

    private func goalChip(label: String, symbol: String, met: Bool, accent: Color) -> some View {
        let color = met ? palette.positive : accent
        return Label(label, systemImage: met ? "checkmark.circle.fill" : symbol)
            .amgiFont(.micro, .monospacedDigits)
            .foregroundStyle(color)
            .padding(.horizontal, AmgiSpacing.sm)
            .padding(.vertical, 5)
            .background(Capsule().fill(color.opacity(0.14)))
    }

    private var checklistCard: some View {
        let previews = previewSlotsByDraftID
        let headerSummary: String = {
            if checkedStudyCount == 0 && checkedBreakCount == 0 {
                if !existingOnTarget.isEmpty { return isTodayTarget ? "Plan the rest of the day" : "Plan more" }
                return isTodayTarget ? "Plan today" : "Plan tomorrow"
            }
            var parts: [String] = []
            if checkedStudyCount > 0 {
                parts.append("\(checkedStudyCount) task\(checkedStudyCount == 1 ? "" : "s") · \(durationLabel(checkedMinutes))")
            }
            if checkedBreakCount > 0 {
                parts.append("\(checkedBreakCount) break\(checkedBreakCount == 1 ? "" : "s")")
            }
            return parts.joined(separator: " + ")
        }()

        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack {
                    Text(headerSummary)
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    if !draftItems.isEmpty {
                        Button(selectedIDs.count == draftItems.count ? "Deselect all" : "Select all") {
                            withAnimation(AmgiMotion.quick) {
                                if selectedIDs.count == draftItems.count {
                                    selectedIDs.removeAll()
                                } else {
                                    selectedIDs = Set(draftItems.map(\.id))
                                }
                                reconcileDraft()
                            }
                        }
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.link)
                    }
                }

                if draftItems.isEmpty {
                    Text("Everything due or up next is already scheduled. Tap Add Task or Break below to build today.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                } else {
                    VStack(spacing: AmgiSpacing.xs) {
                        ForEach(draftItems) { item in
                            draftRow(item, slot: previews[item.id])
                        }
                    }
                }

                Button {
                    withAnimation(AmgiMotion.quick) { showMoreOptions.toggle() }
                    refreshDraftKeepingSelection()
                } label: {
                    Label(
                        showMoreOptions ? "Fewer options" : "More options",
                        systemImage: showMoreOptions ? "chevron.up.circle" : "plus.circle"
                    )
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.link)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(
                        RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                            .fill(palette.surfaceElevated)
                    )
                }
                .buttonStyle(.plain)

                HStack(spacing: AmgiSpacing.sm) {
                    Button {
                        showBreakComposer = true
                    } label: {
                        Label("Break", systemImage: "cup.and.saucer.fill")
                            .amgiFont(.captionBold)
                            .foregroundStyle(FocusStyle.breakTeal)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(
                                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                                    .fill(FocusStyle.breakTeal.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        showAddTaskSheet = true
                    } label: {
                        Label("Add Task…", systemImage: "text.badge.plus")
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.link)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(
                                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                                    .fill(palette.surfaceElevated)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func draftRow(_ item: PlanDayDraftItem, slot: PlanSchedule.FreeSlot?) -> some View {
        let checked = selectedIDs.contains(item.id)
        let dur = effectiveDuration(for: item)
        let pinnedMin = pinnedStartOverrides[item.id]
        let tagColor: Color = if item.isBreak {
            FocusStyle.breakTeal
        } else {
            item.subjectTagID.flatMap { model.color(for: model.subjectTags[$0]) } ?? palette.accent
        }
        let swapChoices = item.isBreak ? [] : qbankAlternatives(for: item)
        let isTargeted = dragTargetID == item.id

        let rowFill: Color = if item.isBreak {
            checked ? FocusStyle.breakTeal.opacity(0.10) : palette.surfaceElevated
        } else {
            palette.surfaceElevated
        }

        let durationPillLabel: String = {
            if let pinnedMin {
                return "\(PlanSettings.formatStudyMinute(pinnedMin)) · \(dur)m"
            }
            if checked, let slot {
                return "\(PlanSettings.formatStudyMinute(slot.startMinutes)) · \(dur)m"
            }
            return "\(dur)m"
        }()

        return HStack(spacing: AmgiSpacing.xs) {
            Button {
                toggleSelection(for: item)
            } label: {
                HStack(spacing: AmgiSpacing.sm) {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .amgiFont(.cardTitle)
                        .foregroundStyle(checked ? tagColor : palette.textTertiary)
                        .frame(width: 28, height: 28)

                    VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
                        HStack(spacing: AmgiSpacing.xs) {
                            if item.isBreak {
                                Image(systemName: "cup.and.saucer.fill")
                                    .amgiFont(.micro)
                                    .foregroundStyle(FocusStyle.breakTeal)
                            }
                            Text(item.title)
                                .amgiFont(.bodyEmphasis)
                                .foregroundStyle(palette.textPrimary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                        }

                        if let slot, checked {
                            let endMin = slot.startMinutes + slot.durationMinutes
                            let slotTime = "\(PlanSettings.formatStudyMinute(slot.startMinutes)) – \(PlanSettings.formatStudyMinute(endMin))"
                            let prefix = pinnedMin != nil ? "Pinned · " : "Slot: "
                            Text(
                                Calendar.current.isDate(slot.day, inSameDayAs: targetDay)
                                    ? "\(prefix)\(slotTime)"
                                    : "Rolls to \(slot.day.formatted(.dateTime.weekday(.abbreviated))) \(slotTime)"
                            )
                            .amgiFont(.micro, .monospacedDigits)
                            .foregroundStyle(item.isBreak ? FocusStyle.breakTeal : palette.link)
                        } else {
                            Text(item.subtitle)
                                .amgiFont(.micro)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(2)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !swapChoices.isEmpty {
                Menu {
                    ForEach(swapChoices) { cand in
                        Button {
                            swapQBankModule(from: item, to: cand)
                        } label: {
                            let qText = cand.module.questionCount > 0 ? " (\(cand.module.questionCount) Qs)" : ""
                            let rText = cand.reasonLabel.map { " · \($0)" } ?? " · \(cand.systemName)"
                            Text("\(cand.module.title)\(qText)\(rText)")
                        }
                    }
                } label: {
                    Text("Swap")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.link)
                        .padding(.horizontal, AmgiSpacing.xs)
                        .frame(minHeight: 36)
                }
            }

            Button {
                editingTarget = PlanDayEditTarget(id: item.id)
            } label: {
                HStack(spacing: AmgiSpacing.xxs) {
                    if pinnedMin != nil {
                        Image(systemName: "pin.fill")
                            .amgiFont(.micro)
                    }
                    Text(durationPillLabel)
                        .amgiFont(.micro, .monospacedDigits)
                }
                .foregroundStyle(pinnedMin != nil ? palette.accent : palette.textSecondary)
                .padding(.horizontal, AmgiSpacing.sm)
                .padding(.vertical, AmgiSpacing.xs + 2)
                .background(
                    Capsule()
                        .fill(palette.surface)
                        .overlay(
                            Capsule().strokeBorder(
                                pinnedMin != nil ? palette.accent.opacity(0.45) : palette.border,
                                lineWidth: 1
                            )
                        )
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit time and duration for \(item.title)")

            Image(systemName: "line.3.horizontal")
                .amgiFont(.caption)
                .foregroundStyle(palette.textTertiary)
                .frame(width: 22, height: 32)
        }
        .padding(AmgiSpacing.sm)
        .background(
            RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous)
                .fill(rowFill)
                .overlay(
                    RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous)
                        .strokeBorder(
                            isTargeted ? palette.accent : (item.isBreak ? FocusStyle.breakTeal.opacity(0.28) : palette.border.opacity(0.0)),
                            lineWidth: isTargeted ? 1.5 : 1
                        )
                )
        )
        .draggable(item.id)
        .dropDestination(for: String.self) { droppedIDs, _ in
            dragTargetID = nil
            guard let sourceID = droppedIDs.first, sourceID != item.id else { return false }
            moveDraftItem(fromID: sourceID, toID: item.id)
            return true
        } isTargeted: { targeted in
            dragTargetID = targeted ? item.id : (dragTargetID == item.id ? nil : dragTargetID)
        }
    }

    private var commitButton: some View {
        let totalSelected = selectedIDs.count
        let labelText: String = {
            if totalSelected == 0 {
                return "Select items to schedule"
            }
            if checkedStudyCount > 0 && checkedBreakCount > 0 {
                return "Place \(checkedStudyCount) Task\(checkedStudyCount == 1 ? "" : "s") & \(checkedBreakCount) Break\(checkedBreakCount == 1 ? "" : "s")"
            }
            return "Place \(totalSelected) Item\(totalSelected == 1 ? "" : "s") on Calendar"
        }()

        return Button {
            commit()
        } label: {
            Text(labelText)
                .amgiFont(.bodyEmphasis)
                .foregroundStyle(totalSelected == 0 ? palette.textTertiary : palette.background)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Capsule().fill(totalSelected == 0 ? palette.surfaceElevated : palette.accent))
        }
        .buttonStyle(.plain)
        .disabled(totalSelected == 0)
    }

    // MARK: - Actions & Real-Time Adaptive Reconciliation

    private var breakPlacementHintText: String {
        let idx = PlanMath.recommendedBreakInsertIndex(in: draftItems, selectedIDs: selectedIDs)
        let previous = draftItems.prefix(idx).last(where: { selectedIDs.contains($0.id) && !$0.isBreak })
        if let previous {
            return "Slots right after \"\(previous.title)\" (latest checked task)."
        }
        return "Appends a calm break block after your checked tasks."
    }

    private var suggestedBreakPinMinutes: Int {
        let previews = previewSlotsByDraftID
        let idx = PlanMath.recommendedBreakInsertIndex(in: draftItems, selectedIDs: selectedIDs)
        if let prev = draftItems.prefix(idx).last(where: { selectedIDs.contains($0.id) }),
           let slot = previews[prev.id] {
            return slot.startMinutes + slot.durationMinutes
        }
        return max(model.state.settings.studyStartMinutes, 12 * 60)
    }

    private func rebuildDraft() {
        let base = PlanMath.planDayBaseDraft(
            targetDay: targetDay,
            state: model.state,
            tasks: model.tasks,
            tags: model.subjectTags,
            cardsDue: model.cards.total,
            chapterHasCards: { ch in model.hasCards(ch) ?? (!ch.allTags.isEmpty) },
            chapterCardCount: chapterCardCount,
            extended: showMoreOptions
        )
        draftItems = base
        selectedIDs = Set(base.filter(\.isSelectedByDefault).map(\.id))
        manuallyAddedIDs.removeAll()
        dynamicItemIDs.removeAll()
        editedItemIDs.removeAll()
        durationOverrides.removeAll()
        pinnedStartOverrides.removeAll()
        suppressedAutoBreakAfterIDs.removeAll()
        reconcileDraft()
    }

    private func toggleSelection(for item: PlanDayDraftItem) {
        withAnimation(AmgiMotion.quick) {
            if selectedIDs.contains(item.id) {
                selectedIDs.remove(item.id)
                if case .breakBlock(let isAuto) = item.category, isAuto {
                    let prefix = "autobreak-after-"
                    if item.id.hasPrefix(prefix) {
                        suppressedAutoBreakAfterIDs.insert(String(item.id.dropFirst(prefix.count)))
                    }
                }
            } else {
                selectedIDs.insert(item.id)
            }
            reconcileDraft()
        }
    }

    private func reconcileDraft() {
        // 1. Strip transient auto-breaks and unselected, unedited dynamic items, and refresh
        // flashcard durations (30s/card) once Anki card counts finish loading.
        var kept: [PlanDayDraftItem] = []
        for var item in draftItems {
            if case .breakBlock(let isAuto) = item.category, isAuto {
                continue
            }
            if dynamicItemIDs.contains(item.id)
                && !selectedIDs.contains(item.id)
                && !editedItemIDs.contains(item.id)
                && !manuallyAddedIDs.contains(item.id) {
                continue
            }
            if item.kind == .flashcards,
               let cid = item.chapterID,
               durationOverrides[item.id] == nil,
               !editedItemIDs.contains(item.id),
               let loc = model.state.syllabus.location(of: cid),
               let count = chapterCardCount(loc.chapter) {
                if count == 0
                    && dynamicItemIDs.contains(item.id)
                    && !selectedIDs.contains(item.id)
                    && !manuallyAddedIDs.contains(item.id) {
                    continue
                }
                if count > 0 {
                    let computedDur = PlanMath.estimatedFlashcardsMinutes(cardCount: count)
                    item.durationMinutes = computedDur
                    item.subtitle = "\(loc.subject.name) › \(loc.system.name) · \(count) cards · \(computedDur)m"
                }
            }
            if let overrideDur = durationOverrides[item.id] {
                item.durationMinutes = overrideDur
            }
            kept.append(item)
        }

        // 2. Compute current adaptive follow-ups from checked lectures
        var selectedLectureIDs = kept.compactMap { item -> String? in
            guard selectedIDs.contains(item.id), !item.isBreak, item.kind == .video else { return nil }
            return item.chapterID
        }
        // Lectures already on the day's calendar count as chosen, so planning the rest of the day
        // offers their follow-ups (flashcards, QBank) and the next lecture straight away, and
        // checking another lecture adds its follow-ups on top.
        for task in existingOnTarget where !task.isBreak {
            let isLecture = task.kind == .video || (task.isChapterTask && task.kind == nil)
            if isLecture, let cid = task.chapterID, !selectedLectureIDs.contains(cid) {
                selectedLectureIDs.append(cid)
            }
        }
        let scheduledChapterIDs = Set(existingOnTarget.compactMap(\.chapterID))
        var existingChapterKindKeys = Set(kept.compactMap { item -> String? in
            guard let cid = item.chapterID, let k = item.kind else { return nil }
            return "\(cid)|\(k.rawValue)"
        })
        for task in existingOnTarget {
            if let cid = task.chapterID, let k = task.kind {
                existingChapterKindKeys.insert("\(cid)|\(k.rawValue)")
            }
        }
        let existingQBankIDs = Set(kept.compactMap(\.qbankModuleID))
            .union(existingOnTarget.compactMap(\.qbankModuleID))

        var activeScopes = relevanceContext.activeScopes
        for cid in selectedLectureIDs {
            if let loc = model.state.syllabus.location(of: cid) {
                activeScopes.insert("\(loc.subject.id)|\(loc.system.id)")
            }
        }

        let followUps = PlanMath.planDayAdaptiveFollowUps(
            in: model.state,
            alreadyScheduledChapterIDs: scheduledChapterIDs,
            selectedLectureChapterIDs: selectedLectureIDs,
            existingDraftChapterKindKeys: existingChapterKindKeys,
            existingDraftQBankIDs: existingQBankIDs,
            activeSystemKeys: activeScopes,
            tags: model.subjectTags,
            chapterHasCards: { ch in model.hasCards(ch) ?? (!ch.allTags.isEmpty) },
            chapterCardCount: chapterCardCount
        )

        var newDynamicIDs = dynamicItemIDs.intersection(Set(kept.map(\.id)))
        for var followUp in followUps where !kept.contains(where: { $0.id == followUp.id }) {
            if let overrideDur = durationOverrides[followUp.id] {
                followUp.durationMinutes = overrideDur
            }
            kept.append(followUp)
            newDynamicIDs.insert(followUp.id)
        }
        dynamicItemIDs = newDynamicIDs

        // 3. Reconcile >=90m auto-breaks inline
        let reconciled = PlanMath.reconcileAutoBreaks(
            items: kept,
            selectedIDs: selectedIDs,
            defaultBreakMinutes: model.state.settings.defaultBreakMinutes,
            suppressedAutoBreakAfterIDs: suppressedAutoBreakAfterIDs
        )
        let resolvedItems = reconciled.items.map { item in
            var copy = item
            if let overrideDur = durationOverrides[item.id] {
                copy.durationMinutes = overrideDur
            }
            return copy
        }
        if draftItems != resolvedItems {
            draftItems = resolvedItems
        }
        if selectedIDs != reconciled.selectedIDs {
            selectedIDs = reconciled.selectedIDs
        }
    }

    private func appendManualDraft(_ item: PlanDayDraftItem) {
        withAnimation(AmgiMotion.quick) {
            if !draftItems.contains(where: { $0.id == item.id }) {
                draftItems.append(item)
                manuallyAddedIDs.insert(item.id)
            }
            selectedIDs.insert(item.id)
            reconcileDraft()
        }
    }

    private func insertCustomBreak(title: String, duration: Int, pinnedStartMinutes: Int?) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? "Break" : trimmed
        let clampedDur = max(5, min(90, duration))

        if clampedDur != model.state.settings.defaultBreakMinutes {
            var updated = model.state.settings
            updated.defaultBreakMinutes = clampedDur
            Task { await model.saveSettings(updated) }
        }

        let id = "break-\(UUID().uuidString)"
        let item = PlanDayDraftItem(
            id: id,
            title: label,
            subtitle: "Break · \(clampedDur)m",
            durationMinutes: clampedDur,
            subjectTagID: nil,
            chapterID: nil,
            qbankModuleID: nil,
            kind: nil,
            category: .breakBlock(isAuto: false),
            isSelectedByDefault: true
        )

        withAnimation(AmgiMotion.quick) {
            let insertIndex = min(
                draftItems.count,
                max(0, PlanMath.recommendedBreakInsertIndex(in: draftItems, selectedIDs: selectedIDs))
            )
            draftItems.insert(item, at: insertIndex)
            selectedIDs.insert(id)
            manuallyAddedIDs.insert(id)
            editedItemIDs.insert(id)
            durationOverrides[id] = clampedDur
            if let pinnedStartMinutes {
                pinnedStartOverrides[id] = pinnedStartMinutes
            }
            reconcileDraft()
        }
    }

    private func applyItemEdit(id: String, title: String, duration: Int, pinnedStart: Int?) {
        let clampedDur = max(5, min(240, duration))
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        withAnimation(AmgiMotion.quick) {
            if let idx = draftItems.firstIndex(where: { $0.id == id }) {
                if !trimmedTitle.isEmpty {
                    draftItems[idx].title = trimmedTitle
                }
                if case .breakBlock(true) = draftItems[idx].category {
                    // Promote edited auto-break to persistent custom break so edits stick
                    draftItems[idx].category = .breakBlock(isAuto: false)
                    draftItems[idx].subtitle = "Custom break · \(clampedDur)m"
                }
                draftItems[idx].durationMinutes = clampedDur
            }
            durationOverrides[id] = clampedDur
            if let pinnedStart {
                pinnedStartOverrides[id] = pinnedStart
            } else {
                pinnedStartOverrides.removeValue(forKey: id)
            }
            editedItemIDs.insert(id)
            selectedIDs.insert(id)
            reconcileDraft()
        }
    }

    private func moveDraftItem(fromID: String, toID: String) {
        guard let fromIndex = draftItems.firstIndex(where: { $0.id == fromID }),
              let toIndex = draftItems.firstIndex(where: { $0.id == toID }),
              fromIndex != toIndex else { return }
        withAnimation(AmgiMotion.quick) {
            var moving = draftItems.remove(at: fromIndex)
            if case .breakBlock(true) = moving.category {
                moving.category = .breakBlock(isAuto: false)
                moving.subtitle = "Custom break · \(effectiveDuration(for: moving))m"
            }
            editedItemIDs.insert(moving.id)
            draftItems.insert(moving, at: toIndex)
            reconcileDraft()
        }
    }

    private func moveDraftItem(id: String, offset: Int) {
        guard let fromIndex = draftItems.firstIndex(where: { $0.id == id }) else { return }
        let targetIndex = max(0, min(draftItems.count - 1, fromIndex + offset))
        guard targetIndex != fromIndex else { return }
        withAnimation(AmgiMotion.quick) {
            var moving = draftItems.remove(at: fromIndex)
            if case .breakBlock(true) = moving.category {
                moving.category = .breakBlock(isAuto: false)
                moving.subtitle = "Custom break · \(effectiveDuration(for: moving))m"
            }
            editedItemIDs.insert(moving.id)
            draftItems.insert(moving, at: targetIndex)
            reconcileDraft()
        }
    }

    private func removeDraftItem(_ item: PlanDayDraftItem) {
        withAnimation(AmgiMotion.quick) {
            if case .breakBlock(true) = item.category {
                let prefix = "autobreak-after-"
                if item.id.hasPrefix(prefix) {
                    suppressedAutoBreakAfterIDs.insert(String(item.id.dropFirst(prefix.count)))
                }
            }
            draftItems.removeAll { $0.id == item.id }
            selectedIDs.remove(item.id)
            manuallyAddedIDs.remove(item.id)
            editedItemIDs.remove(item.id)
            durationOverrides.removeValue(forKey: item.id)
            pinnedStartOverrides.removeValue(forKey: item.id)
            reconcileDraft()
        }
    }

    private func qbankAlternatives(for item: PlanDayDraftItem) -> [RankedQBankCandidate] {
        guard case .systemQBank(let subjectID, _, let moduleID, _) = item.category else {
            return []
        }
        let ctx = relevanceContext
        var usedIDs = ctx.usedQBankIDs
        usedIDs.insert(moduleID)
        let candidates = PlanMath.relevantQBankCandidates(
            in: model.state,
            scheduledChapterIDs: ctx.scheduledChapters,
            selectedDraftChapterIDs: ctx.selectedDraftChapters,
            optionDraftChapterIDs: ctx.optionDraftChapters,
            activeSystemKeys: ctx.activeScopes,
            excludeModuleIDs: usedIDs,
            includeUnrelated: true
        )
        let sameSubject = candidates.filter { $0.subjectID == subjectID }
        let otherSubjects = candidates.filter { $0.subjectID != subjectID && $0.relevance >= .partialWatchedOrPlanned }
        return Array((sameSubject + otherSubjects).prefix(14))
    }

    private func swapQBankModule(from oldItem: PlanDayDraftItem, to cand: RankedQBankCandidate) {
        guard let idx = draftItems.firstIndex(where: { $0.id == oldItem.id }) else {
            return
        }
        let mod = cand.module
        let duration = PlanMath.estimatedQBankMinutes(
            for: mod,
            fallbackMinutesPerChapter: model.state.settings.calculatorQBankMinutesPerChapter
        )
        let reasonText = cand.reasonLabel.map { " · \($0)" } ?? ""
        let countText = mod.questionCount > 0 ? " · \(mod.questionCount) MCQs" : ""
        let replacement = PlanDayDraftItem(
            id: "sysqbank-\(mod.id)",
            title: PlanTask.qbankModuleTitle(mod.title),
            subtitle: "\(cand.subjectName) › \(cand.systemName)\(reasonText)\(countText) · \(duration)m",
            durationMinutes: duration,
            subjectTagID: model.subjectTags.tag(forSubjectName: cand.subjectName)?.id ?? oldItem.subjectTagID,
            chapterID: nil,
            qbankModuleID: mod.id,
            subjectID: cand.subjectID,
            systemID: cand.systemID,
            kind: .qbank,
            category: .systemQBank(
                subjectID: cand.subjectID,
                systemID: cand.systemID,
                moduleID: mod.id,
                questionCount: mod.questionCount
            ),
            isSelectedByDefault: oldItem.isSelectedByDefault
        )
        let wasSelected = selectedIDs.remove(oldItem.id) != nil
        let wasManual = manuallyAddedIDs.remove(oldItem.id) != nil
        draftItems[idx] = replacement
        if wasSelected {
            selectedIDs.insert(replacement.id)
        }
        if wasManual {
            manuallyAddedIDs.insert(replacement.id)
        }
        editedItemIDs.insert(replacement.id)
        reconcileDraft()
    }

    private func commit() {
        let chosen = draftItems.filter { selectedIDs.contains($0.id) }
        guard !chosen.isEmpty else { return }

        var entries: [PlanDayCommitEntry] = []
        for item in chosen {
            let dur = effectiveDuration(for: item)
            let pinned = pinnedStartOverrides[item.id]
            switch item.category {
            case .carryOver(let taskID):
                if let existing = model.tasks.tasks.first(where: { $0.id == taskID }) {
                    entries.append(
                        .carryOver(
                            PlanDayCarryOverInput(
                                task: existing,
                                durationMinutes: dur,
                                pinnedStartMinutes: pinned
                            )
                        )
                    )
                }
            default:
                entries.append(
                    .new(
                        PlanDayNewTaskInput(
                            title: item.title,
                            durationMinutes: dur,
                            subjectTagID: item.subjectTagID,
                            chapterID: item.chapterID,
                            qbankModuleID: item.qbankModuleID,
                            kind: item.kind,
                            pinnedStartMinutes: pinned,
                            isBreak: item.isBreak
                        )
                    )
                )
            }
        }

        guard !entries.isEmpty else { return }
        let destination = targetDay
        Task {
            await model.commitPlanDay(targetDay: destination, entries: entries)
        }
        dismiss()
    }

    private func durationLabel(_ minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        if h == 0 { return "\(m)m" }
        if m == 0 { return "\(h)h" }
        return "\(h)h \(m)m"
    }
}

// MARK: - Add Task Sheet inside Plan Day

private struct PlanDayAddTaskSheet: View {
    enum AddTab: String, CaseIterable, Identifiable {
        case lectures = "Lectures"
        case qbank = "QBank"
        case custom = "Custom"
        var id: String { rawValue }
    }

    let model: PlanModel
    let draftItems: [PlanDayDraftItem]
    let existingOnTarget: [PlanTask]
    let scheduledChapters: Set<String>
    let selectedDraftChapters: Set<String>
    let optionDraftChapters: Set<String>
    let activeScopes: Set<String>
    let onAdd: (PlanDayDraftItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var tab: AddTab = .lectures
    @State private var selectedSubjectID: String = ""
    @State private var selectedQBankSubjectID: String = ""
    @State private var lectureKind: PlanItemKind = .video
    @State private var searchText = ""

    // Custom task state
    @State private var customTitle = ""
    @State private var customTagID: String?
    @State private var customKind: PlanItemKind?
    @State private var customDuration = 45
    @State private var justAddedIDs: Set<String> = []

    private static let durationPresets = [15, 30, 45, 60, 90, 120]

    private var subjects: [PlanSubject] { model.state.syllabus.subjects }
    private var qbankSubjects: [PlanSubject] { subjects.filter(\.usesIndependentQBank) }

    private var existingChapterKindKeys: Set<String> {
        let onCal = existingOnTarget.compactMap { t -> String? in
            guard let cid = t.chapterID, let k = t.kind else { return nil }
            return "\(cid)|\(k.rawValue)"
        }
        let inDraft = draftItems.compactMap { d -> String? in
            guard let cid = d.chapterID, let k = d.kind else { return nil }
            return "\(cid)|\(k.rawValue)"
        }
        return Set(onCal + inDraft)
    }

    private var existingQBankIDs: Set<String> {
        Set(existingOnTarget.compactMap(\.qbankModuleID))
            .union(draftItems.compactMap(\.qbankModuleID))
    }

    private var activeSubject: PlanSubject? {
        subjects.first { $0.id == selectedSubjectID } ?? subjects.first
    }

    private var activeQBankSubject: PlanSubject? {
        qbankSubjects.first { $0.id == selectedQBankSubjectID } ?? qbankSubjects.first
    }

    var body: some View {
        Form {
            Section {
                Picker("Add Type", selection: $tab) {
                    ForEach(AddTab.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            switch tab {
            case .lectures:
                lecturesContent
            case .qbank:
                qbankContent
            case .custom:
                customContent
            }
        }
        .searchable(text: $searchText, prompt: tab == .qbank ? "Filter QBank modules" : "Filter lectures")
        .navigationTitle("Add to Plan Day")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .onAppear {
            if selectedSubjectID.isEmpty {
                selectedSubjectID = PlanMath.nextPerSystem(in: model.state).first?.subjectID ?? subjects.first?.id ?? ""
            }
            if selectedQBankSubjectID.isEmpty {
                selectedQBankSubjectID = qbankSubjects.first?.id ?? ""
            }
        }
        .task(id: "\(selectedSubjectID)|\(lectureKind.rawValue)") {
            guard lectureKind == .flashcards, let subject = activeSubject else { return }
            let missing = subject.systems.flatMap(\.chapters).filter { !$0.allTags.isEmpty && model.chapterCards[$0.id] == nil }
            guard !missing.isEmpty else { return }
            await model.loadCardCounts(chapters: missing)
        }
    }

    @ViewBuilder
    private var lecturesContent: some View {
        if subjects.isEmpty {
            Section {
                Text("No subjects loaded yet.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            }
        } else {
            Section {
                Picker("Subject", selection: $selectedSubjectID) {
                    ForEach(subjects) { s in
                        Text(s.name).tag(s.id)
                    }
                }
                Picker("Step", selection: $lectureKind) {
                    Text("Video").tag(PlanItemKind.video)
                    Text("Notes Revision").tag(PlanItemKind.notes)
                    Text("Flashcards").tag(PlanItemKind.flashcards)
                }
            }

            if let subject = activeSubject {
                let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                ForEach(subject.systems) { system in
                    let chapters = system.chapters.filter { ch in
                        q.isEmpty
                            || ch.name.localizedCaseInsensitiveContains(q)
                            || system.name.localizedCaseInsensitiveContains(q)
                    }
                    if !chapters.isEmpty {
                        Section(system.name) {
                            ForEach(chapters) { ch in
                                lectureRow(ch, subject: subject, system: system)
                            }
                        }
                    }
                }
            }
        }
    }

    private func estimatedLectureDuration(for chapter: PlanChapter, cardCount: Int?) -> Int {
        switch lectureKind {
        case .video:
            return model.state.videoDurations[chapter.id]
                .map { model.state.settings.suggestedVideoMinutes(forRawMinutes: $0) } ?? 45
        case .qbank:
            return model.state.settings.calculatorQBankMinutesPerChapter
        case .flashcards:
            if let cardCount, cardCount > 0 {
                return PlanMath.estimatedFlashcardsMinutes(cardCount: cardCount)
            }
            return 25
        case .notes:
            return 20
        }
    }

    private func lectureRow(_ ch: PlanChapter, subject: PlanSubject, system: PlanSystem) -> some View {
        let key = "\(ch.id)|\(lectureKind.rawValue)"
        let draftID = "upnext-\(ch.id)-\(lectureKind.rawValue)"
        let alreadyAdded = existingChapterKindKeys.contains(key) || justAddedIDs.contains(draftID)
        let isDone = model.state.progress[ch.id].isDone(lectureKind)
        let cardCount: Int? = lectureKind == .flashcards ? model.chapterCards[ch.id]?.total : nil
        let duration = estimatedLectureDuration(for: ch, cardCount: cardCount)
        let countSuffix = (cardCount.flatMap { $0 > 0 ? " · \($0) cards" : nil }) ?? ""

        return Button {
            guard !alreadyAdded else { return }
            let item = PlanDayDraftItem(
                id: draftID,
                title: PlanTask.chapterTitle(ch.name, kind: lectureKind),
                subtitle: "\(subject.name) › \(system.name)\(countSuffix) · \(duration)m",
                durationMinutes: duration,
                subjectTagID: model.subjectTags.tag(forSubjectName: subject.name)?.id,
                chapterID: ch.id,
                subjectID: subject.id,
                systemID: system.id,
                kind: lectureKind,
                category: .upNext(chapterID: ch.id, kind: lectureKind),
                isSelectedByDefault: true
            )
            justAddedIDs.insert(draftID)
            onAdd(item)
        } label: {
            HStack(spacing: AmgiSpacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ch.name)
                        .amgiFont(.body)
                        .foregroundStyle(palette.textPrimary)
                    HStack(spacing: AmgiSpacing.xs) {
                        Text("\(duration)m\(countSuffix)")
                            .foregroundStyle(palette.textSecondary)
                        if isDone {
                            Text("Completed")
                                .foregroundStyle(palette.positive)
                        }
                    }
                    .amgiFont(.micro, .monospacedDigits)
                }
                Spacer()
                if alreadyAdded {
                    Text("Added")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.positive)
                } else {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(palette.accent)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(alreadyAdded)
    }

    @ViewBuilder
    private var qbankContent: some View {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let relevant = PlanMath.relevantQBankCandidates(
            in: model.state,
            scheduledChapterIDs: scheduledChapters,
            selectedDraftChapterIDs: selectedDraftChapters,
            optionDraftChapterIDs: optionDraftChapters,
            activeSystemKeys: activeScopes,
            excludeModuleIDs: [],
            includeUnrelated: false
        ).filter { cand in
            q.isEmpty
                || cand.module.title.localizedCaseInsensitiveContains(q)
                || cand.systemName.localizedCaseInsensitiveContains(q)
                || cand.subjectName.localizedCaseInsensitiveContains(q)
        }

        if !relevant.isEmpty {
            Section("Relevant to Watched & Planned Lectures") {
                ForEach(relevant) { cand in
                    qbankCandidateRow(cand)
                }
            }
        }

        if qbankSubjects.isEmpty {
            Section {
                Text("No independent QBank modules imported yet.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            }
        } else {
            Section {
                if qbankSubjects.count > 1 {
                    Picker("Subject", selection: $selectedQBankSubjectID) {
                        ForEach(qbankSubjects) { s in
                            Text(s.name).tag(s.id)
                        }
                    }
                }
            } header: {
                Text("Browse All Undone QBanks")
            }

            if let subject = activeQBankSubject {
                let undone = subject.qbankModules.filter { mod in
                    !model.state.progress[qbankModule: mod.id].isDone
                        && (q.isEmpty
                            || mod.title.localizedCaseInsensitiveContains(q)
                            || (mod.systemName?.localizedCaseInsensitiveContains(q) ?? false))
                }
                let relevantIDs = Set(relevant.map(\.module.id))
                let browse = undone.filter { !relevantIDs.contains($0.id) }
                if browse.isEmpty {
                    Section {
                        Text("No additional undone QBanks matching filter.")
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                } else {
                    Section(subject.name) {
                        ForEach(browse) { mod in
                            let resolvedSysID = subject.resolvedSystemID(for: mod)
                            let sysDisplay = subject.systems.first(where: { $0.id == resolvedSysID })?.name
                                ?? mod.systemName
                                ?? subject.name
                            let cand = RankedQBankCandidate(
                                subjectID: subject.id,
                                subjectName: subject.name,
                                systemID: resolvedSysID,
                                systemName: sysDisplay,
                                module: mod,
                                relevance: .unrelated,
                                matchedWatchedCount: 0,
                                matchedPlannedCount: 0,
                                matchedOptionCount: 0,
                                reasonLabel: nil
                            )
                            qbankCandidateRow(cand)
                        }
                    }
                }
            }
        }
    }

    private func qbankCandidateRow(_ cand: RankedQBankCandidate) -> some View {
        let mod = cand.module
        let draftID = "sysqbank-\(mod.id)"
        let alreadyAdded = existingQBankIDs.contains(mod.id) || justAddedIDs.contains(draftID)
        let duration = PlanMath.estimatedQBankMinutes(
            for: mod,
            fallbackMinutesPerChapter: model.state.settings.calculatorQBankMinutesPerChapter
        )

        return Button {
            guard !alreadyAdded else { return }
            let reasonText = cand.reasonLabel.map { " · \($0)" } ?? ""
            let countText = mod.questionCount > 0 ? " · \(mod.questionCount) MCQs" : ""
            let item = PlanDayDraftItem(
                id: draftID,
                title: PlanTask.qbankModuleTitle(mod.title),
                subtitle: "\(cand.subjectName) › \(cand.systemName)\(reasonText)\(countText) · \(duration)m",
                durationMinutes: duration,
                subjectTagID: model.subjectTags.tag(forSubjectName: cand.subjectName)?.id,
                chapterID: nil,
                qbankModuleID: mod.id,
                subjectID: cand.subjectID,
                systemID: cand.systemID,
                kind: .qbank,
                category: .systemQBank(
                    subjectID: cand.subjectID,
                    systemID: cand.systemID,
                    moduleID: mod.id,
                    questionCount: mod.questionCount
                ),
                isSelectedByDefault: true
            )
            justAddedIDs.insert(draftID)
            onAdd(item)
        } label: {
            HStack(spacing: AmgiSpacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(mod.title)
                        .amgiFont(.body)
                        .foregroundStyle(palette.textPrimary)
                    HStack(spacing: AmgiSpacing.xs) {
                        Text(cand.systemName)
                            .foregroundStyle(palette.textSecondary)
                        if mod.questionCount > 0 {
                            Text("· \(mod.questionCount) MCQs")
                                .foregroundStyle(palette.textSecondary)
                        }
                        Text("· \(duration)m")
                            .foregroundStyle(palette.textSecondary)
                    }
                    .amgiFont(.micro, .monospacedDigits)
                    if let reason = cand.reasonLabel {
                        Text(reason)
                            .amgiFont(.micro)
                            .foregroundStyle(cand.relevance >= .coveredByWatchedAndPlanned ? palette.positive : palette.info)
                    }
                }
                Spacer()
                if alreadyAdded {
                    Text("Added")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.positive)
                } else {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(palette.warning)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(alreadyAdded)
    }

    private var customContent: some View {
        Group {
            Section("Details") {
                TextField("Task title (e.g. Grand Test Review)", text: $customTitle)
                Picker("Subject", selection: $customTagID) {
                    Text("None").tag(String?.none)
                    ForEach(model.subjectTags.tags) { tag in
                        Text(tag.name).tag(Optional(tag.id))
                    }
                }
                Picker("Type", selection: $customKind) {
                    Text("General").tag(PlanItemKind?.none)
                    ForEach(PlanItemKind.allCases) { k in
                        Text(k.title).tag(Optional(k))
                    }
                }
            }

            Section("Duration") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AmgiSpacing.xs) {
                        ForEach(Self.durationPresets, id: \.self) { mins in
                            let selected = customDuration == mins
                            Button("\(mins)m") {
                                customDuration = mins
                            }
                            .amgiFont(.captionBold, .monospacedDigits)
                            .padding(.horizontal, AmgiSpacing.sm)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(selected ? palette.accent : palette.surfaceElevated))
                            .foregroundStyle(selected ? palette.background : palette.textPrimary)
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Section {
                Button {
                    let trimmed = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    let tagName = model.subjectTags[customTagID]?.name
                    let kindName = customKind?.title ?? "Custom"
                    let prefix = tagName.map { "\($0) · " } ?? ""
                    let item = PlanDayDraftItem(
                        id: "custom-\(UUID().uuidString)",
                        title: trimmed,
                        subtitle: "\(prefix)\(kindName) · \(customDuration)m",
                        durationMinutes: customDuration,
                        subjectTagID: customTagID,
                        chapterID: nil,
                        qbankModuleID: nil,
                        kind: customKind,
                        category: .custom,
                        isSelectedByDefault: true
                    )
                    onAdd(item)
                    customTitle = ""
                } label: {
                    Label("Add to Plan Day", systemImage: "plus.circle.fill")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? palette.textTertiary : palette.accent)
                        .frame(maxWidth: .infinity)
                }
                .disabled(customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

// MARK: - Custom Break Composer Sheet

private struct PlanDayBreakComposerSheet: View {
    let defaultDuration: Int
    let placementHint: String
    let initialPinMinutes: Int
    let onConfirm: (String, Int, Int?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var title: String = "Break"
    @State private var duration: Int
    @State private var usePinnedTime = false
    @State private var pinDate: Date

    private static let presets = [5, 10, 15, 20, 30, 45, 60]
    private static let labelSuggestions = ["Break", "Coffee Break", "Lunch", "Walk"]

    init(
        defaultDuration: Int,
        placementHint: String,
        initialPinMinutes: Int,
        onConfirm: @escaping (String, Int, Int?) -> Void
    ) {
        self.defaultDuration = defaultDuration
        self.placementHint = placementHint
        self.initialPinMinutes = initialPinMinutes
        self.onConfirm = onConfirm
        _duration = State(initialValue: max(5, min(90, defaultDuration)))
        let todayStart = Calendar.current.startOfDay(for: Date())
        _pinDate = State(initialValue: Calendar.current.date(byAdding: .minute, value: initialPinMinutes, to: todayStart) ?? Date())
    }

    var body: some View {
        Form {
            Section {
                TextField("Break title", text: $title)
                    .amgiFont(.body)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AmgiSpacing.xs) {
                        ForEach(Self.labelSuggestions, id: \.self) { label in
                            Button {
                                title = label
                            } label: {
                                Text(label)
                                    .amgiFont(.captionBold)
                                    .foregroundStyle(title == label ? palette.background : palette.textSecondary)
                                    .padding(.horizontal, AmgiSpacing.md)
                                    .padding(.vertical, AmgiSpacing.xs + 2)
                                    .background(
                                        Capsule().fill(title == label ? FocusStyle.breakTeal : palette.surfaceElevated)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } header: {
                Text("Break Label")
            }

            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AmgiSpacing.xs) {
                        ForEach(Self.presets, id: \.self) { mins in
                            Button {
                                duration = mins
                            } label: {
                                Text("\(mins)m")
                                    .amgiFont(.captionBold, .monospacedDigits)
                                    .foregroundStyle(duration == mins ? palette.background : palette.textPrimary)
                                    .padding(.horizontal, AmgiSpacing.md)
                                    .padding(.vertical, AmgiSpacing.xs + 2)
                                    .background(
                                        Capsule().fill(duration == mins ? palette.accent : palette.surfaceElevated)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Stepper("Duration: \(duration) min", value: $duration, in: 5...90, step: 5)
            } header: {
                Text("Length (remembered as default)")
            }

            Section {
                Toggle("Pin specific start time", isOn: $usePinnedTime)
                if usePinnedTime {
                    DatePicker("Start time", selection: $pinDate, displayedComponents: .hourAndMinute)
                }
            } header: {
                Text("Placement")
            } footer: {
                Text(usePinnedTime ? "Break stays locked at that clock time; Auto tasks flow around it." : placementHint)
            }
        }
        .navigationTitle("Insert Break")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Insert Break") {
                    let pinned: Int? = if usePinnedTime {
                        Self.minutesOfDay(from: pinDate)
                    } else {
                        nil
                    }
                    onConfirm(title, duration, pinned)
                    dismiss()
                }
            }
        }
    }

    private static func minutesOfDay(from date: Date) -> Int {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return ((comps.hour ?? 0) * 60) + (comps.minute ?? 0)
    }
}

// MARK: - Edit Duration, Time & Order Sheet

private struct PlanDayEditItemSheet: View {
    let item: PlanDayDraftItem
    let canMoveUp: Bool
    let canMoveDown: Bool
    let canRemove: Bool
    let onSave: (String, Int, Int?) -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onRemove: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var title: String
    @State private var duration: Int
    @State private var usePinnedTime: Bool
    @State private var pinDate: Date

    private static let durationPresets = [5, 10, 15, 20, 30, 45, 60, 90, 120]

    init(
        item: PlanDayDraftItem,
        currentDuration: Int,
        currentPinnedStart: Int?,
        previewSlotStart: Int?,
        canMoveUp: Bool,
        canMoveDown: Bool,
        canRemove: Bool,
        onSave: @escaping (String, Int, Int?) -> Void,
        onMoveUp: @escaping () -> Void,
        onMoveDown: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) {
        self.item = item
        self.canMoveUp = canMoveUp
        self.canMoveDown = canMoveDown
        self.canRemove = canRemove
        self.onSave = onSave
        self.onMoveUp = onMoveUp
        self.onMoveDown = onMoveDown
        self.onRemove = onRemove

        _title = State(initialValue: item.title)
        _duration = State(initialValue: max(5, min(240, currentDuration)))
        _usePinnedTime = State(initialValue: currentPinnedStart != nil)
        let seedMinutes = currentPinnedStart ?? previewSlotStart ?? (9 * 60)
        let dayStart = Calendar.current.startOfDay(for: Date())
        _pinDate = State(initialValue: Calendar.current.date(byAdding: .minute, value: seedMinutes, to: dayStart) ?? Date())
    }

    var body: some View {
        Form {
            if item.isBreak {
                Section("Break Label") {
                    TextField("Break title", text: $title)
                        .amgiFont(.body)
                }
            }

            Section("Duration") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AmgiSpacing.xs) {
                        ForEach(Self.durationPresets, id: \.self) { mins in
                            Button {
                                duration = mins
                            } label: {
                                Text("\(mins)m")
                                    .amgiFont(.captionBold, .monospacedDigits)
                                    .foregroundStyle(duration == mins ? palette.background : palette.textPrimary)
                                    .padding(.horizontal, AmgiSpacing.md)
                                    .padding(.vertical, AmgiSpacing.xs + 2)
                                    .background(
                                        Capsule().fill(duration == mins ? palette.accent : palette.surfaceElevated)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Stepper("Length: \(duration) min", value: $duration, in: 5...240, step: 5)
            }

            Section {
                Toggle("Pin specific start time", isOn: $usePinnedTime)
                if usePinnedTime {
                    DatePicker("Start time", selection: $pinDate, displayedComponents: .hourAndMinute)
                }
            } header: {
                Text("Start Time")
            } footer: {
                Text(usePinnedTime ? "Pinned items anchor first; Auto items flow sequentially around them." : "Auto places this item in list order in the next open slot.")
            }

            Section("List Position") {
                HStack(spacing: AmgiSpacing.md) {
                    Button {
                        onMoveUp()
                    } label: {
                        Label("Move Up", systemImage: "arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(!canMoveUp)

                    Button {
                        onMoveDown()
                    } label: {
                        Label("Move Down", systemImage: "arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(!canMoveDown)
                }
            }

            if canRemove {
                Section {
                    Button(item.isBreak ? "Remove Break" : "Remove Task", role: .destructive) {
                        onRemove()
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle(item.isBreak ? "Edit Break" : "Edit Slot & Duration")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") {
                    let pinned: Int? = if usePinnedTime {
                        Self.minutesOfDay(from: pinDate)
                    } else {
                        nil
                    }
                    onSave(title, duration, pinned)
                    dismiss()
                }
            }
        }
    }

    private static func minutesOfDay(from date: Date) -> Int {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return ((comps.hour ?? 0) * 60) + (comps.minute ?? 0)
    }
}
