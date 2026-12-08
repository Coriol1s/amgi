//
//  SubjectQBankEditorView.swift
//  PlanFeature
//
//  Dedicated QBank list editor and repair workspace: 1-tap duplicate & junk
//  cleanup, bulk QBank-to-Lecture system mapping, Medical Title Case
//  formatting, Schema import trigger, drag-reorder, and module editing.
//

import AppCore
import AppShared
import CoreTransferable
import Foundation
import SwiftUI
import Theme
import UI
import UniformTypeIdentifiers

struct SubjectQBankEditorView: View {
    let model: PlanModel
    let subjectID: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var draft: PlanSubject?
    @State private var dirty = false
    @State private var editingModuleID: String?
    @State private var showSystemMapper = false
    @State private var showSchemaImporter = false
    @State private var showAddAlert = false
    @State private var newModuleTitle = ""
    @State private var duplicateCount = 0
    @State private var suspiciousCount = 0

    private struct ModuleEditRef: Identifiable { let id: String }

    private struct QBankSectionGroup: Identifiable {
        let id: String
        let title: String
        let modules: [PlanQBankModule]
    }

    private var liveSubject: PlanSubject? {
        model.state.syllabus.subjects.first { $0.id == subjectID }
    }

    private func recomputeHealth() {
        guard let subject = draft else {
            duplicateCount = 0
            suspiciousCount = 0
            return
        }
        duplicateCount = QBankIndexExtractor.duplicateModuleGroupCount(in: subject)
        suspiciousCount = QBankIndexExtractor.suspiciousModuleCount(in: subject)
    }

