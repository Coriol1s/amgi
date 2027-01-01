//
//  PlanSheets.swift
//  PlanFeature
//
//  Sheets on the Plan tab: logging a QBank, plan settings (exam date and
//  goals), adding a subject from a pasted list, and setting up the
//  "after Marrow" Shortcuts prompt.
//

import AppCore
import AppShared
import SwiftUI
import Theme
import UI

// MARK: - Log QBank

struct LogQBankView: View {
    let model: PlanModel
    let chapterID: String
    var willSave: (() -> Void)? = nil
    var onSaved: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var correct = ""
    @State private var total = ""
    @FocusState private var focused: Field?

    private enum Field { case correct, total }

    private var chapterName: String {
        model.state.syllabus.location(of: chapterID)?.chapter.name ?? "Chapter"
    }

    private var result: QBankResult? {
        guard let c = Int(correct), let t = Int(total), t > 0, c >= 0, c <= t else { return nil }
        return QBankResult(correct: c, total: t)
    }

    var body: some View {
        Form {
            Section {
                Text(chapterName)
                    .amgiFont(.bodyEmphasis)
            }
            Section {
                LabeledContent("Correct") {
                    TextField("e.g. 42", text: $correct)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focused, equals: .correct)
                }
                LabeledContent("Questions") {
                    TextField("e.g. 60", text: $total)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focused, equals: .total)
                }
                if let result {
                    LabeledContent("Score", value: result.fraction.percentText)
                }
            } header: {
                Text("Score (optional)")
            } footer: {
                Text("Leave blank to just mark the QBank as done.")
            }
            if model.progress(chapterID).video == nil {
                Section {
                    Text("This also marks the chapter's video as watched.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
            }
        }
        .navigationTitle("Log QBank")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { save() }
                    .disabled(!correct.isEmpty && !total.isEmpty && result == nil)
            }
        }
        .onAppear {
            focused = .correct
            if let existing = model.progress(chapterID).qbankResult {
                correct = "\(existing.correct)"
                total = "\(existing.total)"
            }
        }
    }

    private func save() {
        let result = self.result
        let id = chapterID
        let needsVideo = model.progress(id).video == nil
        let willSave = self.willSave, onSaved = self.onSaved
        Task {
            willSave?()
            if needsVideo { await model.set(.video, chapterID: id, done: true, result: nil, reward: false) }
            await model.set(.qbank, chapterID: id, done: true, result: result)
            onSaved?()
        }
        dismiss()
    }
}

// MARK: - Settings

struct PlanSettingsView: View {
    @Environment(\.palette) private var palette
    let model: PlanModel
    let isFirstRun: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var draft = PlanSettings()
    @State private var hasExamDate = true
    @State private var customTarget = false
    @State private var confirmRemove: PlanSubject?
    @State private var reminders = PlanReminderSettings.load()
    @State private var confirmNewRound = false

