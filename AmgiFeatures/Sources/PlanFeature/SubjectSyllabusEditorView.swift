//
//  SubjectSyllabusEditorView.swift
//  PlanFeature
//
//  Lets the user repair screwed-up lecture lists without losing flashcards or
//  progress: 1-tap duplicate merger (for shifted numbers separating durations
//  and tags), drag-reorder, rename, move across systems, merge two lectures,
//  link 0/1/many Anki tags independently, or rebuild from a video recording.
//

import AppCore
import AppShared
import Foundation
import SwiftUI
import Theme
import UI

struct SubjectSyllabusEditorView: View {
    let model: PlanModel
    let subjectID: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var draft: PlanSubject?
    @State private var dirty = false
    @State private var showAddLectureForSystemID: String?
    @State private var newLectureTitle = ""
    @State private var showAddSystemAlert = false
    @State private var newSystemName = ""
    @State private var editingChapterRef: ChapterEditRef?
    @State private var showRebuildImporter = false

    private struct ChapterEditRef: Identifiable {
        let systemID: String
        let chapterID: String
        var id: String { "\(systemID)::\(chapterID)" }
    }

    private var liveSubject: PlanSubject? {
        model.state.syllabus.subjects.first { $0.id == subjectID }
    }

    private var duplicateCount: Int {
        draft.map(SyllabusBuilder.duplicateGroupCount) ?? 0
    }

    var body: some View {
        Group {
            if let subject = draft {
                List {
                    repairBannerSection(subject)
                    protectionSection(subject)
                    ForEach(subject.systems) { system in
                        systemSection(system)
                    }
                    addSystemSection
                }
                .listStyle(.insetGrouped)
                .navigationTitle("Edit \(subject.name)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        EditButton()
                        if dirty {
                            Button("Save") { saveDraft() }
                                .amgiFont(.bodyEmphasis)
                        }
                    }
                }
            } else {
                ContentUnavailableView("Subject removed", systemImage: "books.vertical")
            }
        }
        .onAppear {
            if draft == nil { draft = liveSubject }
        }
        .sheet(item: $editingChapterRef) { ref in
            if let sIdx = draft?.systems.firstIndex(where: { $0.id == ref.systemID }),
               let cIdx = draft?.systems[sIdx].chapters.firstIndex(where: { $0.id == ref.chapterID }),
               let subject = draft {
                NavigationStack {
                    ChapterEditSheet(
                        model: model,
                        subject: subject,
                        systemIndex: sIdx,
                        chapterIndex: cIdx,
                        onApply: { updatedSubject in
                            draft = updatedSubject
                            dirty = true
                        }
                    )
                }
            }
        }
        .sheet(isPresented: $showRebuildImporter, onDismiss: {
            draft = liveSubject
            dirty = false
        }) {
            NavigationStack {
                VideoDurationImportView(
                    model: model,
                    initialSubjectID: subjectID,
                    initialAction: .rebuildLectures
                )
            }
        }
        .alert("Add System / Unit", isPresented: $showAddSystemAlert) {
            TextField("System name (e.g. Endocrine)", text: $newSystemName)
            Button("Add") {
                addSystem()
            }
            Button("Cancel", role: .cancel) { newSystemName = "" }
        }
        .alert(
            "Add Lecture",
            isPresented: Binding(
                get: { showAddLectureForSystemID != nil },
                set: { if !$0 { showAddLectureForSystemID = nil; newLectureTitle = "" } }
            )
        ) {
            TextField("Lecture title", text: $newLectureTitle)
            Button("Add") {
                if let sid = showAddLectureForSystemID { addLecture(to: sid) }
            }
            Button("Cancel", role: .cancel) {
                showAddLectureForSystemID = nil
                newLectureTitle = ""
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private func repairBannerSection(_ subject: PlanSubject) -> some View {
        Section {
            if duplicateCount > 0 {
                VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                    Text("\(duplicateCount) duplicate chapter group\(duplicateCount == 1 ? "" : "s") detected")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.warning)
                    Text("Merges shifted duplicates (keeping video lengths, Anki card tags, and completion dates together) and pins this list against Anki tag re-imports.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                    Button {
                        Task {
                            _ = await model.deduplicateSubject(subjectID: subject.id)
                            draft = liveSubject
                            dirty = false
                        }
                    } label: {
                        Label("Merge \(duplicateCount) Duplicate Group\(duplicateCount == 1 ? "" : "s") Now", systemImage: "arrow.triangle.merge")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.warning)
                }
                .padding(.vertical, AmgiSpacing.xs)
            }

            Button {
                showRebuildImporter = true
            } label: {
                Label("Rebuild Lecture List from Video Recording…", systemImage: "record.circle")
            }

            Button {
                renumberAll()
            } label: {
                Label("Renumber Chapters Cleanly (01, 02, …)", systemImage: "list.number")
            }

            Button {
                if let current = draft {
                    draft = SyllabusBuilder.normalizeCapitalization(in: current)
                    dirty = true
                }
            } label: {
                Label("Fix Capitalisation (Title Case)", systemImage: "textformat")
            }
        } header: {
            Text("Repair Tools")
        }
    }