    var body: some View {
        Group {
            if let subject = draft {
                let systemNameByID = Dictionary(uniqueKeysWithValues: subject.systems.map { ($0.id, $0.name) })
                List {
                    repairToolsSection(subject)
                    ForEach(groupedSections(subject.qbankModules)) { group in
                        moduleSection(group, in: subject, systemNameByID: systemNameByID)
                    }
                    Section {
                        Button {
                            showAddAlert = true
                        } label: {
                            Label("Add QBank Module", systemImage: "plus.circle")
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .navigationTitle("Edit \(subject.name) QBank")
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
            recomputeHealth()
        }
        .onChange(of: draft?.qbankModules) { _, _ in
            recomputeHealth()
        }
        .sheet(item: Binding(
            get: { editingModuleID.map(ModuleEditRef.init) },
            set: { editingModuleID = $0?.id }
        )) { ref in
            if let subject = draft,
               let module = subject.qbankModules.first(where: { $0.id == ref.id }) {
                NavigationStack {
                    QBankModuleEditSheet(
                        subject: subject,
                        module: module,
                        onApply: { updatedSubject in
                            draft = updatedSubject
                            dirty = true
                        }
                    )
                }
            }
        }
        .sheet(isPresented: $showSystemMapper) {
            if let subject = draft {
                NavigationStack {
                    QBankSystemMapperSheet(subject: subject) { updatedSubject in
                        draft = updatedSubject
                        dirty = true
                    }
                }
            }
        }
        .sheet(isPresented: $showSchemaImporter, onDismiss: {
            draft = liveSubject
            dirty = false
        }) {
            NavigationStack {
                QBankIndexImportView(
                    model: model,
                    initialSubjectID: subjectID,
                    initialKind: .schemaTopics
                )
            }
        }
        .alert("Add QBank Module", isPresented: $showAddAlert) {
            TextField("Module title (e.g. Diseases of Renal System)", text: $newModuleTitle)
            Button("Add") {
                addModule()
            }
            Button("Cancel", role: .cancel) {
                newModuleTitle = ""
            }
        }
    }

    // MARK: - Sections

    private func repairToolsSection(_ subject: PlanSubject) -> some View {
        let hasAnySchema = subject.qbankModules.contains { !$0.schemaTopics.isEmpty }
        return Section {
            if duplicateCount > 0 || suspiciousCount > 0 {
                VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                    Text(bannerHeadline)
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.warning)
                    Text("Merges duplicate OCR rows (keeping completion and scores), strips thumbnail text junk, formats Medical Title Case, and maps systems automatically.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                    Button {
                        Task {
                            if dirty, let d = draft {
                                await model.updateSubject(d)
                            }
                            _ = await model.deduplicateQBankModules(subjectID: subject.id)
                            draft = liveSubject
                            dirty = false
                        }
                    } label: {
                        Label("Clean & Merge QBank List Now", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.warning)
                }
                .padding(.vertical, AmgiSpacing.xs)
            }

            if model.isMatchingSchemas {
                VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                    ProgressView(value: model.schemaMatchProgress)
                    Text("Matching Schema topics with Anki flashcards…")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(.vertical, 4)
            } else {
                Button {
                    Task {
                        if dirty, let d = draft {
                            await model.updateSubject(d)
                            dirty = false
                        }
                        _ = await model.rematchAllQBankSchemas(subjectID: subject.id)
                        draft = liveSubject
                    }
                } label: {
                    Label("Match Lectures Using Schema", systemImage: "sparkles")
                }
                .disabled(!hasAnySchema)
            }

            Button {
                showSystemMapper = true
            } label: {
                Label("Map QBank Systems to Lecture Systems…", systemImage: "arrow.left.arrow.right")
            }

            Button {
                applyTitleCase()
            } label: {
                Label("Fix Capitalisation (Title Case)", systemImage: "textformat")
            }

            Button {
                showSchemaImporter = true
            } label: {
                Label("Import Marrow Schema Topics…", systemImage: "list.bullet.indent")
            }

            Button {
                renumberCleanly()
            } label: {
                Label("Renumber Modules Cleanly (01, 02, …)", systemImage: "list.number")
            }

            ShareLink(
                item: QBankMarkdownExport(modules: subject.qbankModules),
                preview: SharePreview("\(subject.name) QBank.md")
            ) {
                Label("Export QBank (Markdown)", systemImage: "square.and.arrow.up")
            }
            .disabled(subject.qbankModules.isEmpty)

            ShareLink(
                item: QBankJSONExport(modules: subject.qbankModules),
                preview: SharePreview("\(subject.name) QBank.json")
            ) {
                Label("Export QBank (JSON)", systemImage: "curlybraces")
            }
            .disabled(subject.qbankModules.isEmpty)
        } header: {
            Text("Repair Tools")
        }
    }

    private var bannerHeadline: String {
        if duplicateCount > 0 && suspiciousCount > 0 {
            return "\(duplicateCount) duplicate group\(duplicateCount == 1 ? "" : "s") · \(suspiciousCount) noisy OCR row\(suspiciousCount == 1 ? "" : "s")"
        }
        if duplicateCount > 0 {
            return "\(duplicateCount) duplicate QBank group\(duplicateCount == 1 ? "" : "s") detected"
        }
        return "\(suspiciousCount) noisy OCR row\(suspiciousCount == 1 ? "" : "s") detected"
    }

    private func moduleSection(
        _ group: QBankSectionGroup,
        in subject: PlanSubject,
        systemNameByID: [String: String]
    ) -> some View {
        Section {
            ForEach(group.modules) { mod in
                Button {
                    editingModuleID = mod.id
                } label: {
                    HStack(spacing: AmgiSpacing.sm) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: AmgiSpacing.xs) {
                                if let num = mod.number {
                                    Text(String(format: "%02d", num))
                                        .amgiFont(.captionBold, .monospacedDigits)
                                        .foregroundStyle(palette.accent)
                                }
                                Text(mod.title)
                                    .amgiFont(.body)
                                    .foregroundStyle(palette.textPrimary)
                            }
                            HStack(spacing: AmgiSpacing.sm) {
                                Text("\(mod.questionCount) MCQs")
                                    .foregroundStyle(palette.textSecondary)
                                if let sid = subject.resolvedSystemID(for: mod),
                                   let sysName = systemNameByID[sid] {
                                    Text("→ \(sysName)")
                                        .foregroundStyle(palette.info)
                                }
                                if !mod.schemaTopics.isEmpty {
                                    Text("\(mod.schemaTopics.count) schema")
                                        .foregroundStyle(palette.cardStateMature)
                                }
                                if !mod.linkedChapterIDs.isEmpty {
                                    Text("\(mod.linkedChapterIDs.count) lecture\(mod.linkedChapterIDs.count == 1 ? "" : "s")")
                                        .foregroundStyle(palette.info)
                                }
                            }
                            .amgiFont(.micro, .monospacedDigits)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textTertiary)
                    }
                }
            }
            .onDelete { offsets in
                deleteModules(inGroup: group, at: offsets)
            }
            .onMove { source, destination in
                moveModules(inGroup: group, from: source, to: destination)
            }
        } header: {
            Text("\(group.title) (\(group.modules.count))")
        }
    }

