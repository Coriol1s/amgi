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

struct PlanDaySheet: View {
    let model: PlanModel
    var initialTarget: PlanReminderTargetDay

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var target: PlanReminderTargetDay = .today
    @State private var draftItems: [PlanDayDraftItem] = []
    @State private var selectedIDs: Set<String> = []
    @State private var manuallyAddedIDs: Set<String> = []
    @State private var showAddTaskSheet = false
    @State private var didInitialize = false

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

    private var existingOnTarget: [PlanTask] {
        model.plannedTasks(on: targetDay)
    }

    private var alreadyPlannedMinutes: Int {
        existingOnTarget.reduce(0) { $0 + ($1.durationMinutes ?? PlanTask.defaultDuration) }
    }

    private var checkedMinutes: Int {
        draftItems
            .filter { selectedIDs.contains($0.id) }
            .reduce(0) { $0 + $1.durationMinutes }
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
        return PlanMath.today(model.state.progress)
    }

    private var plannedVideoCount: Int {
        let existingUndone = existingOnTarget.filter {
            !$0.isDone(in: model.state.progress) && ($0.kind == .video || ($0.isChapterTask && $0.kind == nil))
        }.count
        let checkedNew = draftItems.filter { item in
            selectedIDs.contains(item.id) && item.kind == .video
        }.count
        return doneTodayCounts.videos + existingUndone + checkedNew
    }

