//
//  PlanDaySheet.swift
//  PlanFeature
//
//  10-second Plan Day composer with a Today / Tomorrow switch, live capacity
//  guardrail bar, and one-tap slotting into free calendar windows.
//

import AppCore
import AppShared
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
    @State private var didInitialize = false

    private var targetDay: Date {
        let today = Calendar.current.startOfDay(for: Date())
        switch target {
        case .today: return today
        case .tomorrow: return Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today
        }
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

    private var neededMinutes: Int {
        max(
            60,
            model.currentProjection?.requiredDailyMinutes
                ?? (model.state.settings.dailyStudyMinutes > 0 ? model.state.settings.dailyStudyMinutes : 240)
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
        let ratio = Double(totalPlannedMinutes) / Double(max(1, neededMinutes))
        let barColor: Color = if ratio > 1.25 {
            palette.warning
        } else if ratio >= 0.75 {
            palette.positive
        } else {
            palette.accent
        }
        let statusLabel: String = if ratio > 1.25 {
            "Heavy load"
        } else if ratio >= 0.75 {
            "On target"
        } else {
            "Comfortable"
        }

        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                HStack {
                    Text("Capacity")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Text(statusLabel)
                        .amgiFont(.captionBold)
                        .foregroundStyle(barColor)
                }

                HStack {
                    Text("\(durationLabel(totalPlannedMinutes)) planned")
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Text("\(durationLabel(neededMinutes)) needed")
                        .foregroundStyle(palette.textSecondary)
                }
                .amgiFont(.caption, .monospacedDigits)

                PlanBar(value: min(1, ratio), color: barColor, height: 8)

                if alreadyPlannedMinutes > 0 {
                    Text("Includes \(durationLabel(alreadyPlannedMinutes)) already on \(target == .today ? "today's" : "tomorrow's") calendar.")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textTertiary)
                }
            }
        }
    }

    private var checklistCard: some View {
        let previews = previewSlotsByDraftID
        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack {
                    Text("Suggested items")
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
                    Text("Everything due or up next is already scheduled.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                } else {
                    VStack(spacing: AmgiSpacing.xs) {
                        ForEach(draftItems) { item in
                            draftRow(item, slot: previews[item.id])
                        }
                    }
                }
            }
        }
    }

    private func draftRow(_ item: PlanDayDraftItem, slot: PlanSchedule.FreeSlot?) -> some View {
        let checked = selectedIDs.contains(item.id)
        let tagColor = item.subjectTagID.flatMap { model.color(for: model.subjectTags[$0]) } ?? palette.accent
        return Button {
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
            .padding(AmgiSpacing.sm)
            .background(
                RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous)
                    .fill(palette.surfaceElevated)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            chapterHasCards: { ch in model.hasCards(ch) ?? (ch.tag != nil) }
        )
        selectedIDs = Set(draftItems.filter(\.isSelectedByDefault).map(\.id))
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