    private func protectionSection(_ subject: PlanSubject) -> some View {
        Section {
            Toggle(
                "Lock custom lecture list",
                isOn: Binding(
                    get: { subject.customEdited },
                    set: { val in
                        draft?.customEdited = val
                        dirty = true
                    }
                )
            )
        } footer: {
            Text("When locked, Anki syncs will never inject new tag chapters or overwrite your custom numbering and topic names.")
        }
    }

    private func systemSection(_ system: PlanSystem) -> some View {
        Section {
            ForEach(system.chapters) { chapter in
                Button {
                    editingChapterRef = ChapterEditRef(systemID: system.id, chapterID: chapter.id)
                } label: {
                    HStack(spacing: AmgiSpacing.sm) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(chapter.name)
                                .amgiFont(.body)
                                .foregroundStyle(palette.textPrimary)
                            HStack(spacing: AmgiSpacing.sm) {
                                if let mins = model.rawVideoMinutes(for: chapter.id) {
                                    Text("\(mins)m")
                                        .foregroundStyle(palette.info)
                                }
                                let tagCount = chapter.allTags.count
                                Text(tagCount == 0 ? "No linked cards" : "\(tagCount) Anki tag\(tagCount == 1 ? "" : "s")")
                                    .foregroundStyle(tagCount == 0 ? palette.textTertiary : palette.cardStateMature)
                            }
                            .amgiFont(.micro)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textTertiary)
                    }
                }
            }
            .onDelete { offsets in
                deleteChapters(in: system.id, at: offsets)
            }
            .onMove { source, destination in
                moveChapters(in: system.id, from: source, to: destination)
            }