    private func groupedSections(_ modules: [PlanQBankModule]) -> [QBankSectionGroup] {
        var order: [String] = []
        var byKey: [String: [PlanQBankModule]] = [:]
        for mod in modules {
            let trimmed = mod.systemName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let key = trimmed.isEmpty ? "Unassigned" : trimmed
            if byKey[key] == nil {
                order.append(key)
                byKey[key] = []
            }
            byKey[key]?.append(mod)
        }
        return order.map { QBankSectionGroup(id: $0, title: $0, modules: byKey[$0] ?? []) }
    }

    // MARK: - Mutations

    private func saveDraft() {
        guard let updated = draft else { return }
        let formatted = SyllabusBuilder.normalizeCapitalization(in: updated)
        Task { await model.updateSubject(formatted) }
        draft = formatted
        dirty = false
    }

    private func applyTitleCase() {
        guard let current = draft else { return }
        draft = SyllabusBuilder.normalizeCapitalization(in: current)
        dirty = true
    }

    private func renumberCleanly() {
        guard var current = draft else { return }
        for idx in current.qbankModules.indices {
            current.qbankModules[idx].number = idx + 1
        }
        draft = current
        dirty = true
    }

    private func addModule() {
        let cleaned = SyllabusBuilder.medicalTitleCase(newModuleTitle)
        guard !cleaned.isEmpty, var current = draft else {
            newModuleTitle = ""
            return
        }
        let nextNum = (current.qbankModules.compactMap(\.number).max() ?? current.qbankModules.count) + 1
        current.qbankModules.append(
            PlanQBankModule(number: nextNum, title: cleaned, questionCount: 20)
        )
        draft = current
        dirty = true
        newModuleTitle = ""
    }

    private func deleteModules(inGroup group: QBankSectionGroup, at offsets: IndexSet) {
        guard var current = draft else { return }
        let removeIDs = Set(offsets.map { group.modules[$0].id })
        current.qbankModules.removeAll { removeIDs.contains($0.id) }
        draft = current
        dirty = true
    }

    private func moveModules(inGroup group: QBankSectionGroup, from source: IndexSet, to destination: Int) {
        guard var current = draft else { return }
        var reorderedGroup = group.modules
        reorderedGroup.move(fromOffsets: source, toOffset: destination)
        let groupIDs = Set(group.modules.map(\.id))
        var groupIter = reorderedGroup.makeIterator()
        current.qbankModules = current.qbankModules.map { mod in
            groupIDs.contains(mod.id) ? (groupIter.next() ?? mod) : mod
        }
        draft = current
        dirty = true
    }
}

// MARK: - System Mapper Sheet (1 tap per QBank Section -> Lecture System)

private struct QBankSystemMapperSheet: View {
    let subject: PlanSubject
    let onApply: (PlanSubject) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var mappings: [String: String?] = [:]

    private struct SectionRow: Identifiable {
        let name: String
        let count: Int
        var id: String { name }
    }

    private var sectionRows: [SectionRow] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for mod in subject.qbankModules {
            let trimmed = mod.systemName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let key = trimmed.isEmpty ? "Unassigned" : trimmed
            if counts[key] == nil { order.append(key) }
            counts[key, default: 0] += 1
        }
        return order.map { SectionRow(name: $0, count: counts[$0] ?? 0) }
    }

    var body: some View {
        Form {
            Section {
                ForEach(sectionRows) { row in
                    Picker(selection: Binding<String?>(
                        get: { mappings[row.name] ?? defaultSystemID(forSection: row.name) },
                        set: { mappings[row.name] = $0 }
                    )) {
                        Text("Unmapped").tag(String?.none)
                        ForEach(subject.systems) { sys in
                            Text(sys.name).tag(Optional(sys.id))
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                                .amgiFont(.bodyEmphasis)
                                .foregroundStyle(palette.textPrimary)
                            Text("\(row.count) module\(row.count == 1 ? "" : "s")")
                                .amgiFont(.micro)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                }
            } footer: {
                Text("Mapping QBank sections to your Lecture systems lets Plan Day automatically suggest the right QBank modules whenever you study a system — even with zero lecture links.")
            }
        }
        .navigationTitle("Map QBank Systems")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") { applyAndDismiss() }
            }
        }
        .onAppear {
            for row in sectionRows where mappings[row.name] == nil {
                mappings[row.name] = defaultSystemID(forSection: row.name)
            }
        }
    }

    private func defaultSystemID(forSection name: String) -> String? {
        if let mod = subject.qbankModules.first(where: {
            let k = ($0.systemName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            return (k.isEmpty ? "Unassigned" : k) == name
        }) {
            return subject.resolvedSystemID(for: mod)
        }
        return SyllabusBuilder.matchSystemID(forQBankSystemName: name, in: subject)
    }

    private func applyAndDismiss() {
        var copy = subject
        for i in copy.qbankModules.indices {
            let trimmed = copy.qbankModules[i].systemName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let key = trimmed.isEmpty ? "Unassigned" : trimmed
            if let mapped = mappings[key] {
                copy.qbankModules[i].systemID = mapped
                if let mapped,
                   key == "Modules" || key == "Unassigned" || key == "General",
                   let sys = copy.systems.first(where: { $0.id == mapped }) {
                    copy.qbankModules[i].systemName = sys.name
                }
            }
        }
        onApply(copy)
        dismiss()
    }
}

