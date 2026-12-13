//
//  TaskComposerView.swift
//  PlanFeature
//
//  Add or edit a planner task. Type it in plain words ("Medicine 01 video
//  today 8am to 10am") and the fields fill themselves, or pick Subject →
//  System → Chapter and the kind from lists. Both stay in step.
//

import AnkiKit
import AppCore
import AppShared
import SwiftUI
import Theme
import UI

enum TaskEditTarget: Identifiable {
    case new(defaultDay: Date?, startMinutes: Int? = nil, isBreak: Bool = false)
    case edit(PlanTask)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let task): task.id
        }
    }
}

struct TaskComposerView: View {
    let model: PlanModel
    let target: TaskEditTarget
    /// Opens the reviewer, for "Revise these cards now".
    var onStudyDeck: ((DeckID) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    // Quick add
    @State private var text = ""
    @State private var parse = TaskTextParse()
    @FocusState private var textFocused: Bool

    // Fields
    @State private var isBreak = false
    @State private var tagID: String?
    @State private var subjectID: String?
    @State private var systemID: String?
    @State private var chapterID: String?
    @State private var kind: PlanItemKind?
    @State private var manualSubjectID: String?
    @State private var manualSystemID: String?
    @State private var manualKind: PlanItemKind?
    @State private var title = ""
    @State private var hasDay = true
    @State private var day = Date()
    @State private var hasTime = false
    @State private var start = Date()
    @State private var duration = 60
    @State private var priority = 4
    @State private var repeats: PlanTaskRepeat = .never
    @State private var populated = false
    @State private var userEditedDuration = false
    @AppStorage("vitals.calendar.dynamicFlow") private var defaultDynamicFlow = true
    @State private var autoReflowOthers = true

    private var isNew: Bool { if case .new = target { true } else { false } }
    private var canAutoReflow: Bool {
        switch target {
        case .new: true
        case .edit(let task): !model.isDone(task)
        }
    }
    private var navigationTitleText: String {
        if isBreak { return isNew ? "New Break" : "Edit Break" }
        return isNew ? "New Task" : "Edit Task"
    }
    private var syllabus: PlanSyllabus { model.state.syllabus }
    private var subject: PlanSubject? { syllabus.subjects.first { $0.id == subjectID } }
    private var system: PlanSystem? { subject?.systems.first { $0.id == systemID } }
    private var chapter: PlanChapter? { chapterID.flatMap { syllabus.location(of: $0)?.chapter } }
    private var tag: SubjectTag? { model.subjectTags[tagID] }
    private var effectiveKind: PlanItemKind? { kind ?? (chapterID != nil ? .video : nil) }
    private var chapterRawVideoMinutes: Int? {
        effectiveKind == .video ? model.rawVideoMinutes(for: chapterID) : nil
    }
    private var chapterSuggestedVideoMinutes: Int? {
        chapterRawVideoMinutes.map { model.state.settings.suggestedVideoMinutes(forRawMinutes: $0) }
    }

    private static let durations = [5, 10, 15, 20, 30, 45, 60, 90, 120, 180]
    private static let breakDurations = [5, 10, 15, 20, 30, 45, 60]
    private static let breakLabelSuggestions = ["Break", "Coffee Break", "Lunch", "Walk"]

    var body: some View {
        Form {
            if isNew {
                typeSwitcherSection
                if !isBreak { quickAddSection }
            }
            if !isBreak {
                subjectSection
                kindSection
            }
            titleSection
            whenSection
            if !isBreak && chapter == nil { extrasSection }
            if case .edit(let task) = target { editActions(task) }
        }
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "Add" : "Save") { save() }
                    .bold()
                    .disabled(!canSave)
            }
        }
        .onAppear(perform: populate)
        .task(id: systemID) {
            // Only the chosen system's chapters: a whole subject is hundreds of queries.
            if !isBreak, let system { await model.loadCardCounts(chapters: system.chapters) }
        }
    }

    private var typeSwitcherSection: some View {
        Section {
            Picker("Item Type", selection: $isBreak) {
                Text("Study Task").tag(false)
                Text("Break").tag(true)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .onChange(of: isBreak) { _, nowBreak in
                if nowBreak {
                    hasDay = true
                    hasTime = true
                    if !userEditedDuration {
                        duration = max(5, model.state.settings.defaultBreakMinutes)
                    }
                    if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        title = "Break"
                    }
                    textFocused = false
                } else if title == "Break" {
                    title = ""
                }
            }
        }
    }

    // MARK: Quick add

    private var quickAddSection: some View {
        Section {
            TextField("e.g. Medicine 01 video today 8am to 10am", text: $text, axis: .vertical)
                .focused($textFocused)
                .submitLabel(.done)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onChange(of: text) { _, newText in apply(newText) }
                .onSubmit {
                    if canSave { save() } else { textFocused = false }
                }
            if !parse.isEmpty {
                recognised
            }
            if let raw = chapterRawVideoMinutes, let suggested = chapterSuggestedVideoMinutes {
                videoDurationBanner(raw: raw, suggested: suggested)
            }
            if parse.chapterIDs.count > 1 {
                chapterChooser
            }
        } header: {
            Text("Type it")
        } footer: {
            Text("Subject, system, chapter number or name, video / qbank / flashcards, a day (today, tomorrow, fri, 5/12, 3 dec) and a time (8am to 10am, 6pm for 2h).")
        }
    }

    /// Chips for what the text was understood to say.
    private var recognised: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AmgiSpacing.xs) {
                if let tag = model.subjectTags[parse.tagID] {
                    chip(tag.name, symbol: "tag.fill", color: model.color(for: tag) ?? palette.accent)
                }
                if let id = parse.chapterID, let location = syllabus.location(of: id) {
                    chip(location.chapter.name, symbol: "book.closed", color: palette.textSecondary)
                } else if let systemID = parse.systemID,
                          let name = syllabus.subjects.flatMap(\.systems).first(where: { $0.id == systemID })?.name {
                    chip(name, symbol: "square.stack.3d.up", color: palette.textSecondary)
                }
                if let kind = parse.kind {
                    chip(kind.title, symbol: kind.symbol, color: palette.accent)
                }
                if let day = parse.day {
                    chip(dayText(day), symbol: "calendar", color: palette.positive)
                }
                if let start = parse.startMinutes {
                    let span = parse.durationMinutes ?? (chapterSuggestedVideoMinutes != nil ? duration : nil)
                    let end = span.map { start + $0 }
                    chip(timeRange(start, end), symbol: "clock", color: palette.warning)
                } else if parse.wantsNextFreeSlot, let slot = suggestedNextFreeSlot {
                    chip("Next free · \(timeText(slot.startMinutes))", symbol: "sparkles", color: palette.accent)
                } else if let minutes = parse.durationMinutes {
                    chip(durationText(minutes), symbol: "hourglass", color: palette.warning)
                } else if let suggested = chapterSuggestedVideoMinutes {
                    chip(durationText(suggested), symbol: "hourglass", color: palette.warning)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var suggestedNextFreeSlot: PlanSchedule.FreeSlot? {
        guard isNew else { return nil }
        return PlanSchedule.nextFreeSlot(
            durationMinutes: max(5, duration),
            existing: model.tasks.tasks,
            studyStartMinutes: model.state.settings.studyStartMinutes,
            studyEndMinutes: model.state.settings.studyEndMinutes
        )
    }

    @ViewBuilder
    private func videoDurationBanner(raw: Int, suggested: Int) -> some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
            HStack(spacing: AmgiSpacing.xs) {
                Label("Lecture \(durationText(raw)) · Suggested \(durationText(suggested))", systemImage: "film")
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.accent)
                if parse.durationMinutes != nil {
                    Text("(using spoken \(durationText(duration)))")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AmgiSpacing.xs) {
                    durationSuggestionChip("Suggested \(durationText(suggested))", target: suggested)
                    if raw != suggested {
                        durationSuggestionChip("Exact \(durationText(raw))", target: raw)
                    }
                    Button("-5m") {
                        duration = max(5, duration - 5)
                        userEditedDuration = true
                    }
                    .amgiFont(.captionBold)
                    .padding(.horizontal, AmgiSpacing.sm)
                    .frame(minHeight: 30)
                    .background(Capsule().fill(palette.surfaceElevated))
                    .foregroundStyle(palette.textPrimary)
                    .buttonStyle(.plain)
                    Button("+5m") {
                        duration = min(12 * 60, duration + 5)
                        userEditedDuration = true
                    }
                    .amgiFont(.captionBold)
                    .padding(.horizontal, AmgiSpacing.sm)
                    .frame(minHeight: 30)
                    .background(Capsule().fill(palette.surfaceElevated))
                    .foregroundStyle(palette.textPrimary)
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func durationSuggestionChip(_ label: String, target: Int) -> some View {
        let active = duration == target
        return Button(label) {
            duration = target
            userEditedDuration = true
        }
        .amgiFont(.captionBold)
        .padding(.horizontal, AmgiSpacing.sm)
        .frame(minHeight: 30)
        .background(Capsule().fill(active ? palette.accent : palette.surfaceElevated))
        .foregroundStyle(active ? Color.white : palette.textPrimary)
        .buttonStyle(.plain)
    }

    private func chip(_ text: String, symbol: String, color: Color) -> some View {
        Label(text, systemImage: symbol)
            .amgiFont(.captionBold)
            .lineLimit(1)
            .foregroundStyle(color)
            .padding(.horizontal, AmgiSpacing.sm)
            .padding(.vertical, AmgiSpacing.xs)
            .background(Capsule().fill(color.opacity(0.14)))
    }

    /// "Medicine 01" fits a chapter in every system: ask which.
    private var chapterChooser: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Which chapter?")
                .amgiFont(.captionBold)
                .foregroundStyle(palette.textSecondary)
                .padding(.bottom, AmgiSpacing.xs)
            ForEach(Array(parse.chapterIDs.prefix(12)), id: \.self) { (id: String) in
                chooserRow(id)
            }
        }
    }

    @ViewBuilder
    private func chooserRow(_ id: String) -> some View {
        if let location = syllabus.location(of: id) {
            Button {
                pickChapter(id)
                parse.chapterIDs = [id]
            } label: {
                HStack {
                    Text(location.system.name)
                        .foregroundStyle(palette.textSecondary)
                    Image(systemName: "chevron.right")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textTertiary)
                    Text(location.chapter.name)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    if let mins = model.rawVideoMinutes(for: id) {
                        Text("\(mins)m")
                            .amgiFont(.micro, .monospacedDigits)
                            .foregroundStyle(palette.textSecondary)
                    }
                    if chapterID == id {
                        Image(systemName: "checkmark").foregroundStyle(palette.accent)
                    }
                }
                .amgiFont(.body)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Subject → System → Chapter

    private var subjectSection: some View {
        Section {
            Picker(selection: Binding(get: { tagID }, set: { pickTag($0) })) {
                Text("None").tag(String?.none)
                ForEach(model.subjectTags.tags) { tag in
                    Text(tag.name).tag(Optional(tag.id))
                }
            } label: {
                HStack(spacing: AmgiSpacing.sm) {
                    Circle()
                        .fill(model.color(for: tag) ?? palette.textTertiary.opacity(0.4))
                        .frame(width: 12, height: 12)
                    Text("Subject")
                }
            }
            if let subject {
                Picker("System", selection: Binding(get: { systemID }, set: { pickSystem($0) })) {
                    Text("Choose…").tag(String?.none)
                    ForEach(subject.systems) { system in
                        Text(system.name).tag(Optional(system.id))
                    }
                }
                if let system {
                    Picker("Chapter", selection: Binding(get: { chapterID }, set: { id in
                        if let id { pickChapter(id) } else { chapterID = nil }
                    })) {
                        Text("Choose…").tag(String?.none)
                        ForEach(system.chapters) { chapter in
                            Text(chapter.name).tag(Optional(chapter.id))
                        }
                    }
                }
            }
        } header: {
            Text("Subject")
        } footer: {
            if let tag = tag, subject == nil {
                Text("\(tag.name) has no chapter list yet. Add one from Plan › ⋯ › Add a Subject, or type a title below.")
            }
        }
    }

    private var kindChoices: [PlanItemKind] {
        guard let chapter else { return PlanItemKind.taskKinds }
        // Flashcards only where the chapter has cards (or might: not counted yet).
        return PlanItemKind.taskKinds.filter { $0 != .flashcards || model.hasCards(chapter) != false }
    }

    private var kindSection: some View {
        Section {
            Picker("Type", selection: $kind) {
                if chapter == nil { Text("Task").tag(PlanItemKind?.none) }
                ForEach(kindChoices) { kind in
                    Text(kind.title).tag(Optional(kind))
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .onChange(of: kind) { _, newKind in
                manualKind = newKind
                if isNew, !text.isEmpty, chapterID == nil {
                    apply(text)
                }
                applySuggestedDurationIfAppropriate()
            }
        } footer: {
            if chapter != nil, let kind {
                Text(kind == .flashcards
                     ? "Ticking this task records a revision of the chapter's cards."
                     : "Ticking this task marks the chapter's \(kind.title.lowercased()) done, and the other way round.")
            } else if subject != nil, let kind {
                Text("Pick a chapter above if you want finishing this task to mark its \(kind.title.lowercased()) done in your syllabus.")
            }
        }
    }

    private var autoTitle: String {
        if isBreak { return "Break" }
        if let chapter { return PlanTask.chapterTitle(chapter.name, kind: kind ?? .video) }
        if let tag = tag, let kind = kind { return "\(tag.name) — \(kind.title)" }
        return ""
    }

    private var titleSection: some View {
        Section(isBreak ? "Break Label" : "Title") {
            TextField(isBreak ? "Break title" : (autoTitle.isEmpty ? "What's the task?" : autoTitle), text: $title, axis: .vertical)
            if isBreak {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AmgiSpacing.xs) {
                        ForEach(Self.breakLabelSuggestions, id: \.self) { label in
                            Button(label) {
                                title = label
                            }
                            .amgiFont(.captionBold)
                            .padding(.horizontal, AmgiSpacing.md)
                            .frame(minHeight: 32)
                            .background(Capsule().fill(title == label ? FocusStyle.breakTeal : palette.surfaceElevated))
                            .foregroundStyle(title == label ? Color.white : palette.textPrimary)
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: When

    private var whenSection: some View {
        let durationPresets = isBreak ? Self.breakDurations : Self.durations
        let maxStepperDuration = isBreak ? 180 : (12 * 60)
        return Section("When") {
            Toggle("Date", isOn: $hasDay)
            if hasDay {
                DatePicker("Day", selection: $day, displayedComponents: .date)
                Toggle("Time", isOn: $hasTime.animation())
                if !hasTime, isNew, !isBreak, let slot = suggestedNextFreeSlot {
                    let slotDayText = Calendar.current.isDateInToday(slot.day)
                        ? timeText(slot.startMinutes)
                        : "\(slot.day.formatted(.dateTime.weekday(.abbreviated))) \(timeText(slot.startMinutes))"
                    Button {
                        day = slot.day
                        hasDay = true
                        hasTime = true
                        start = date(atMinutes: slot.startMinutes)
                    } label: {
                        Label("Place at \(slotDayText) (next free)", systemImage: "sparkles")
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.accent)
                    }
                }
                if hasTime {
                    DatePicker("Starts", selection: $start, displayedComponents: .hourAndMinute)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AmgiSpacing.xs) {
                            ForEach([-15, -5, 5, 15], id: \.self) { delta in
                                Button(delta > 0 ? "+\(delta)m" : "\(delta)m") {
                                    nudgeStart(by: delta)
                                }
                                .amgiFont(.captionBold, .monospacedDigits)
                                .padding(.horizontal, AmgiSpacing.md)
                                .frame(minHeight: 34)
                                .background(Capsule().fill(palette.surfaceElevated))
                                .foregroundStyle(palette.textPrimary)
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    let durationBinding = Binding(
                        get: { duration },
                        set: { newValue in
                            duration = newValue
                            userEditedDuration = true
                        }
                    )
                    VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                        HStack {
                            Text("Duration")
                            Spacer()
                            Text(durationText(duration))
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                            Stepper("Duration", value: durationBinding, in: 5...maxStepperDuration, step: 5)
                                .labelsHidden()
                        }
                        if !isBreak, let raw = chapterRawVideoMinutes, let suggested = chapterSuggestedVideoMinutes {
                            Text("Lecture: \(durationText(raw)) · Suggested: \(durationText(suggested))")
                                .amgiFont(.micro)
                                .foregroundStyle(palette.accent)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: AmgiSpacing.xs) {
                                ForEach(durationPresets, id: \.self) { minutes in
                                    Button(durationText(minutes)) {
                                        duration = minutes
                                        userEditedDuration = true
                                    }
                                    .amgiFont(.captionBold)
                                    .padding(.horizontal, AmgiSpacing.md)
                                    .frame(minHeight: 36)
                                    .background(Capsule().fill(duration == minutes ? palette.accent : palette.surfaceElevated))
                                    .foregroundStyle(duration == minutes ? Color.white : palette.textPrimary)
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.vertical, AmgiSpacing.xs)
                    LabeledContent("Ends", value: timeText(minutes(of: start) + duration))
                    if canAutoReflow {
                        Toggle(isOn: $autoReflowOthers) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Auto-adjust other tasks")
                                Text("Shifts following tasks & breaks when added or changed")
                                    .amgiFont(.micro)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private var extrasSection: some View {
        Section("Repeat and priority") {
            if hasDay {
                Picker("Repeat", selection: $repeats) {
                    ForEach(PlanTaskRepeat.allCases) { Text($0.title).tag($0) }
                }
            }
            Picker("Priority", selection: $priority) {
                Text("P1").tag(1)
                Text("P2").tag(2)
                Text("P3").tag(3)
                Text("None").tag(4)
            }
            .pickerStyle(.segmented)
        }
    }

    @ViewBuilder
    private func editActions(_ task: PlanTask) -> some View {
        Section {
            if task.isBreak && !model.isDone(task) {
                Button {
                    dismiss()
                    BreakAlarmCoordinator.shared.openBreakStand(for: task)
                } label: {
                    Label("Open Break Stand", systemImage: "cup.and.saucer.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            if !task.isBreak, task.kind == .flashcards, let id = task.chapterID, onStudyDeck != nil {
                Button {
                    Task {
                        if let deck = await model.chapterDeck(chapterID: id) {
                            dismiss()
                            onStudyDeck?(deck)
                        }
                    }
                } label: {
                    Label("Revise these cards now", systemImage: "play.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            Button {
                Task { await model.toggleTask(task) }
                dismiss()
            } label: {
                Label(model.isDone(task) ? "Mark as not done" : "Mark as done",
                      systemImage: model.isDone(task) ? "arrow.uturn.backward" : "checkmark.circle")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            Button(task.isBreak ? "Delete Break" : "Delete Task", role: .destructive) {
                Task { await model.deleteTask(task) }
                dismiss()
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    // MARK: Picking

    private func pickTag(_ id: String?) {
        tagID = id
        let match = id.flatMap { id in syllabus.subjects.first { model.subjectTags.tag(forSubjectName: $0.name)?.id == id } }
        manualSubjectID = match?.id
        if match?.id != subjectID {
            subjectID = match?.id
            let singleSystem = match?.systems.count == 1 ? match?.systems.first?.id : nil
            systemID = singleSystem
            manualSystemID = singleSystem
            chapterID = nil
        }
        if isNew, !text.isEmpty, chapterID == nil { apply(text) }
    }

    private func pickSystem(_ id: String?) {
        systemID = id
        manualSystemID = id
        if let chapterID, system?.chapters.contains(where: { $0.id == chapterID }) != true {
            self.chapterID = nil
        }
        if isNew, !text.isEmpty, chapterID == nil { apply(text) }
    }

    private func pickChapter(_ id: String) {
        guard let location = syllabus.location(of: id) else { return }
        chapterID = id
        subjectID = location.subject.id
        systemID = location.system.id
        tagID = model.subjectTags.tag(forSubjectName: location.subject.name)?.id ?? tagID
        if let currentKind = kind, kindChoices.contains(currentKind) {
            // Keep chosen kind.
        } else {
            kind = .video
        }
        applySuggestedDurationIfAppropriate()
    }

    private func applySuggestedDurationIfAppropriate() {
        guard isNew, !userEditedDuration, parse.durationMinutes == nil,
              let suggested = chapterSuggestedVideoMinutes
        else { return }
        duration = suggested
    }

    /// Fills the fields from the typed text; only what it recognised.
    private func apply(_ newText: String) {
        parse = TaskTextParser.parse(
            newText,
            syllabus: syllabus,
            tags: model.subjectTags,
            defaultSubjectID: manualSubjectID,
            defaultSystemID: manualSystemID,
            defaultKind: manualKind
        )
        if let id = parse.tagID { tagID = id }
        if let id = parse.subjectID, id != subjectID {
            subjectID = id
            systemID = nil
            chapterID = nil
        }
        if let id = parse.systemID { systemID = id }
        if let k = parse.kind { kind = k }
        if let id = parse.chapterID {
            pickChapter(id)
        } else if let current = chapterID, parse.chapterIDs.contains(current) {
            // Preserve the chapter already chosen from `Which chapter?`.
        } else if parse.chapterIDs.count > 1 {
            chapterID = nil
        }
        if let d = parse.day { day = d; hasDay = true }
        if let d = parse.durationMinutes {
            duration = d
            if parse.startMinutes == nil, !hasTime { hasTime = true }
        } else {
            applySuggestedDurationIfAppropriate()
        }
        if let s = parse.startMinutes {
            hasDay = true
            hasTime = true
            start = date(atMinutes: s)
        } else if parse.wantsNextFreeSlot {
            let probe = PlanTask(title: "", day: parse.day ?? Date(), durationMinutes: max(5, duration))
            let slot: PlanSchedule.FreeSlot
            if let requestedDay = parse.day,
               let resolved = PlanSchedule.rescheduleToDay(
                   [probe],
                   day: requestedDay,
                   allTasks: model.tasks.tasks,
                   studyStartMinutes: model.state.settings.studyStartMinutes,
                   studyEndMinutes: model.state.settings.studyEndMinutes
               )[probe.id] {
                slot = resolved
            } else {
                slot = PlanSchedule.nextFreeSlot(
                    durationMinutes: max(5, duration),
                    existing: model.tasks.tasks,
                    studyStartMinutes: model.state.settings.studyStartMinutes,
                    studyEndMinutes: model.state.settings.studyEndMinutes
                )
            }
            day = slot.day
            hasDay = true
            hasTime = true
            start = date(atMinutes: slot.startMinutes)
        }
        title = parse.leftover
    }

    // MARK: Load and save

    private func populate() {
        guard !populated else { return }
        populated = true
        autoReflowOthers = defaultDynamicFlow
        switch target {
        case .new(let defaultDay, let startMinutes, let targetIsBreak):
            isBreak = targetIsBreak
            hasDay = defaultDay != nil || startMinutes != nil || targetIsBreak
            day = defaultDay ?? Date()
            if let startMinutes {
                hasTime = true
                start = date(atMinutes: startMinutes)
            } else if targetIsBreak {
                hasTime = true
            }
            if targetIsBreak {
                duration = max(5, model.state.settings.defaultBreakMinutes)
                title = "Break"
                textFocused = false
            } else {
                textFocused = true
            }
        case .edit(let task):
            isBreak = task.isBreak
            title = task.chapterID != nil && task.title == PlanTask.chapterTitle(chapterName(task) ?? "", kind: task.kind ?? .video) ? "" : task.title
            hasDay = task.day != nil
            day = task.day ?? Date()
            if let minutes = task.startMinutes {
                hasTime = true
                start = date(atMinutes: minutes)
                duration = task.durationMinutes ?? PlanTask.defaultDuration
            } else if let mins = task.durationMinutes {
                duration = mins
            }
            priority = task.priority
            repeats = task.repeats
            kind = task.kind ?? (task.chapterID != nil ? .video : nil)
            manualKind = kind
            tagID = model.tag(for: task)?.id
            if !task.isBreak {
                if let id = task.chapterID, let location = syllabus.location(of: id) {
                    subjectID = location.subject.id
                    systemID = location.system.id
                    chapterID = id
                    manualSubjectID = subjectID
                    manualSystemID = systemID
                } else if let tagID = tagID {
                    subjectID = syllabus.subjects.first { model.subjectTags.tag(forSubjectName: $0.name)?.id == tagID }?.id
                    manualSubjectID = subjectID
                }
            }
        }
    }

    private func chapterName(_ task: PlanTask) -> String? {
        task.chapterID.flatMap { syllabus.location(of: $0)?.chapter.name }
    }

    private var finalTitle: String {
        let typed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? autoTitle : typed
    }

    private var needsChapterChoice: Bool {
        !isBreak && isNew && parse.chapterIDs.count > 1 && chapterID == nil
    }

    private var canSave: Bool { !finalTitle.isEmpty && !needsChapterChoice }

    private func save() {
        guard canSave else { return }
        let cal = Calendar.current
        let plannedDay = hasDay ? cal.startOfDay(for: day) : nil
        let startMinutes = hasDay && hasTime ? minutes(of: start) : nil
        let shouldReflow = autoReflowOthers

        if isBreak {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedBreakTitle = trimmed.isEmpty ? "Break" : trimmed
            let breakDur = max(5, duration)
            switch target {
            case .new:
                let task = PlanTask(
                    title: resolvedBreakTitle,
                    day: plannedDay,
                    reminderMinutes: startMinutes,
                    durationMinutes: breakDur,
                    isBreak: true
                )
                Task {
                    if startMinutes != nil { _ = await PlanNotifications.requestAuthorization() }
                    await model.addTaskWithReflow(task, reflowOthers: shouldReflow)
                }
            case .edit(var task):
                let previous = task
                task.title = resolvedBreakTitle
                task.day = plannedDay
                task.startMinutes = startMinutes
                task.durationMinutes = breakDur
                task.subjectTagID = nil
                task.priority = 4
                task.repeats = .never
                task.chapterID = nil
                task.kind = nil
                task.isBreak = true
                let edited = task
                Task {
                    if startMinutes != nil { _ = await PlanNotifications.requestAuthorization() }
                    await model.editTaskWithReflow(edited, previous: previous, reflowOthers: shouldReflow)
                }
            }
            dismiss()
            return
        }

        var resolvedChapterID = chapterID
        var chapterKind: PlanItemKind? = resolvedChapterID != nil ? (kind ?? .video) : kind
        if resolvedChapterID == nil,
           let match = syllabus.resolveChapter(
               title: finalTitle,
               subjectID: subjectID,
               systemID: systemID,
               tagID: tagID,
               kind: chapterKind,
               tags: model.subjectTags
           ) {
            resolvedChapterID = match.chapterID
            chapterKind = chapterKind ?? match.kind ?? .video
        }
        let resolvedTagID: String?
        if let tagID {
            resolvedTagID = tagID
        } else if let cid = resolvedChapterID, let subj = syllabus.location(of: cid)?.subject {
            resolvedTagID = model.subjectTags.tag(forSubjectName: subj.name)?.id
        } else {
            resolvedTagID = nil
        }
        let savedTitle: String
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let cid = resolvedChapterID,
           let ch = syllabus.location(of: cid)?.chapter {
            savedTitle = PlanTask.chapterTitle(ch.name, kind: chapterKind ?? .video)
        } else {
            savedTitle = finalTitle
        }

        let fallbackSuggested = (chapterKind == .video) ? model.suggestedVideoMinutes(for: resolvedChapterID) : nil
        let savedDuration: Int? = if isNew, !userEditedDuration, parse.durationMinutes == nil, chapterID == nil, let suggested = fallbackSuggested {
            suggested
        } else if startMinutes != nil || chapterSuggestedVideoMinutes != nil || fallbackSuggested != nil || userEditedDuration {
            duration
        } else {
            nil
        }

        switch target {
        case .new:
            let task = PlanTask(
                title: savedTitle,
                day: plannedDay,
                reminderMinutes: startMinutes,
                durationMinutes: savedDuration,
                subjectTagID: resolvedTagID,
                priority: resolvedChapterID == nil ? priority : 4,
                repeats: resolvedChapterID == nil && hasDay ? repeats : .never,
                chapterID: resolvedChapterID,
                kind: chapterKind
            )
            Task {
                if startMinutes != nil { _ = await PlanNotifications.requestAuthorization() }
                await model.addTaskWithReflow(task, reflowOthers: shouldReflow)
            }
        case .edit(var task):
            let previous = task
            task.title = savedTitle
            task.day = plannedDay
            task.startMinutes = startMinutes
            task.durationMinutes = savedDuration
            task.subjectTagID = resolvedTagID
            task.priority = resolvedChapterID == nil ? priority : 4
            task.repeats = resolvedChapterID == nil && hasDay ? repeats : .never
            task.chapterID = resolvedChapterID
            task.kind = chapterKind
            task.isBreak = false
            let edited = task
            Task {
                if startMinutes != nil { _ = await PlanNotifications.requestAuthorization() }
                await model.editTaskWithReflow(edited, previous: previous, reflowOthers: shouldReflow)
            }
        }
        dismiss()
    }

    // MARK: Formatting

    private func nudgeStart(by delta: Int) {
        let cur = minutes(of: start)
        let clamped = max(0, min(24 * 60 - 5, PlanSchedule.snapToGrid(cur + delta)))
        start = date(atMinutes: clamped)
    }

    private func minutes(of date: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    private func date(atMinutes minutes: Int) -> Date {
        Calendar.current.date(bySettingHour: (minutes / 60) % 24, minute: minutes % 60, second: 0, of: Date()) ?? Date()
    }

    private func timeText(_ minutes: Int) -> String {
        date(atMinutes: minutes % (24 * 60)).formatted(date: .omitted, time: .shortened)
    }

    private func timeRange(_ start: Int, _ end: Int?) -> String {
        guard let end else { return timeText(start) }
        return "\(timeText(start)) – \(timeText(end))"
    }

    private func dayText(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInTomorrow(day) { return "Tomorrow" }
        return day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}

/// "45 min", "1 h", "1 h 30".
func durationText(_ minutes: Int) -> String {
    let h = minutes / 60, m = minutes % 60
    if h == 0 { return "\(m) min" }
    return m == 0 ? "\(h) h" : "\(h) h \(m)"
}
