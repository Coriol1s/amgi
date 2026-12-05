//
//  QBankImportViews.swift
//  PlanFeature
//
//  Add QBank questions: pick screenshots (or type one), check what was
//  read, choose chapters, add the cards.
//

import AppCore
import PhotosUI
import SwiftUI
import Theme
import UI

struct AddQuestionsView: View {
    @State private var model: QBankImportModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var editing: UUID?
    @State private var typing = false
    @State private var choosingChapterForAll = false

    init(plan: PlanModel) {
        _model = State(initialValue: QBankImportModel(plan: plan))
    }

    var body: some View {
        Group {
            switch model.phase {
            case .start: startView
            case .reading(let done, let total): progress("Reading screenshot \(min(done + 1, total)) of \(total)…", Double(done) / Double(max(1, total)))
            case .review: reviewView
            case .adding(let done, let total): progress("Adding \(done) of \(total)…", Double(done) / Double(max(1, total)))
            case .finished(let added): finishedView(added)
            }
        }
        .navigationTitle("Add QBank Questions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(model.phase == .review ? "Cancel" : "Close") { dismiss() }
            }
            if model.phase == .review {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add \(model.includedCount)") { Task { await model.addAll() } }
                        .disabled(model.includedCount == 0)
                }
            }
        }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await loadPicked(items) }
        }
        .sheet(isPresented: $typing) {
            NavigationStack {
                ImportItemEditView(model: model, item: ImportItem(
                    question: ParsedQuestion(), chapterID: model.plan.nextVideo?.chapterID, style: .recall, reverse: false
                ), isNew: true)
            }
        }
        .sheet(item: Binding(get: { editing.map(EditRef.init) }, set: { editing = $0?.id })) { ref in
            if let item = model.items.first(where: { $0.id == ref.id }) {
                NavigationStack { ImportItemEditView(model: model, item: item, isNew: false) }
            }
        }
        .sheet(isPresented: $choosingChapterForAll) {
            NavigationStack {
                ChapterPickerView(syllabus: model.plan.state.syllabus, selection: nil) { id in
                    model.setChapterForAll(id)
                }
            }
        }
        .task { await model.countNewScreenshots() }
    }

    private struct EditRef: Identifiable { let id: UUID }

    // MARK: Start

    private var startView: some View {
        List {
            Section {
                Text("Screenshot Marrow's answer screen for questions you couldn't solve, with the question, the options and the green correct answer in view. Long explanations can go over several screenshots: Vitals joins them.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            }
            Section {
                Button {
                    Task { await model.readNewScreenshots() }
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("New Screenshots")
                            Text(newScreenshotsCaption)
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                    } icon: {
                        Image(systemName: "camera.viewfinder")
                    }
                    .frame(minHeight: 44)
                }
                PhotosPicker(selection: $pickerItems, maxSelectionCount: 60, selectionBehavior: .ordered, matching: .screenshots) {
                    Label("Choose Screenshots…", systemImage: "photo.on.rectangle")
                        .frame(minHeight: 44)
                }
                Button {
                    typing = true
                } label: {
                    Label("Type a Question", systemImage: "keyboard").frame(minHeight: 44)
                }
            }
            Section {
                QBankLocationFields(
                    syllabus: model.plan.state.syllabus,
                    target: $model.defaultTarget
                )
            } header: {
                Text("Subject, System & Chapter")
            } footer: {
                Text("Pick from your syllabus or type custom names. Leave blank to auto-detect from your notes.")
            }
            Section("Card options") {
                Toggle("Reverse card for image questions", isOn: $model.settings.reverseImageCards)
                if QBankImportModel.canCondense {
                    Toggle("Condense long explanations", isOn: $model.settings.condense)
                }
            }
            if let error = model.errorMessage {
                Section { Text(error).foregroundStyle(palette.danger) }
            }
        }
    }

    private var newScreenshotsCaption: String {
        guard let count = model.newScreenshotCount else { return "Needs access to your photos" }
        let since = ScreenshotLibrary.lastImport.map { "since \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "today"
        return count == 0 ? "None \(since)" : "\(count) \(since)"
    }

    private func loadPicked(_ picked: [PhotosPickerItem]) async {
        let dates = ScreenshotLibrary.creationDates(for: picked.compactMap(\.itemIdentifier))
        var loaded: [(Date?, Int, Data)] = []
        for (i, item) in picked.enumerated() {
            if let data = try? await item.loadTransferable(type: Data.self) {
                loaded.append((item.itemIdentifier.flatMap { dates[$0] }, i, data))
            }
        }
        // Oldest first when dates are known, otherwise the order picked.
        loaded.sort { a, b in
            if let da = a.0, let db = b.0 { return da < db }
            return a.1 < b.1
        }
        pickerItems = []
        await model.read(loaded.map { $0.2 })
    }

    // MARK: Review

    private var reviewView: some View {
        List {
            if let error = model.errorMessage {
                Section { Text(error).foregroundStyle(palette.danger) }
            }
            Section {
                QBankLocationFields(
                    syllabus: model.plan.state.syllabus,
                    target: Binding(
                        get: { model.defaultTarget },
                        set: { model.applyTargetToAll($0) }
                    )
                )
                Button {
                    choosingChapterForAll = true
                } label: {
                    Label("Browse Syllabus Chapters…", systemImage: "books.vertical").frame(minHeight: 44)
                }
            } header: {
                Text("Subject, System & Chapter (all)")
            } footer: {
                Text("Pick from the menu or type any Subject, System and Chapter name. Tap an individual question below to override just that one.")
            }
            Section {
                PhotosPicker(selection: $pickerItems, maxSelectionCount: 60, selectionBehavior: .ordered, matching: .screenshots) {
                    Label("Add More Screenshots…", systemImage: "plus").frame(minHeight: 44)
                }
            }
            Section {
                ForEach(model.items) { item in
                    row(item)
                        .contentShape(Rectangle())
                        .onTapGesture { editing = item.id }
                        .swipeActions {
                            Button("Remove", role: .destructive) { model.remove(item.id) }
                        }
                }
            } header: {
                Text("\(model.items.count) question\(model.items.count == 1 ? "" : "s") found")
            } footer: {
                Text("Tap a question to check or edit it. Unticked questions aren't added.")
            }
        }
    }

    private func row(_ item: ImportItem) -> some View {
        let q = item.question
        let chapter = item.chapterID.flatMap { model.plan.state.syllabus.location(of: $0) }
        let locationText = chapter.map { "\($0.subject.name) › \($0.system.name) › \($0.chapter.name)" } ?? item.target.displayLabel
        return HStack(alignment: .top, spacing: AmgiSpacing.sm) {
            PlanCheckButton(isOn: item.include, label: "Include question", tint: palette.accent) {
                if let i = model.items.firstIndex(where: { $0.id == item.id }) { model.items[i].include.toggle() }
            }
            .padding(.leading, -AmgiSpacing.sm)
            if let file = q.questionImages.first, let data = model.imageData(file), let ui = UIImage(data: data) {
                Image(uiImage: ui)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: AmgiRadius.small))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(q.stem.isEmpty ? "Image question" : q.stem)
                    .amgiFont(.body)
                    .lineLimit(3)
                if let answer = q.correctAnswer {
                    Label(answer, systemImage: "checkmark.circle.fill")
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.positive)
                } else {
                    Label("Correct answer not found — tap to choose", systemImage: "questionmark.circle")
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.warning)
                }
                Text(locationText ?? "No chapter")
                    .amgiFont(.caption)
                    .foregroundStyle(locationText == nil ? palette.warning : palette.textSecondary)
                    .lineLimit(1)
                HStack(spacing: AmgiSpacing.sm) {
                    Text(item.style.title)
                    if item.reverse { Text("+ reverse") }
                    if q.percentRight.map({ $0 < 40 }) == true { Text("hard") }
                }
                .amgiFont(.micro)
                .foregroundStyle(palette.textTertiary)
                if item.duplicate {
                    warning("Already added before", "doc.on.doc")
                } else if item.maybeInNotes {
                    warning("Might already be in your notes", "exclamationmark.triangle")
                }
                if q.uncertainJoin {
                    warning("Joined from screenshots that didn't overlap — check it", "link")
                }
            }
        }
        .padding(.vertical, 2)
        .opacity(item.include ? 1 : 0.55)
    }

    private func warning(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .amgiFont(.micro)
            .foregroundStyle(palette.warning)
    }

    // MARK: Progress / finished

    private func progress(_ title: String, _ value: Double) -> some View {
        VStack(spacing: AmgiSpacing.md) {
            ProgressView(value: value)
                .frame(maxWidth: 280)
            Text(title)
                .amgiFont(.body)
                .foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func finishedView(_ added: Int) -> some View {
        VStack(spacing: AmgiSpacing.lg) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 56))
                .foregroundStyle(palette.positive)
            Text("Added \(added) question\(added == 1 ? "" : "s")")
                .amgiFont(.cardTitle)
            Text("They're tagged QBank_extra and with their chapter, so they count in that chapter's flashcards and weak areas.")
                .amgiFont(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.textSecondary)
                .padding(.horizontal)
            if let error = model.errorMessage {
                Text(error).amgiFont(.caption).foregroundStyle(palette.danger)
            }
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

// MARK: - Edit one question

struct ImportItemEditView: View {
    let model: QBankImportModel
    @State var item: ImportItem
    let isNew: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var explanation = ""
    @State private var choosingChapter = false
    @State private var photo: PhotosPickerItem?

    private let letters = ["A", "B", "C", "D"]

    var body: some View {
        Form {
            Section("Question") {
                TextField("Question", text: $item.question.stem, axis: .vertical)
                ForEach(item.question.questionImages, id: \.self) { file in
                    if let data = model.imageData(file), let ui = UIImage(data: data) {
                        Image(uiImage: ui)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 240)
                            .swipeActions {
                                Button("Remove", role: .destructive) {
                                    item.question.questionImages.removeAll { $0 == file }
                                }
                            }
                    }
                }
                PhotosPicker(selection: $photo, matching: .images) {
                    Label("Add an Image", systemImage: "photo").frame(minHeight: 44)
                }
            }
            Section {
                ForEach(0..<4, id: \.self) { i in
                    HStack {
                        Button {
                            ensureOptions()
                            item.question.correctIndex = i
                        } label: {
                            Image(systemName: item.question.correctIndex == i ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(item.question.correctIndex == i ? palette.positive : palette.textTertiary)
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Mark \(letters[i]) correct")
                        TextField("Option \(letters[i])", text: optionBinding(i), axis: .vertical)
                    }
                }
            } header: {
                Text("Options")
            } footer: {
                Text("Tap the circle next to the correct answer.")
            }
            Section("Explanation") {
                TextEditor(text: $explanation)
                    .frame(minHeight: 160)
                let pictures = item.question.explanation.compactMap { part -> String? in
                    if case .image(let f) = part { return f }
                    return nil
                }
                if !pictures.isEmpty {
                    Text("\(pictures.count) explanation image\(pictures.count == 1 ? "" : "s") on the back")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            Section("Subject, System & Chapter") {
                QBankLocationFields(
                    syllabus: model.plan.state.syllabus,
                    target: $item.target
                )
                Button {
                    choosingChapter = true
                } label: {
                    HStack {
                        Text("Browse Syllabus Chapters…").foregroundStyle(palette.textPrimary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundStyle(palette.textTertiary)
                    }
                    .frame(minHeight: 44)
                }
            }
            Section("Card") {
                Picker("Style", selection: $item.style) {
                    ForEach(QBankCardStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if !item.question.questionImages.isEmpty {
                    Toggle("Reverse card (diagnosis → image)", isOn: $item.reverse)
                }
            }
            if let source = item.question.reference {
                Section("Source") { Text(source).amgiFont(.caption) }
            }
        }
        .navigationTitle(isNew ? "Type a Question" : "Check Question")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "Add" : "Done") { save() }
                    .disabled(item.question.stem.trimmingCharacters(in: .whitespaces).isEmpty && item.question.questionImages.isEmpty)
            }
        }
        .sheet(isPresented: $choosingChapter) {
            NavigationStack {
                ChapterPickerView(syllabus: model.plan.state.syllabus, selection: item.chapterID) { id in
                    var updated = ImportChapterTarget(chapterID: id)
                    if let id, let loc = model.plan.state.syllabus.location(of: id) {
                        updated.subjectName = loc.subject.name
                        updated.systemName = loc.system.name
                        updated.chapterName = loc.chapter.name
                    }
                    item.target = updated
                }
            }
        }
        .onChange(of: photo) { _, picked in
            guard let picked else { return }
            Task {
                if let data = try? await picked.loadTransferable(type: Data.self) {
                    item.question.questionImages.append(model.storeImage(data))
                }
                photo = nil
            }
        }
        .onAppear {
            explanation = item.question.explanationText
            if item.target.displayLabel == nil, let id = item.chapterID, let loc = model.plan.state.syllabus.location(of: id) {
                item.customSubject = loc.subject.name
                item.customSystem = loc.system.name
                item.customChapter = loc.chapter.name
            }
        }
    }

    private func ensureOptions() {
        while item.question.options.count < 4 { item.question.options.append("") }
    }

    private func optionBinding(_ i: Int) -> Binding<String> {
        Binding(
            get: { item.question.options.indices.contains(i) ? item.question.options[i] : "" },
            set: { value in
                ensureOptions()
                item.question.options[i] = value
            }
        )
    }

    private func save() {
        // Rebuild the explanation from the edited text, keeping its pictures.
        let pictures = item.question.explanation.filter { part in
            if case .image = part { return true }
            return false
        }
        var parts: [ExplanationPart] = explanation
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { line in
                if line.hasPrefix("•") || line.hasPrefix("- ") {
                    return .bullet(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                }
                return .paragraph(line)
            }
        parts.append(contentsOf: pictures)
        item.question.explanation = parts
        // Trailing empty options are dropped.
        while let last = item.question.options.last, last.isEmpty { item.question.options.removeLast() }

        if isNew {
            model.addTyped(item)
        } else if let i = model.items.firstIndex(where: { $0.id == item.id }) {
            model.items[i] = item
        }
        dismiss()
    }
}

// MARK: - Chapter picker

struct ChapterPickerView: View {
    let syllabus: PlanSyllabus
    let selection: String?
    let onPick: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var search = ""

    var body: some View {
        List {
            Section {
                Button("No Chapter") { pick(nil) }
                    .frame(minHeight: 44)
            }
            ForEach(syllabus.subjects) { subject in
                let systems = filtered(subject)
                if !systems.isEmpty {
                    Section(subject.name) {
                        ForEach(systems) { system in
                            ChapterSystemRow(
                                system: system,
                                selection: selection,
                                startExpanded: !search.isEmpty || system.chapters.contains { $0.id == selection },
                                onPick: { pick($0) }
                            )
                        }
                    }
                }
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search chapters")
        .navigationTitle("Chapter")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
    }

    private func filtered(_ subject: PlanSubject) -> [PlanSystem] {
        let term = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !term.isEmpty else { return subject.systems }
        return subject.systems.compactMap { system in
            if system.name.lowercased().contains(term) { return system }
            var copy = system
            copy.chapters = system.chapters.filter { $0.name.lowercased().contains(term) }
            return copy.chapters.isEmpty ? nil : copy
        }
    }

    private func pick(_ id: String?) {
        onPick(id)
        dismiss()
    }
}

private struct ChapterSystemRow: View {
    let system: PlanSystem
    let selection: String?
    let startExpanded: Bool
    let onPick: (String?) -> Void

    @Environment(\.palette) private var palette
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(system.chapters) { chapter in
                Button {
                    onPick(chapter.id)
                } label: {
                    HStack {
                        Text(chapter.name).foregroundStyle(palette.textPrimary)
                        Spacer()
                        if chapter.id == selection {
                            Image(systemName: "checkmark").foregroundStyle(palette.accent)
                        }
                    }
                    .frame(minHeight: 44)
                }
            }
        } label: {
            Text(system.name)
        }
        .onAppear { expanded = startExpanded }
        .onChange(of: startExpanded) { _, value in expanded = value }
    }
}

// MARK: - Subject / System / Chapter fields

/// Editable Subject, System, and Chapter rows: type any name directly or
/// pick from the syllabus dropdown menu. Automatically links `chapterID`
/// whenever the names match a chapter in the syllabus.
private struct QBankLocationFields: View {
    let syllabus: PlanSyllabus
    @Binding var target: ImportChapterTarget

    @Environment(\.palette) private var palette

    private var matchedSubject: PlanSubject? {
        let key = SubjectTagList.normalise(target.subjectName)
        guard !key.isEmpty else { return nil }
        return syllabus.subjects.first { SubjectTagList.normalise($0.name) == key }
    }

    private var matchedSystem: PlanSystem? {
        let key = SubjectTagList.normalise(target.systemName)
        guard !key.isEmpty, let subject = matchedSubject else { return nil }
        return subject.systems.first { SubjectTagList.normalise($0.name) == key }
    }

    var body: some View {
        row(
            label: "Subject",
            placeholder: "e.g. Medicine",
            text: Binding(
                get: { target.subjectName },
                set: { newValue in
                    var next = target
                    next.subjectName = newValue
                    next.chapterID = resolveChapterID(next)
                    target = next
                }
            ),
            options: syllabus.subjects.map(\.name)
        ) { chosen in
            var next = target
            if next.subjectName != chosen {
                next.subjectName = chosen
                next.systemName = ""
                next.chapterName = ""
                next.chapterID = nil
            }
            target = next
        }

        row(
            label: "System",
            placeholder: "e.g. Gastroenterology",
            text: Binding(
                get: { target.systemName },
                set: { newValue in
                    var next = target
                    next.systemName = newValue
                    next.chapterID = resolveChapterID(next)
                    target = next
                }
            ),
            options: matchedSubject?.systems.map(\.name) ?? []
        ) { chosen in
            var next = target
            if next.systemName != chosen {
                next.systemName = chosen
                next.chapterName = ""
                next.chapterID = nil
            }
            target = next
        }

        row(
            label: "Chapter",
            placeholder: "e.g. 01 Diarrhea",
            text: Binding(
                get: { target.chapterName },
                set: { newValue in
                    var next = target
                    next.chapterName = newValue
                    next.chapterID = resolveChapterID(next)
                    target = next
                }
            ),
            options: matchedSystem?.chapters.map(\.name) ?? []
        ) { chosen in
            var next = target
            next.chapterName = chosen
            next.chapterID = resolveChapterID(next)
            target = next
        }
    }

    private func row(
        label: String,
        placeholder: String,
        text: Binding<String>,
        options: [String],
        onChoose: @escaping (String) -> Void
    ) -> some View {
        HStack(spacing: AmgiSpacing.sm) {
            Text(label)
                .foregroundStyle(palette.textSecondary)
                .frame(width: 68, alignment: .leading)
            TextField(placeholder, text: text)
                .textInputAutocapitalization(.words)
            if !options.isEmpty {
                Menu {
                    ForEach(options, id: \.self) { option in
                        Button(option) { onChoose(option) }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("Choose \(label)")
            }
        }
        .frame(minHeight: 40)
    }

    private func resolveChapterID(_ t: ImportChapterTarget) -> String? {
        let subjKey = SubjectTagList.normalise(t.subjectName)
        let sysKey = SubjectTagList.normalise(t.systemName)
        let chapKey = SubjectTagList.normalise(t.chapterName)
        guard !chapKey.isEmpty else { return nil }
        for subject in syllabus.subjects {
            if !subjKey.isEmpty, SubjectTagList.normalise(subject.name) != subjKey { continue }
            for system in subject.systems {
                if !sysKey.isEmpty, SubjectTagList.normalise(system.name) != sysKey { continue }
                if let chapter = system.chapters.first(where: { SubjectTagList.normalise($0.name) == chapKey }) {
                    return chapter.id
                }
            }
        }
        return nil
    }
}