// MARK: - Single QBank Module Editor

private struct QBankModuleEditSheet: View {
    let subject: PlanSubject
    let module: PlanQBankModule
    let onApply: (PlanSubject) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var title: String
    @State private var number: Int
    @State private var hasNumber: Bool
    @State private var questionCount: Int
    @State private var systemID: String?
    @State private var customSystemName: String
    @State private var schemaTopics: [String]
    @State private var newTopic = ""
    @State private var linkedChapterIDs: [String]
    @State private var showLecturePicker = false
    @State private var mergeTargetID: String?
    @State private var isRematching = false
    @State private var rematchMessage: String?

    init(subject: PlanSubject, module: PlanQBankModule, onApply: @escaping (PlanSubject) -> Void) {
        self.subject = subject
        self.module = module
        self.onApply = onApply
        _title = State(initialValue: module.title)
        _number = State(initialValue: module.number ?? 1)
        _hasNumber = State(initialValue: module.number != nil)
        _questionCount = State(initialValue: max(1, module.questionCount))
        _systemID = State(initialValue: subject.resolvedSystemID(for: module))
        _customSystemName = State(initialValue: module.systemName ?? "")
        _schemaTopics = State(initialValue: module.schemaTopics)
        _linkedChapterIDs = State(initialValue: module.linkedChapterIDs)
    }