            Button {
                showAddLectureForSystemID = system.id
            } label: {
                Label("Add Lecture to \(system.name)", systemImage: "plus.circle")
                    .amgiFont(.captionBold)
            }
        } header: {
            Text("\(system.name) (\(system.chapters.count))")
        }
    }

    private var addSystemSection: some View {
        Section {
            Button {
                showAddSystemAlert = true
            } label: {
                Label("Add System / Unit", systemImage: "folder.badge.plus")
            }
        }
    }

    // MARK: - Mutations

    private func saveDraft() {
        guard var updated = draft else { return }
        updated.customEdited = true
        Task { await model.updateSubject(updated) }
        draft = updated
        dirty = false
    }

    private func addSystem() {
        let name = newSystemName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, draft != nil else { return }
        let sys = PlanSystem(
            id: "\(subjectID)::sys::\(UUID().uuidString)",
            name: name,
            chapters: []
        )
        draft?.systems.append(sys)
        draft?.customEdited = true
        dirty = true
        newSystemName = ""
    }

    private func addLecture(to systemID: String) {
        let title = newLectureTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty,
              let sIdx = draft?.systems.firstIndex(where: { $0.id == systemID }) else { return }
        let ch = PlanChapter(id: "\(systemID)::lec::\(UUID().uuidString)", name: title)
        draft?.systems[sIdx].chapters.append(ch)
        draft?.customEdited = true
        dirty = true
        showAddLectureForSystemID = nil
        newLectureTitle = ""
    }

    private func deleteChapters(in systemID: String, at offsets: IndexSet) {
        guard let sIdx = draft?.systems.firstIndex(where: { $0.id == systemID }) else { return }
        var chapters = draft?.systems[sIdx].chapters ?? []
        for idx in offsets.sorted(by: >) {
            chapters.remove(at: idx)
        }
        draft?.systems[sIdx].chapters = chapters
        draft?.customEdited = true
        dirty = true
    }

    private func moveChapters(in systemID: String, from source: IndexSet, to destination: Int) {
        guard let sIdx = draft?.systems.firstIndex(where: { $0.id == systemID }) else { return }
        var chapters = draft?.systems[sIdx].chapters ?? []
        chapters.move(fromOffsets: source, toOffset: destination)
        draft?.systems[sIdx].chapters = chapters
        draft?.customEdited = true
        dirty = true
    }

    private func renumberAll() {
        guard var updated = draft else { return }
        var globalIdx = 1
        for sIdx in updated.systems.indices {
            for cIdx in updated.systems[sIdx].chapters.indices {
                let raw = updated.systems[sIdx].chapters[cIdx].name
                let stripped = SyllabusBuilder.stripLeadingNumber(raw)
                let base = stripped.isEmpty ? raw : stripped
                updated.systems[sIdx].chapters[cIdx].name = String(format: "%02d %@", globalIdx, base)
                globalIdx += 1
            }
        }
        updated.customEdited = true
        draft = updated
        dirty = true
    }
}

private struct ChapterEditSheet: View {
    let model: PlanModel
    let subject: PlanSubject
    let systemIndex: Int
    let chapterIndex: Int
    let onApply: (PlanSubject) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var name: String
    @State private var targetSystemID: String
    @State private var linkedTags: [String]
    @State private var videoMinutes: Int
    @State private var availableTags: [String] = []
    @State private var loadingTags = false
    @State private var showTagPicker = false
    @State private var mergeTargetChapterID: String?

    private var chapter: PlanChapter { subject.systems[systemIndex].chapters[chapterIndex] }

    init(
        model: PlanModel,
        subject: PlanSubject,
        systemIndex: Int,
        chapterIndex: Int,
        onApply: @escaping (PlanSubject) -> Void
    ) {
        self.model = model
        self.subject = subject
        self.systemIndex = systemIndex
        self.chapterIndex = chapterIndex
        self.onApply = onApply
        let ch = subject.systems[systemIndex].chapters[chapterIndex]
        _name = State(initialValue: ch.name)
        _targetSystemID = State(initialValue: subject.systems[systemIndex].id)
        _linkedTags = State(initialValue: ch.allTags)
        _videoMinutes = State(initialValue: model.rawVideoMinutes(for: ch.id) ?? 0)
    }

