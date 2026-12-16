//
//  LoggedTimeSection.swift
//  PlanFeature
//
//  The "Logged time" part of the task editor: the sessions the timer logged
//  for a task, each editable or deletable, and a way to add time by hand for
//  a task done without the timer. Editing logged time never moves the
//  planned block or the tasks after it.
//

import AppCore
import SwiftUI
import Theme
import UI

struct LoggedTimeSection: View {
    let model: PlanModel
    let task: PlanTask

    @Environment(\.palette) private var palette
    @State private var sessions: [FocusSession] = []
    @State private var loaded = false
    @State private var editing: LoggedSessionEdit?

    private var focus: FocusModel { FocusModel.shared }

    var body: some View {
        Section {
            if sessions.isEmpty {
                Text(loaded ? "No time logged" : "Loading…")
                    .foregroundStyle(palette.textSecondary)
            }
            ForEach(sessions) { session in
                Button {
                    editing = LoggedSessionEdit(existing: session, task: task)
                } label: {
                    row(session)
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        Task {
                            await focus.deleteLoggedSession(session)
                            await reload()
                        }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            Button {
                editing = LoggedSessionEdit(adding: task, plannedStart: plannedStart, plannedMinutes: plannedMinutes)
            } label: {
                Label("Add logged time", systemImage: "plus.circle")
            }
        } header: {
            Text("Logged time")
        } footer: {
            Text("Changing logged time doesn't move the task on the calendar.")
        }
        .task { await reload() }
        .sheet(item: $editing) { edit in
            NavigationStack {
                LoggedSessionEditor(
                    edit: edit,
                    onSaved: { await reload() },
                    onClose: { editing = nil }
                )
            }
            .presentationDetents([.medium])
        }
    }

    private var plannedStart: Date? {
        guard let day = task.day, let minutes = task.startMinutes else { return nil }
        return Calendar.current.date(byAdding: .minute, value: minutes, to: Calendar.current.startOfDay(for: day))
    }

    private var plannedMinutes: Int {
        max(5, task.durationMinutes ?? PlanTask.defaultDuration)
    }

    private func reload() async {
        sessions = await focus.loggedSessions(for: task)
        loaded = true
    }

    private func row(_ session: FocusSession) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Self.time(session.startedAt)) – \(Self.time(session.endedAt))")
                    .foregroundStyle(palette.textPrimary)
                if session.isManual {
                    Text("Added by hand")
                        .font(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            Spacer()
            Text(FocusFormat.duration(session.activeSeconds))
                .foregroundStyle(palette.textSecondary)
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(palette.textSecondary)
        }
        .contentShape(Rectangle())
    }

    private static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

/// What the logged-time editor is changing: a session, or a new one.
struct LoggedSessionEdit: Identifiable {
    let id = UUID()
    var existing: FocusSession?
    var task: PlanTask
    var start: Date
    var minutes: Int

    init(existing: FocusSession, task: PlanTask) {
        self.existing = existing
        self.task = task
        self.start = existing.startedAt
        self.minutes = max(1, Int((existing.activeSeconds / 60).rounded()))
    }

    init(adding task: PlanTask, plannedStart: Date?, plannedMinutes: Int) {
        self.existing = nil
        self.task = task
        self.start = plannedStart ?? Date()
        self.minutes = plannedMinutes
    }
}

struct LoggedSessionEditor: View {
    @State var edit: LoggedSessionEdit
    var onSaved: () async -> Void
    /// Closes just this sheet. (The environment's dismiss closed the task
    /// editor underneath it as well.)
    var onClose: () -> Void

    init(edit: LoggedSessionEdit, onSaved: @escaping () async -> Void, onClose: @escaping () -> Void) {
        _edit = State(initialValue: edit)
        self.onSaved = onSaved
        self.onClose = onClose
    }

    private var end: Date { edit.start.addingTimeInterval(TimeInterval(edit.minutes * 60)) }

    var body: some View {
        Form {
            Section {
                DatePicker("Started", selection: $edit.start)
                Stepper(value: $edit.minutes, in: 1...720, step: 5) {
                    HStack {
                        Text("Time studied")
                        Spacer()
                        Text(FocusFormat.duration(TimeInterval(edit.minutes * 60)))
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("Ends")
                    Spacer()
                    Text(end.formatted(date: .omitted, time: .shortened))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(edit.existing == nil ? "Add logged time" : "Edit logged time")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { onClose() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Task {
                        await save()
                        await onSaved()
                        onClose()
                    }
                }
                .bold()
            }
        }
    }

    private func save() async {
        let focus = FocusModel.shared
        let seconds = TimeInterval(edit.minutes * 60)
        if var session = edit.existing {
            let previousStart = session.startedAt
            session.startedAt = edit.start
            session.endedAt = end
            session.activeSeconds = seconds
            await focus.saveLoggedSession(session, previousStart: previousStart)
        } else {
            await focus.addManualSession(for: edit.task, startedAt: edit.start, seconds: seconds)
        }
    }
}