    var body: some View {
        Form {
            Section("Module Details") {
                TextField("Module title", text: $title)
                Toggle("Has module number", isOn: $hasNumber)
                if hasNumber {
                    Stepper("Number: \(String(format: "%02d", number))", value: $number, in: 1...500)
                }
                Stepper("\(questionCount) MCQs", value: $questionCount, in: 1...500)
            }

            Section {
                Picker("Lecture System", selection: $systemID) {
                    Text("Unmapped").tag(String?.none)
                    ForEach(subject.systems) { sys in
                        Text(sys.name).tag(Optional(sys.id))
                    }
                }
                TextField("Section label", text: $customSystemName)
            } header: {
                Text("System")
            }

            Section {
                ForEach(schemaTopics, id: \.self) { topic in
                    HStack {
                        Text(topic)
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Button {
                            schemaTopics.removeAll { $0 == topic }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(palette.danger)
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack {
                    TextField("Add Schema topic…", text: $newTopic)
                    Button("Add") {
                        let cleaned = SyllabusBuilder.medicalTitleCase(newTopic)
                        if !cleaned.isEmpty && !schemaTopics.contains(cleaned) {
                            schemaTopics.append(cleaned)
                        }
                        newTopic = ""
                    }
                    .disabled(newTopic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("Schema Topics (\(schemaTopics.count))")
            }

            Section {
                let linkedChapters = linkedChapterIDs.compactMap { cid in
                    subject.chapters.first { $0.id == cid }
                }
                if !linkedChapters.isEmpty {
                    ForEach(linkedChapters) { ch in
                        Text(ch.name)
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                Button {
                    showLecturePicker = true
                } label: {
                    Label(
                        linkedChapterIDs.isEmpty
                            ? "Link Lectures (optional)"
                            : "Linked to \(linkedChapterIDs.count) lecture\(linkedChapterIDs.count == 1 ? "" : "s")",
                        systemImage: "link"
                    )
                }
                if !schemaTopics.isEmpty {
                    Button {
                        Task {
                            isRematching = true
                            defer { isRematching = false }
                            let trimmedSys = customSystemName.trimmingCharacters(in: .whitespacesAndNewlines)
                            let matched = await PlanRepository.matchQBankSchemaToChapters(
                                schemaTopics: schemaTopics,
                                in: subject,
                                preferredSystemID: systemID,
                                moduleTitle: title,
                                systemName: trimmedSys.isEmpty ? module.systemName : trimmedSys
                            )
                            if !matched.isEmpty {
                                linkedChapterIDs = matched
                                if systemID == nil,
                                   let topID = matched.first,
                                   let sys = subject.systems.first(where: { $0.chapters.contains { $0.id == topID } }) {
                                    systemID = sys.id
                                }
                                rematchMessage = "Matched \(matched.count) lecture\(matched.count == 1 ? "" : "s") from Schema."
                            } else {
                                rematchMessage = "No confident lecture matches found."
                            }
                        }
                    } label: {
                        if isRematching {
                            HStack(spacing: AmgiSpacing.sm) {
                                ProgressView()
                                Text("Matching from Schema…")
                            }
                        } else {
                            Label("Re-match Lectures from Schema", systemImage: "sparkles")
                        }
                    }
                    .disabled(isRematching)
                }
                if let rematchMessage {
                    Text(rematchMessage)
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                }
            } header: {
                Text("Linked Lectures")
            }

            let others = subject.qbankModules.filter { $0.id != module.id }
            if !others.isEmpty {
                Section {
                    Picker("Merge into another module…", selection: $mergeTargetID) {
                        Text("Do not merge").tag(String?.none)
                        ForEach(others) { other in
                            Text(other.title).tag(Optional(other.id))
                        }
                    }
                } footer: {
                    Text("Moves this module's Schema topics and links into the target module and removes this duplicate row.")
                }
            }
        }
        .navigationTitle("Edit Module")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") { applyAndDismiss() }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .sheet(isPresented: $showLecturePicker) {
            NavigationStack {
                LectureLinkPickerView(
                    moduleTitle: title,
                    subject: subject,
                    selection: $linkedChapterIDs
                )
            }
        }
    }

    private func applyAndDismiss() {
        var copy = subject
        if let mergeID = mergeTargetID,
           let targetIdx = copy.qbankModules.firstIndex(where: { $0.id == mergeID }) {
            var seenSchema = Set(copy.qbankModules[targetIdx].schemaTopics.map(SyllabusBuilder.normalise))
            for s in schemaTopics where seenSchema.insert(SyllabusBuilder.normalise(s)).inserted {
                copy.qbankModules[targetIdx].schemaTopics.append(SyllabusBuilder.medicalTitleCase(s))
            }
            for cid in linkedChapterIDs where !copy.qbankModules[targetIdx].linkedChapterIDs.contains(cid) {
                copy.qbankModules[targetIdx].linkedChapterIDs.append(cid)
            }
            copy.qbankModules.removeAll { $0.id == module.id }
            onApply(copy)
            dismiss()
            return
        }

        guard let mIdx = copy.qbankModules.firstIndex(where: { $0.id == module.id }) else { return }
        var edited = copy.qbankModules[mIdx]
        edited.title = SyllabusBuilder.medicalTitleCase(title)
        edited.number = hasNumber ? number : nil
        edited.questionCount = questionCount
        edited.systemID = systemID
        let sysTrimmed = customSystemName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sysTrimmed.isEmpty {
            edited.systemName = SyllabusBuilder.medicalTitleCase(sysTrimmed)
        } else if let sid = systemID, let sys = subject.systems.first(where: { $0.id == sid }) {
            edited.systemName = sys.name
        } else {
            edited.systemName = nil
        }
        edited.schemaTopics = schemaTopics.map(SyllabusBuilder.medicalTitleCase)
        edited.linkedChapterIDs = linkedChapterIDs
        copy.qbankModules[mIdx] = edited
        onApply(copy)
        dismiss()
    }
}

private struct QBankMarkdownExport: Transferable, Sendable {
    let modules: [PlanQBankModule]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { item in
            Data(QBankIndexExtractor.exportMarkdown(for: item.modules).utf8)
        }
    }
}

private struct QBankJSONExport: Transferable, Sendable {
    let modules: [PlanQBankModule]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { item in
            Data(QBankIndexExtractor.exportJSON(for: item.modules).utf8)
        }
    }
}