    var body: some View {
        Form {
            if isFirstRun {
                Section {
                    Text("Set your exam date to start the countdown and pace check. You can change it any time from Plan settings.")
                        .amgiFont(.caption)
                }
            }
            Section("Exam") {
                TextField("Exam name", text: $draft.examName)
                DatePicker(
                    "Exam date",
                    selection: Binding(
                        get: { draft.examDate ?? defaultExamDate },
                        set: { draft.examDate = $0 }
                    ),
                    in: Date()...,
                    displayedComponents: .date
                )
            }
            Section {
                Toggle("Custom syllabus target", isOn: $customTarget)
                if customTarget {
                    DatePicker(
                        "Finish first pass by",
                        selection: Binding(
                            get: { draft.syllabusTargetDate ?? defaultTarget },
                            set: { draft.syllabusTargetDate = $0 }
                        ),
                        in: Date()...,
                        displayedComponents: .date
                    )
                }
            } header: {
                Text("Pace")
            } footer: {
                Text(customTarget
                     ? "Pace is measured against this date."
                     : "Pace is measured against 30 days before the exam, leaving a month for revision.")
            }
            Section("Daily goals") {
                Stepper("Videos: \(draft.dailyVideoGoal)", value: $draft.dailyVideoGoal, in: 0...10)
                Stepper("QBanks: \(draft.dailyQBankGoal)", value: $draft.dailyQBankGoal, in: 0...10)
                Stepper(
                    "Study hours: \(draft.dailyStudyMinutes == 0 ? "Off" : FocusFormat.duration(TimeInterval(draft.dailyStudyMinutes * 60)))",
                    value: $draft.dailyStudyMinutes,
                    in: 0...960,
                    step: 30
                )
            }
            Section {
                Picker("Start", selection: $draft.studyStartMinutes) {
                    ForEach(Array(stride(from: 5 * 60, through: 23 * 60, by: 30)), id: \.self) { m in
                        Text(PlanSettings.formatStudyMinute(m)).tag(m)
                    }
                }
                let minEnd = max(draft.studyStartMinutes + 60, 6 * 60)
                Picker("End", selection: $draft.studyEndMinutes) {
                    ForEach(Array(stride(from: minEnd, through: 28 * 60, by: 30)), id: \.self) { m in
                        Text(PlanSettings.formatStudyMinute(m)).tag(m)
                    }
                }
                .onChange(of: draft.studyStartMinutes) { _, newStart in
                    if draft.studyEndMinutes < newStart + 60 {
                        draft.studyEndMinutes = min(28 * 60, newStart + 60)
                    }
                }
            } header: {
                Text("Study hours")
            } footer: {
                Text("Default is 8:00 AM – 12:00 AM. Used when moving unfinished tasks to your closest free time.")
            }
            Section {
                Picker("Playback speed", selection: $draft.videoPlaybackSpeed) {
                    Text("1.0×").tag(1.0)
                    Text("1.25×").tag(1.25)
                    Text("1.5×").tag(1.5)
                    Text("1.75×").tag(1.75)
                    Text("2.0×").tag(2.0)
                }
                Picker("Notes & pause buffer", selection: $draft.videoNotesBufferPercent) {
                    Text("None").tag(0)
                    Text("+15%").tag(15)
                    Text("+25%").tag(25)
                    Text("+50%").tag(50)
                    Text("+75%").tag(75)
                    Text("+100%").tag(100)
                }
                Picker("Round up to", selection: $draft.videoRoundMinutes) {
                    Text("5 min").tag(5)
                    Text("10 min").tag(10)
                    Text("15 min").tag(15)
                }
            } header: {
                Text("Video duration estimate")
            } footer: {
                Text("Used to suggest task length from imported Marrow video times. Example: a 40 min video suggests \(durationText(draft.suggestedVideoMinutes(forRawMinutes: 40))), and 54 min suggests \(durationText(draft.suggestedVideoMinutes(forRawMinutes: 54))).")
            }
            Section {
                Toggle("Morning plan", isOn: $reminders.morningEnabled)
                if reminders.morningEnabled {
                    DatePicker("Time", selection: minutesBinding(\.morningMinutes), displayedComponents: .hourAndMinute)
                }
                Toggle("Evening nudge", isOn: $reminders.eveningEnabled)
                if reminders.eveningEnabled {
                    DatePicker("Time", selection: minutesBinding(\.eveningMinutes), displayedComponents: .hourAndMinute)
                }
                Toggle("Planning reminder", isOn: $reminders.planPromptEnabled)
                if reminders.planPromptEnabled {
                    Picker("Remind me to", selection: $reminders.planPromptTarget) {
                        ForEach(PlanReminderTargetDay.allCases) { target in
                            Text(target.title).tag(target)
                        }
                    }
                    .pickerStyle(.segmented)
                    DatePicker("Time", selection: minutesBinding(\.planPromptMinutes), displayedComponents: .hourAndMinute)
                }
            } header: {
                Text("Reminders")
            } footer: {
                Text("Morning & evening reminders summarise today's plan. The planning reminder opens Plan Day directly for Today or Tomorrow at a time you choose.")
            }
            Section {
                Picker("Default break length", selection: $draft.defaultBreakMinutes) {
                    ForEach([5, 10, 15, 20, 25, 30, 45, 60], id: \.self) { mins in
                        Text("\(mins) min").tag(mins)
                    }
                }
                Picker("Break-end alarm sound", selection: $draft.breakAlarmSoundStyle) {
                    ForEach(BreakAlarmSoundStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
            } header: {
                Text("Breaks & Alarm")
            } footer: {
                Text("Breaks auto-insert when study tasks reach 90+ minutes. Alerts fire only when a break finishes.")
            }
            Section {
                Picker("Intervals after completion", selection: $draft.spacedRevisionIntervals) {
                    Text("7 · 21 · 45 days").tag([7, 21, 45])
                    Text("3 · 10 · 30 days").tag([3, 10, 30])
                    Text("7 · 14 · 30 · 60 days").tag([7, 14, 30, 60])
                    Text("Off").tag([Int]())
                }
            } header: {
                Text("Spaced chapter revisions")
            } footer: {
                Text("Chapters whose video and QBank are finished resurface for quick notes revision after these intervals.")
            }
            Section {
                Toggle("Unsuspend cards when a video is watched", isOn: $draft.unsuspendOnWatched)
                Toggle("Celebrate finished chapters", isOn: $draft.celebrations)
            } header: {
                Text("Flashcards")
            } footer: {
                Text("With unsuspend on, ticking a chapter's video also unsuspends that chapter's cards, so you only review what you've studied.")
            }
            if !isFirstRun {
                Section {
                    LabeledContent("Current round", value: draft.roundName)
                    Button("Start \(PlanSettings.roundName(draft.currentRound + 1))…") { confirmNewRound = true }
                        .frame(minHeight: 44)
                } header: {
                    Text("Revision rounds")
                } footer: {
                    Text("A new round clears the video and QBank ticks so you can go through the syllabus again. Earlier rounds are kept.")
                }
            }
            if !isFirstRun {
                Section {
                    NavigationLink {
                        SubjectTagsView(model: model)
                    } label: {
                        Label("Subject Tags & Colours", systemImage: "tag")
                            .frame(minHeight: 44)
                    }
                } footer: {
                    Text("Each subject's colour is used for its tasks in the calendar.")
                }
            }
            Section {
                Toggle("Sync automatically", isOn: $reminders.autoSync)
            } footer: {
                Text("Syncs once a day, the first time you open Vitals that day. Tap Sync any time to sync sooner. Needs a sync server signed in under Settings.")
            }
            if !isFirstRun, !model.state.syllabus.subjects.isEmpty {
                Section {
                    ForEach(model.state.syllabus.subjects) { subject in
                        HStack {
                            Text(subject.name)
                            Spacer()
                            Text(subject.source == .tags ? "From tags" : "Pasted")
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                        .swipeActions {
                            if subject.source == .manual {
                                Button("Remove", role: .destructive) { confirmRemove = subject }
                            }
                        }
                    }
                    .onMove { from, to in
                        Task { await model.moveSubjects(from: from, to: to) }
                    }
                } header: {
                    Text("Subjects")
                } footer: {
                    Text("Subjects from tags update themselves when your decks change. Swipe a pasted subject to remove it.")
                }
            }
        }
        .navigationTitle(isFirstRun ? "Welcome to Plan" : "Plan Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isFirstRun {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isFirstRun ? "Start" : "Save") { save() }
            }
        }
        .interactiveDismissDisabled(isFirstRun)
        .onAppear {
            draft = model.state.settings
            if draft.examDate == nil { draft.examDate = defaultExamDate }
            customTarget = draft.syllabusTargetDate != nil
        }
        .confirmationDialog(
            "Start \(PlanSettings.roundName(draft.currentRound + 1))?",
            isPresented: $confirmNewRound,
            titleVisibility: .visible
        ) {
            Button("Start New Round") {
                Task { await model.startNextRound() }
                dismiss()
            }
        } message: {
            Text("All video and QBank ticks start empty again. \(draft.roundName) stays saved.")
        }
        .confirmationDialog(
            "Remove \(confirmRemove?.name ?? "subject")?",
            isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove Subject and Its Progress", role: .destructive) {
                if let id = confirmRemove?.id {
                    Task { await model.removeSubject(id: id) }
                }
                confirmRemove = nil
            }
        }
    }

    private var defaultExamDate: Date {
        Calendar.current.date(byAdding: .month, value: 4, to: Date()) ?? Date()
    }

    private var defaultTarget: Date {
        let exam = draft.examDate ?? defaultExamDate
        return Calendar.current.date(byAdding: .day, value: -30, to: exam) ?? exam
    }

    private func minutesBinding(_ path: WritableKeyPath<PlanReminderSettings, Int>) -> Binding<Date> {
        Binding(
            get: {
                let m = reminders[keyPath: path]
                return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                reminders[keyPath: path] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            }
        )
    }

    private func save() {
        reminders.save()
        let savedReminders = reminders
        let wantsNotifications = savedReminders.morningEnabled || savedReminders.eveningEnabled || savedReminders.planPromptEnabled
        var settings = draft
        if !customTarget { settings.syllabusTargetDate = nil }
        if settings.examName.trimmingCharacters(in: .whitespaces).isEmpty { settings.examName = "NEET PG" }
        Task {
            if wantsNotifications { _ = await PlanNotifications.requestAuthorization() }
            await PlanRepository.saveReminderSettings(savedReminders)
            await model.saveSettings(settings)
        }
        dismiss()
    }
}

// MARK: - Add subject

struct AddSubjectView: View {
    @Environment(\.palette) private var palette
    let model: PlanModel

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var text = ""