    var body: some View {
        Form {
            Section("Topic") {
                TextField("Lecture title", text: $name)
                Picker("System", selection: $targetSystemID) {
                    ForEach(subject.systems) { sys in
                        Text(sys.name).tag(sys.id)
                    }
                }
                Stepper(
                    videoMinutes > 0 ? "Length: \(videoMinutes) min" : "Length: Not set",
                    value: $videoMinutes,
                    in: 0...600,
                    step: 5
                )
            }

            Section {
                if linkedTags.isEmpty {
                    Text("No flashcard tags linked")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textTertiary)
                } else {
                    ForEach(linkedTags, id: \.self) { tag in
                        HStack {
                            Text(SyllabusBuilder.displayName(tag))
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textPrimary)
                            Spacer()
                            Button {
                                linkedTags.removeAll { $0 == tag }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(palette.danger)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Button {
                    showTagPicker = true
                } label: {
                    Label(
                        loadingTags ? "Loading Anki tags…" : "Attach Flashcard Tags…",
                        systemImage: "tag"
                    )
                }
                .disabled(loadingTags)
            } header: {
                Text("Linked Anki Flashcards (0, 1 or many)")
            } footer: {
                Text("Flashcard links work independently from the lecture title and number.")
            }

            let otherChapters = subject.chapters.filter { $0.id != chapter.id }
            if !otherChapters.isEmpty {
                Section {
                    Picker("Merge into another lecture…", selection: $mergeTargetChapterID) {
                        Text("Do not merge").tag(String?.none)
                        ForEach(otherChapters) { other in
                            Text(other.name).tag(Optional(other.id))
                        }
                    }
                } footer: {
                    Text("Combines this lecture's tags and length into the chosen chapter and removes this entry.")
                }
            }
        }
        .navigationTitle("Edit Lecture")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") { applyAndDismiss() }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .task {
            loadingTags = true
            availableTags = await model.fetchAvailableTags(for: subject.name)
            loadingTags = false
        }
        .sheet(isPresented: $showTagPicker) {
            NavigationStack {
                TagMultiPickerSheet(availableTags: availableTags, selectedTags: $linkedTags)
            }
        }
    }

    private func applyAndDismiss() {
        var updated = subject
        updated.customEdited = true

        if let mergeID = mergeTargetChapterID,
           let targetSysIdx = updated.systems.firstIndex(where: { $0.chapters.contains { $0.id == mergeID } }),
           let targetChIdx = updated.systems[targetSysIdx].chapters.firstIndex(where: { $0.id == mergeID }) {
            var mergedTags = updated.systems[targetSysIdx].chapters[targetChIdx].allTags
            for t in linkedTags where !mergedTags.contains(t) { mergedTags.append(t) }
            updated.systems[targetSysIdx].chapters[targetChIdx].setLinkedTags(mergedTags)
            if videoMinutes > 0, (model.rawVideoMinutes(for: mergeID) ?? 0) <= 0 {
                Task { await model.saveVideoDurations([mergeID: videoMinutes]) }
            }
            updated.systems[systemIndex].chapters.remove(at: chapterIndex)
            onApply(updated)
            dismiss()
            return
        }

        var edited = chapter
        edited.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.setLinkedTags(linkedTags)

        if targetSystemID == subject.systems[systemIndex].id {
            updated.systems[systemIndex].chapters[chapterIndex] = edited
        } else if let newSysIdx = updated.systems.firstIndex(where: { $0.id == targetSystemID }) {
            updated.systems[systemIndex].chapters.remove(at: chapterIndex)
            updated.systems[newSysIdx].chapters.append(edited)
        }

        if videoMinutes > 0 {
            Task { await model.saveVideoDurations([edited.id: videoMinutes]) }
        }
        onApply(updated)
        dismiss()
    }
}

private struct TagMultiPickerSheet: View {
    let availableTags: [String]
    @Binding var selectedTags: [String]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var search = ""

    private var filtered: [String] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return availableTags }
        return availableTags.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        List {
            ForEach(filtered, id: \.self) { tag in
                let isSelected = selectedTags.contains(tag)
                Button {
                    if isSelected {
                        selectedTags.removeAll { $0 == tag }
                    } else {
                        selectedTags.append(tag)
                    }
                } label: {
                    HStack {
                        Text(SyllabusBuilder.displayName(tag))
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(palette.accent)
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Filter Anki tags")
        .navigationTitle("Select Card Tags")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }
}