    private var plannedQBankCount: Int {
        let existingUndone = existingOnTarget.filter {
            !$0.isDone(in: model.state.progress) && ($0.isQBankModuleTask || $0.kind == .qbank)
        }.count
        let checkedNew = draftItems.filter { item in
            selectedIDs.contains(item.id) && (item.qbankModuleID != nil || item.kind == .qbank)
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

        for task in existingOnTarget {
            if let cid = task.chapterID, let loc = model.state.syllabus.location(of: cid) {
                scopes.insert("\(loc.subject.id)|\(loc.system.id)")
            }
            if let qbID = task.qbankModuleID,
               let qLoc = model.state.syllabus.qbankLocation(of: qbID),
               let sid = qLoc.subject.resolvedSystemID(for: qLoc.module) {
                scopes.insert("\(qLoc.subject.id)|\(sid)")
            }
        }

        for item in draftItems {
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

    private var unlockedQBankSuggestions: [RankedQBankCandidate] {
        let ctx = relevanceContext
        return Array(
            PlanMath.relevantQBankCandidates(
                in: model.state,
                scheduledChapterIDs: ctx.scheduledChapters,
                selectedDraftChapterIDs: ctx.selectedDraftChapters,
                optionDraftChapterIDs: ctx.optionDraftChapters,
                activeSystemKeys: ctx.activeScopes,
                excludeModuleIDs: ctx.usedQBankIDs,
                includeUnrelated: false
            )
            .filter { $0.relevance >= .partialWatchedOrPlanned }
            .prefix(2)
        )
    }

    private var nextUnscheduledLecture: PlanDayDraftItem? {
        PlanMath.nextUnscheduledLectureDraft(
            in: model.state,
            excludingChapterIDs: relevanceContext.usedChapterIDs,
            tags: model.subjectTags,
            chapterHasCards: { ch in model.hasCards(ch) ?? (!ch.allTags.isEmpty) }
        )
    }

    /// Previews exact free slots each checked draft item will receive on commit.
    private var previewSlotsByDraftID: [String: PlanSchedule.FreeSlot] {
        let checked = draftItems.filter { selectedIDs.contains($0.id) }
        guard !checked.isEmpty else { return [:] }
        var targets: [PlanTask] = []
        var taskToDraftID: [String: String] = [:]
        var extraNew: [PlanTask] = []

        for item in checked {
            switch item.category {
            case .carryOver(let taskID):
                if let existing = model.tasks.tasks.first(where: { $0.id == taskID }) {
                    targets.append(existing)
                    taskToDraftID[existing.id] = item.id
                }
            default:
                let probe = PlanTask(
                    title: item.title,
                    day: targetDay,
                    durationMinutes: item.durationMinutes,
                    subjectTagID: item.subjectTagID,
                    chapterID: item.chapterID,
                    qbankModuleID: item.qbankModuleID,
                    kind: item.kind
                )
                targets.append(probe)
                extraNew.append(probe)
                taskToDraftID[probe.id] = item.id
            }
        }

        let slots = PlanSchedule.rescheduleToDay(
            targets,
            day: targetDay,
            allTasks: model.tasks.tasks + extraNew,
            studyStartMinutes: model.state.settings.studyStartMinutes,
            studyEndMinutes: model.state.settings.studyEndMinutes
        )

        var mapped: [String: PlanSchedule.FreeSlot] = [:]
        for (taskID, slot) in slots {
            if let draftID = taskToDraftID[taskID] {
                mapped[draftID] = slot
            }
        }
        return mapped
    }

    var body: some View {
        ScrollView {
            VStack(spacing: AmgiSpacing.lg) {
                dayToggleHeader
                capacityCard
                checklistCard
                commitButton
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
                    showAddTaskSheet = true
                } label: {
                    Label("Add Task", systemImage: "plus")
                }
            }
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
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            target = initialTarget
            rebuildDraft()
        }
        .onChange(of: target) { _, _ in
            rebuildDraft()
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
        let unlockedQBanks = unlockedQBankSuggestions
        let nextLecture = nextUnscheduledLecture
        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack {
                    Text("Suggested & added tasks")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    if !draftItems.isEmpty {
                        Button(selectedIDs.count == draftItems.count ? "Deselect all" : "Select all") {
                            if selectedIDs.count == draftItems.count {
                                selectedIDs.removeAll()
                            } else {
                                selectedIDs = Set(draftItems.map(\.id))
                            }
                        }
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.link)
                    }
                }

                if draftItems.isEmpty {
                    Text("Everything due or up next is already scheduled. Tap Add Task below to pick lectures, QBanks, or custom tasks.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                } else {
                    VStack(spacing: AmgiSpacing.xs) {
                        ForEach(draftItems) { item in
                            draftRow(item, slot: previews[item.id])
                        }
                    }
                }

                if !unlockedQBanks.isEmpty {
                    VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                        Text("Matching QBank unlocked by your lectures")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: AmgiSpacing.xs) {
                                ForEach(unlockedQBanks) { cand in
                                    Button {
                                        addQBankCandidate(cand)
                                    } label: {
                                        Label("Add QBank: \(cand.module.title)", systemImage: "plus.circle.fill")
                                            .amgiFont(.captionBold)
                                            .foregroundStyle(palette.warning)
                                            .padding(.horizontal, AmgiSpacing.sm)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(palette.warning.opacity(0.14)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                HStack(spacing: AmgiSpacing.sm) {
                    if let nextLecture {
                        Button {
                            appendManualDraft(nextLecture)
                        } label: {
                            Label("Next Lecture", systemImage: "plus.circle")
                                .amgiFont(.captionBold)
                                .foregroundStyle(palette.accent)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(
                                    RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                                        .fill(palette.accent.opacity(0.12))
                                )
                        }
                        .buttonStyle(.plain)
                    }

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
        let tagColor = item.subjectTagID.flatMap { model.color(for: model.subjectTags[$0]) } ?? palette.accent
        let swapChoices = qbankAlternatives(for: item)
        let isManual = manuallyAddedIDs.contains(item.id)

        return HStack(spacing: AmgiSpacing.xs) {
            Button {
                withAnimation(AmgiMotion.quick) {
                    if checked { selectedIDs.remove(item.id) } else { selectedIDs.insert(item.id) }
                }
            } label: {
                HStack(spacing: AmgiSpacing.sm) {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(checked ? tagColor : palette.textTertiary)
                        .frame(width: 28, height: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)

                        Text(item.subtitle)
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)

                        if let slot {
                            let slotTime = "\(PlanSettings.formatStudyMinute(slot.startMinutes)) – \(PlanSettings.formatStudyMinute(slot.startMinutes + slot.durationMinutes))"
                            Text(Calendar.current.isDate(slot.day, inSameDayAs: targetDay) ? "Slot: \(slotTime)" : "Rolls to \(slot.day.formatted(.dateTime.weekday(.abbreviated))) \(slotTime)")
                                .amgiFont(.micro, .monospacedDigits)
                                .foregroundStyle(palette.link)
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

            if isManual {
                Button {
                    withAnimation(AmgiMotion.quick) {
                        draftItems.removeAll { $0.id == item.id }
                        selectedIDs.remove(item.id)
                        manuallyAddedIDs.remove(item.id)
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(palette.textTertiary)
                        .frame(width: 28, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(item.title)")
            }
        }
        .padding(AmgiSpacing.sm)
        .background(
            RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous)
                .fill(palette.surfaceElevated)
        )
    }

    private var commitButton: some View {
        let count = selectedIDs.count
        return Button {
            commit()
        } label: {
            Text(count == 0 ? "Select items to schedule" : "Place \(count) Task\(count == 1 ? "" : "s") on Calendar")
                .amgiFont(.bodyEmphasis)
                .foregroundStyle(count == 0 ? palette.textTertiary : palette.background)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Capsule().fill(count == 0 ? palette.surfaceElevated : palette.accent))
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
    }

    // MARK: - Actions

    private func rebuildDraft() {
        draftItems = PlanMath.planDayDraft(
            targetDay: targetDay,
            state: model.state,
            tasks: model.tasks,
            tags: model.subjectTags,
            cardsDue: model.cards.total,
            requiredDailyMinutes: model.currentProjection?.requiredDailyMinutes,
            chapterHasCards: { ch in model.hasCards(ch) ?? (!ch.allTags.isEmpty) }
        )
        selectedIDs = Set(draftItems.filter(\.isSelectedByDefault).map(\.id))
        manuallyAddedIDs.removeAll()
    }

    private func appendManualDraft(_ item: PlanDayDraftItem) {
        withAnimation(AmgiMotion.quick) {
            if !draftItems.contains(where: { $0.id == item.id }) {
                draftItems.append(item)
                manuallyAddedIDs.insert(item.id)
            }
            selectedIDs.insert(item.id)
        }
    }

    private func addQBankCandidate(_ cand: RankedQBankCandidate) {
        let mod = cand.module
        let duration = PlanMath.estimatedQBankMinutes(
            for: mod,
            fallbackMinutesPerChapter: model.state.settings.calculatorQBankMinutesPerChapter
        )
        let reasonText = cand.reasonLabel.map { " · \($0)" } ?? ""
        let countText = mod.questionCount > 0 ? " · \(mod.questionCount) MCQs" : ""
        let item = PlanDayDraftItem(
            id: "sysqbank-\(mod.id)",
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
        appendManualDraft(item)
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
    }

    private func commit() {
        let chosen = draftItems.filter { selectedIDs.contains($0.id) }
        guard !chosen.isEmpty else { return }

        var carryOvers: [PlanTask] = []
        var newInputs: [PlanDayNewTaskInput] = []

        for item in chosen {
            switch item.category {
            case .carryOver(let taskID):
                if let existing = model.tasks.tasks.first(where: { $0.id == taskID }) {
                    carryOvers.append(existing)
                }
            default:
                newInputs.append(
                    PlanDayNewTaskInput(
                        title: item.title,
                        durationMinutes: item.durationMinutes,
                        subjectTagID: item.subjectTagID,
                        chapterID: item.chapterID,
                        qbankModuleID: item.qbankModuleID,
                        kind: item.kind
                    )
                )
            }
        }

        let destination = targetDay
        Task {
            await model.commitPlanDay(targetDay: destination, carryOvers: carryOvers, newItems: newInputs)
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

    private func lectureRow(_ ch: PlanChapter, subject: PlanSubject, system: PlanSystem) -> some View {
        let key = "\(ch.id)|\(lectureKind.rawValue)"
        let draftID = "upnext-\(ch.id)-\(lectureKind.rawValue)"
        let alreadyAdded = existingChapterKindKeys.contains(key) || justAddedIDs.contains(draftID)
        let isDone = model.state.progress[ch.id].isDone(lectureKind)
        let duration: Int = switch lectureKind {
        case .video:
            model.state.videoDurations[ch.id].map { model.state.settings.suggestedVideoMinutes(forRawMinutes: $0) } ?? 45
        case .qbank:
            model.state.settings.calculatorQBankMinutesPerChapter
        case .flashcards:
            25
        case .notes:
            20
        }

        return Button {
            guard !alreadyAdded else { return }
            let item = PlanDayDraftItem(
                id: draftID,
                title: PlanTask.chapterTitle(ch.name, kind: lectureKind),
                subtitle: "\(subject.name) › \(system.name) · \(duration)m",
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
                        Text("\(duration)m")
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