    private var preview: PlanSubject {
        SyllabusBuilder.subject(named: name.isEmpty ? "New subject" : name, fromText: text)
    }

    var body: some View {
        Form {
            Section("Subject") {
                HStack {
                    TextField("Name, e.g. Anatomy", text: $name)
                    Menu {
                        ForEach(model.subjectTags.tags) { tag in
                            Button(tag.name) { name = tag.name }
                        }
                    } label: {
                        Image(systemName: "list.bullet")
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Pick a subject")
                }
            }
            Section {
                TextEditor(text: $text)
                    .frame(minHeight: 200)
                    .amgiFont(.body)
                    .autocorrectionDisabled()
            } header: {
                Text("Chapters")
            } footer: {
                Text("Format:\n# System Name\n01 Chapter One\n02 Chapter Two\n\nLines starting with `#` (or in CAPITALS, ending with `:`) start a system; lines underneath become chapters. Page numbers, dot leaders, bullets, and \"Contents\" are stripped automatically.")
            }
            if !text.isEmpty {
                let p = preview
                Section {
                    ForEach(p.systems) { system in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(system.name).bold()
                            ForEach(Array(system.chapters.enumerated()), id: \.offset) { index, chapter in
                                Text("\(String(format: "%02d", index + 1))  \(chapter.name)")
                                    .amgiFont(.caption)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("Preview · \(p.systems.count) system\(p.systems.count == 1 ? "" : "s"), \(p.chapters.count) chapter\(p.chapters.count == 1 ? "" : "s")")
                } footer: {
                    Text("Each chapter gets a tag like \(p.chapters.first?.tag ?? "Marrow_ED8::Subject::System::01_Chapter"). Cards you make later with that tag count toward the chapter.")
                }
            }
        }
        .navigationTitle("Add Subject")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") {
                    let subject = SyllabusBuilder.subject(named: name, fromText: text)
                    Task { await model.addSubject(subject) }
                    dismiss()
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || preview.chapters.isEmpty)
            }
        }
    }
}

// MARK: - Marrow prompt help

struct MarrowPromptHelpView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        List {
            Section {
                Text("Start a timer on a video or QBank task and Vitals offers to open Marrow. When you close Marrow, the timer's Live Activity asks \"Closed Marrow?\" with Mark Watched (or Log Score) and Not Now buttons. On iPad, where there's no Live Activity, a notification asks instead: hold it for the buttons.")
            }
            Section("Ask when Marrow closes") {
                step(1, "In Shortcuts, tap Automation, then New Automation.")
                step(2, "Choose App, pick Marrow, select \"Is Closed\" and \"Run Immediately\".")
                step(3, "Tap New Blank Automation and add \"Marrow Closed\" from Vitals, then tap Done.")
            }
            Section("Without a timer") {
                Text("To mark the next video whenever you close Marrow, use \"Mark Video Watched\" in step 2 instead, with \"Ask First\" on.")
                Label("Say \"Mark video watched in Vitals\" to Siri.", systemImage: "mic")
                Label("Settings › Accessibility › Touch › Back Tap › Double Tap › Mark Video Watched.", systemImage: "hand.tap")
                Label("Add the Up Next widget and tap Watched.", systemImage: "square.grid.2x2")
            }
        }
        .navigationTitle("Marrow & the Timer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)")
                .amgiFont(.bodyEmphasis)
                .frame(width: 28, height: 28)
                .background(Circle().fill(palette.accent.opacity(0.15)))
            Text(text)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Up Next Subjects & Systems

struct UpNextSystemsSheet: View {
    let model: PlanModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        List {
            if model.state.syllabus.subjects.isEmpty {
                ContentUnavailableView(
                    "No subjects yet",
                    systemImage: "books.vertical",
                    description: Text("Import decks or add a subject first to choose subjects or systems for Up Next.")
                )
            } else {
                Section {
                    Text("Toggle a subject header to show its next task across all systems as its own row, or toggle individual systems below.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }

                ForEach(model.state.syllabus.subjects) { subject in
                    if !subject.systems.isEmpty {
                        Section {
                            ForEach(subject.systems) { system in
                                systemRow(system, subject: subject)
                            }
                        } header: {
                            subjectHeader(subject)
                        }
                    }
                }
            }
        }
        .navigationTitle("Up Next")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    private func subjectHeader(_ subject: PlanSubject) -> some View {
        let dotColor = model.color(for: model.subjectTags.tag(forSubjectName: subject.name)) ?? palette.accent
        let subjectBinding = Binding(
            get: { model.isSubjectTrackedInUpNext(subject.id) },
            set: { tracked in
                Task { await model.setSubjectTracking(subjectID: subject.id, tracked: tracked) }
            }
        )
        return HStack(spacing: AmgiSpacing.sm) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
            Text(subject.name)
                .textCase(nil)
                .amgiFont(.bodyEmphasis)
                .foregroundStyle(palette.textPrimary)
            Spacer()
            Toggle(subject.name, isOn: subjectBinding)
                .labelsHidden()
        }
    }

    private func systemRow(_ system: PlanSystem, subject: PlanSubject) -> some View {
        let tally = PlanMath.tally(system.chapters, progress: model.state.progress)
        let remaining = max(0, tally.chapters - tally.complete)
        let dotColor = model.color(for: model.subjectTags.tag(forSubjectName: subject.name)) ?? palette.accent
        let binding = Binding(
            get: { model.isSystemShownInUpNext(system.id) },
            set: { shown in
                Task { await model.setSystemVisibility(systemID: system.id, shown: shown) }
            }
        )
        return Toggle(isOn: binding) {
            HStack(spacing: AmgiSpacing.sm) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(system.name)
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Text(remaining == 0 ? "All \(tally.chapters) chapters complete" : "\(remaining) of \(tally.chapters) chapters left")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
            }
        }
    }
}
