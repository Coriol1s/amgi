//
//  QBankIndexImportView.swift
//  PlanFeature
//
//  On-device OCR importer for Marrow QBank scrolling screen recordings,
//  screenshots, pasted module lists, AND Marrow Schema topic breakdowns
//  (for high-accuracy Anki flashcard & lecture matching).
//

import AppCore
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreTransferable
import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import Theme
import UI
import UniformTypeIdentifiers
import Vision

private struct ImportedQBankRecording: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { item in
            SentTransferredFile(item.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("vitals-qbank-rec-\(UUID().uuidString)")
                .appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest)
        }
    }
}

private enum QBankIndexScanner {
    static func scanImage(_ data: Data) async throws -> [ExtractedQBankEntry] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return [] }
        let lines = try await recognizeLines(in: cg)
        return QBankIndexExtractor.extractEntries(from: lines, cropScrollingEdges: false)
    }

    static func scanSchemaImage(_ data: Data) async throws -> [ExtractedQBankSchema] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return [] }
        let lines = try await recognizeLines(in: cg)
        return QBankIndexExtractor.extractSchema(from: lines).map { [$0] } ?? []
    }

    static func scanVideo(
        at url: URL,
        onProgress: @MainActor @Sendable (Double) -> Void
    ) async throws -> [ExtractedQBankEntry] {
        let asset = AVURLAsset(url: url)
        let durationTime = try await asset.load(.duration)
        let totalSeconds = CMTimeGetSeconds(durationTime)
        guard totalSeconds.isFinite, totalSeconds > 0 else { return [] }

        // Dense adaptive sampling up to 180 frames so long scrolling recordings
        // capture every module cleanly while cropping partially scrolled edges.
        let maxFrames = 180
        let stepSeconds = max(0.45, totalSeconds / Double(maxFrames))
        var times: [CMTime] = []
        var t = 0.2
        while t <= totalSeconds {
            times.append(CMTime(seconds: t, preferredTimescale: 600))
            t += stepSeconds
        }
        if times.isEmpty {
            times = [CMTime(seconds: 0.1, preferredTimescale: 600)]
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)

        var frames: [[ExtractedQBankEntry]] = []
        for (idx, time) in times.enumerated() {
            if let result = try? await generator.image(at: time),
               let lines = try? await recognizeLines(in: result.image) {
                let frameEntries = QBankIndexExtractor.extractEntries(from: lines, cropScrollingEdges: true)
                if !frameEntries.isEmpty {
                    frames.append(frameEntries)
                }
            }
            await onProgress(Double(idx + 1) / Double(times.count))
        }
        return QBankIndexExtractor.mergeFrames(frames)
    }

    static func scanSchemaVideo(
        at url: URL,
        onProgress: @MainActor @Sendable (Double) -> Void
    ) async throws -> [ExtractedQBankSchema] {
        let asset = AVURLAsset(url: url)
        let durationTime = try await asset.load(.duration)
        let totalSeconds = CMTimeGetSeconds(durationTime)
        guard totalSeconds.isFinite, totalSeconds > 0 else { return [] }

        let maxFrames = 180
        let stepSeconds = max(0.45, totalSeconds / Double(maxFrames))
        var times: [CMTime] = []
        var t = 0.2
        while t <= totalSeconds {
            times.append(CMTime(seconds: t, preferredTimescale: 600))
            t += stepSeconds
        }
        if times.isEmpty {
            times = [CMTime(seconds: 0.1, preferredTimescale: 600)]
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)

        var schemas: [ExtractedQBankSchema] = []
        var activeTitle: String?
        for (idx, time) in times.enumerated() {
            if let result = try? await generator.image(at: time),
               let lines = try? await recognizeLines(in: result.image),
               let extracted = QBankIndexExtractor.extractSchema(from: lines, activeModuleTitle: activeTitle) {
                activeTitle = extracted.moduleTitle
                schemas.append(extracted)
            }
            await onProgress(Double(idx + 1) / Double(times.count))
        }
        return QBankIndexExtractor.mergeSchemas(schemas)
    }

    @concurrent
    private static func recognizeLines(in cgImage: CGImage) async throws -> [LectureOCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])

        return (request.results ?? []).compactMap { obs in
            guard let text = obs.topCandidates(1).first?.string else { return nil }
            let bb = obs.boundingBox
            return LectureOCRLine(
                text: text,
                minX: Double(bb.minX),
                minY: Double(1.0 - bb.maxY),
                maxX: Double(bb.maxX),
                maxY: Double(1.0 - bb.minY)
            )
        }
    }
}

struct QBankIndexImportView: View {
    enum ImportKind: String, CaseIterable, Identifiable {
        case moduleList = "QBank List"
        case schemaTopics = "Schema Topics"

        var id: String { rawValue }
    }

    private enum SourceMode: String, CaseIterable, Identifiable {
        case recording = "Screen Recording"
        case screenshots = "Screenshots"
        case textList = "Paste / File"

        var id: String { rawValue }
    }

    private struct DraftModule: Identifiable {
        let id: String
        var number: Int?
        var title: String
        var systemName: String?
        var systemID: String?
        var questionCount: Int
        var isCompleted: Bool
        var linkedChapterIDs: [String]
        var include: Bool
    }

    private struct DraftSchema: Identifiable {
        let id: String
        var moduleTitle: String
        var questionCount: Int?
        var isCompleted: Bool
        var schemaTopics: [String]
        var include: Bool
    }

    let model: PlanModel
    var initialSubjectID: String
    var initialKind: ImportKind = .moduleList

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var selectedSubjectID: String
    @State private var importKind: ImportKind
    @State private var mode: SourceMode = .recording
    @State private var replaceExisting = false

    @State private var pickedVideo: PhotosPickerItem?
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var listText = ""
    @State private var showFileImporter = false
    @State private var showSystemMapSheet = false

    @State private var scanning = false
    @State private var scanProgress: Double = 0
    @State private var scanStatus = ""
    @State private var hasScanned = false
    @State private var drafts: [DraftModule] = []
    @State private var schemaDrafts: [DraftSchema] = []
    @State private var errorMessage: String?

    init(model: PlanModel, initialSubjectID: String, initialKind: ImportKind = .moduleList) {
        self.model = model
        self.initialSubjectID = initialSubjectID
        self.initialKind = initialKind
        _selectedSubjectID = State(initialValue: initialSubjectID)
        _importKind = State(initialValue: initialKind)
        _mode = State(initialValue: initialKind == .schemaTopics ? .screenshots : .recording)
    }

    private var subjects: [PlanSubject] { model.state.syllabus.subjects }
    private var selectedSubject: PlanSubject? { subjects.first { $0.id == selectedSubjectID } }
    private var selectedCount: Int {
        if importKind == .schemaTopics {
            return schemaDrafts.filter { $0.include && !$0.schemaTopics.isEmpty }.count
        }
        return drafts.filter { $0.include && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }

    var body: some View {
        List {
            scopeSection
            inputSection
            if hasScanned {
                if importKind == .schemaTopics {
                    schemaReviewSection
                } else {
                    reviewSection
                }
            }
        }
        .navigationTitle(importKind == .schemaTopics ? "Import QBank Schema" : "Import QBank Topics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save \(selectedCount)") { saveAndClose() }
                    .disabled(selectedCount == 0 || scanning || selectedSubject == nil)
            }
        }
        .onChange(of: pickedVideo) { _, item in
            guard let item else { return }
            Task { await importVideo(item) }
        }
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            Task { await importPhotos(items) }
        }
        .onChange(of: selectedSubjectID) { _, _ in
            recomputeMappings()
        }
        .onChange(of: importKind) { _, newKind in
            hasScanned = false
            if newKind == .schemaTopics && mode == .textList {
                mode = .screenshots
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.plainText, .commaSeparatedText]
        ) { result in
            handleFileImport(result)
        }
        .sheet(isPresented: $showSystemMapSheet) {
            if let subject = selectedSubject {
                NavigationStack {
                    DraftSystemMapSheet(subject: subject, drafts: $drafts)
                }
            }
        }
        .alert("Couldn't import file", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var scopeSection: some View {
        Section {
            Picker("What to Import", selection: $importKind) {
                ForEach(ImportKind.allCases) { k in
                    Text(k.rawValue).tag(k)
                }
            }
            .pickerStyle(.segmented)

            Picker("Subject", selection: $selectedSubjectID) {
                ForEach(subjects) { subject in
                    Text(subject.name).tag(subject.id)
                }
            }
            if importKind == .moduleList {
                Toggle("Replace existing QBank list", isOn: $replaceExisting)
            }
        } header: {
            Text("Destination")
        } footer: {
            Text(importKind == .schemaTopics
                ? "Reads Marrow Schema topics from module screens and auto-links lectures via your Anki flashcards."
                : "Extracts Marrow QBank modules & MCQ counts and maps each QBank section cleanly to your Lecture systems.")
        }
    }

    private var inputSection: some View {
        Section {
            let modes = importKind == .schemaTopics ? [SourceMode.screenshots, .recording] : SourceMode.allCases
            Picker("Source", selection: $mode) {
                ForEach(modes) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            switch mode {
            case .recording:
                let buttonLabel = hasScanned ? "Scan Another Screen Recording…" : "Choose Screen Recording…"
                Text(importKind == .schemaTopics
                    ? "Record yourself tapping into Marrow QBank modules so the Schema list appears on screen."
                    : "Record yourself scrolling slowly through Marrow's QBank list for this subject. Thumbnail text is filtered automatically.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                PhotosPicker(selection: $pickedVideo, matching: .videos) {
                    Label(buttonLabel, systemImage: "record.circle")
                        .frame(minHeight: 44)
                }
                .disabled(scanning)

            case .screenshots:
                let photoLabel = hasScanned ? "Choose More Screenshots…" : "Choose Screenshots…"
                Text(importKind == .schemaTopics
                    ? "Select screenshots of Marrow's QBank Schema screen (shows module name + Schema topic rows)."
                    : "Select screenshots of Marrow's QBank topic list.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                PhotosPicker(selection: $pickedPhotos, maxSelectionCount: 35, matching: .images) {
                    Label(photoLabel, systemImage: "photo.on.rectangle")
                        .frame(minHeight: 44)
                }
                .disabled(scanning)

            case .textList:
                Text("Paste lines like \"General Principles of Endocrinology - 13 MCQs\" or \"# Endocrine System\".")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                TextEditor(text: $listText)
                    .frame(minHeight: 130)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                HStack(spacing: AmgiSpacing.md) {
                    Button {
                        parsePastedText()
                    } label: {
                        Label("Parse List", systemImage: "text.magnifyingglass")
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(listText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || scanning)

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Import File…", systemImage: "doc")
                            .frame(minHeight: 40)
                    }
                    .buttonStyle(.bordered)
                    .disabled(scanning)
                }
            }

            if scanning {
                VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                    ProgressView(value: scanProgress)
                    Text(scanStatus)
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var reviewSection: some View {
        Section {
            if drafts.isEmpty {
                Text("No QBank modules recognized yet. Try a slower scrolling recording or clear screenshots showing the 'MCQs' line.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            } else {
                if let subject = selectedSubject, !subject.systems.isEmpty {
                    Button {
                        showSystemMapSheet = true
                    } label: {
                        Label("Map QBank Sections to Lecture Systems…", systemImage: "arrow.left.arrow.right")
                            .amgiFont(.captionBold)
                    }
                }
            }

            ForEach($drafts) { $draft in
                VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                    HStack(spacing: AmgiSpacing.sm) {
                        Toggle("", isOn: $draft.include)
                            .labelsHidden()
                        if let num = draft.number {
                            Text(String(format: "%02d", num))
                                .amgiFont(.captionBold, .monospacedDigits)
                                .foregroundStyle(palette.accent)
                                .frame(minWidth: 24)
                        }
                        TextField("Module title", text: $draft.title)
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                    }

                    HStack(spacing: AmgiSpacing.md) {
                        let mappedName = selectedSubject?.systems.first(where: { $0.id == draft.systemID })?.name
                        if let sys = draft.systemName {
                            Text(mappedName != nil && mappedName != sys ? "\(sys) → \(mappedName!)" : sys)
                                .amgiFont(.micro)
                                .foregroundStyle(mappedName != nil ? palette.info : palette.textSecondary)
                        } else if let mappedName {
                            Text("→ \(mappedName)")
                                .amgiFont(.micro)
                                .foregroundStyle(palette.info)
                        }
                        Stepper(
                            "\(draft.questionCount) MCQs",
                            value: $draft.questionCount,
                            in: 1...500,
                            step: 1
                        )
                        .amgiFont(.captionBold, .monospacedDigits)
                    }
                }
                .padding(.vertical, 4)
            }
            .onDelete { offsets in
                drafts.remove(atOffsets: offsets)
            }
        } header: {
            Text("\(drafts.count) QBank module\(drafts.count == 1 ? "" : "s")")
        } footer: {
            Text("Edit titles or counts inline, swipe to drop false rows, or tap Map QBank Sections to bind whole sections in one tap.")
        }
    }

    private var schemaReviewSection: some View {
        Section {
            if schemaDrafts.isEmpty {
                Text("No Schema lists detected yet. Capture a screenshot or recording showing the 'Schema' heading and topic rows.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            }
            ForEach($schemaDrafts) { $item in
                VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                    HStack(spacing: AmgiSpacing.sm) {
                        Toggle("", isOn: $item.include)
                            .labelsHidden()
                        TextField("Module title", text: $item.moduleTitle)
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                        if item.isCompleted {
                            Text("Done")
                                .amgiFont(.micro)
                                .foregroundStyle(palette.positive)
                        }
                    }
                    Text("\(item.schemaTopics.count) Schema topic\(item.schemaTopics.count == 1 ? "" : "s"): \(item.schemaTopics.prefix(4).joined(separator: " · "))")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(3)
                }
                .padding(.vertical, 4)
            }
            .onDelete { offsets in
                schemaDrafts.remove(atOffsets: offsets)
            }
        } header: {
            Text("\(schemaDrafts.count) module Schema\(schemaDrafts.count == 1 ? "" : "s")")
        } footer: {
            Text("On Save, Vitals stores these Schema topics and uses your Anki flashcards to link lectures accurately.")
        }
    }

    // MARK: - Actions

    private func importVideo(_ item: PhotosPickerItem) async {
        scanning = true
        scanProgress = 0
        scanStatus = importKind == .schemaTopics ? "Scanning Schema frames…" : "Scanning QBank recording frames…"
        defer {
            scanning = false
            pickedVideo = nil
        }
        do {
            guard let movie = try await item.loadTransferable(type: ImportedQBankRecording.self) else {
                errorMessage = "Could not open the selected recording."
                return
            }
            defer { try? FileManager.default.removeItem(at: movie.url) }

            if importKind == .schemaTopics {
                let schemas = try await QBankIndexScanner.scanSchemaVideo(at: movie.url) { progress in
                    scanProgress = progress
                }
                applySchemas(schemas)
            } else {
                let entries = try await QBankIndexScanner.scanVideo(at: movie.url) { progress in
                    scanProgress = progress
                }
                applyExtracted(entries)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        scanning = true
        scanProgress = 0
        scanStatus = "Reading screenshots…"
        if importKind == .schemaTopics {
            var schemas: [ExtractedQBankSchema] = []
            for (idx, item) in items.enumerated() {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let found = try? await QBankIndexScanner.scanSchemaImage(data) {
                    schemas.append(contentsOf: found)
                }
                scanProgress = Double(idx + 1) / Double(items.count)
            }
            applySchemas(QBankIndexExtractor.mergeSchemas(schemas))
        } else {
            var frames: [[ExtractedQBankEntry]] = []
            for (idx, item) in items.enumerated() {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let entries = try? await QBankIndexScanner.scanImage(data),
                   !entries.isEmpty {
                    frames.append(entries)
                }
                scanProgress = Double(idx + 1) / Double(items.count)
            }
            applyExtracted(QBankIndexExtractor.mergeFrames(frames))
        }
        scanning = false
        pickedPhotos = []
    }

    private func parsePastedText() {
        applyExtracted(QBankIndexExtractor.parseTextList(listText))
    }

    private func handleFileImport(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            let granted = url.startAccessingSecurityScopedResource()
            defer {
                if granted { url.stopAccessingSecurityScopedResource() }
            }
            do {
                listText = try String(contentsOf: url, encoding: .utf8)
                parsePastedText()
            } catch {
                errorMessage = error.localizedDescription
            }
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    private func applyExtracted(_ entries: [ExtractedQBankEntry]) {
        drafts = entries.map { entry in
            let sysID = selectedSubject.flatMap { SyllabusBuilder.matchSystemID(forQBankSystemName: entry.systemName, in: $0) }
            let links = selectedSubject.map { QBankIndexExtractor.suggestLectureLinks(for: entry, in: $0) } ?? []
            return DraftModule(
                id: "qbank::\(UUID().uuidString)",
                number: entry.number,
                title: SyllabusBuilder.medicalTitleCase(entry.title),
                systemName: entry.systemName.map(SyllabusBuilder.medicalTitleCase),
                systemID: sysID,
                questionCount: entry.questionCount,
                isCompleted: entry.isCompleted,
                linkedChapterIDs: links,
                include: true
            )
        }
        hasScanned = true
    }

    private func applySchemas(_ schemas: [ExtractedQBankSchema]) {
        schemaDrafts = schemas.map { s in
            DraftSchema(
                id: s.id,
                moduleTitle: SyllabusBuilder.medicalTitleCase(s.moduleTitle),
                questionCount: s.questionCount,
                isCompleted: s.isCompleted,
                schemaTopics: s.schemaTopics.map(SyllabusBuilder.medicalTitleCase),
                include: true
            )
        }
        hasScanned = true
    }

    private func recomputeMappings() {
        guard let subject = selectedSubject else { return }
        for i in drafts.indices {
            drafts[i].systemID = SyllabusBuilder.matchSystemID(forQBankSystemName: drafts[i].systemName, in: subject)
            let entry = ExtractedQBankEntry(
                number: drafts[i].number,
                title: drafts[i].title,
                questionCount: drafts[i].questionCount,
                systemName: drafts[i].systemName
            )
            drafts[i].linkedChapterIDs = QBankIndexExtractor.suggestLectureLinks(for: entry, in: subject)
        }
    }

    private func saveAndClose() {
        guard let subject = selectedSubject else { return }
        if importKind == .schemaTopics {
            let chosen = schemaDrafts.compactMap { d -> ExtractedQBankSchema? in
                let t = d.moduleTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard d.include, !t.isEmpty, !d.schemaTopics.isEmpty else { return nil }
                return ExtractedQBankSchema(
                    moduleTitle: SyllabusBuilder.medicalTitleCase(t),
                    subjectName: subject.name,
                    questionCount: d.questionCount,
                    isCompleted: d.isCompleted,
                    schemaTopics: d.schemaTopics.map(SyllabusBuilder.medicalTitleCase)
                )
            }
            Task {
                _ = await model.applyQBankSchemas(subjectID: subject.id, schemas: chosen)
            }
            dismiss()
            return
        }

        let modules: [PlanQBankModule] = drafts.compactMap { d in
            let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard d.include, !title.isEmpty else { return nil }
            let formattedTitle = SyllabusBuilder.medicalTitleCase(title)
            let formattedSys = d.systemName.map(SyllabusBuilder.medicalTitleCase)
            return PlanQBankModule(
                id: d.id,
                number: d.number,
                title: formattedTitle,
                systemName: formattedSys,
                systemID: d.systemID ?? SyllabusBuilder.matchSystemID(forQBankSystemName: formattedSys, in: subject),
                questionCount: max(1, d.questionCount),
                linkedChapterIDs: d.linkedChapterIDs
            )
        }
        Task {
            await model.saveQBankModules(subjectID: subject.id, modules: modules, replace: replaceExisting)
        }
        dismiss()
    }

    private struct DraftSystemMapSheet: View {
        let subject: PlanSubject
        @Binding var drafts: [DraftModule]

        @Environment(\.dismiss) private var dismiss
        @Environment(\.palette) private var palette

        private struct GroupItem: Identifiable {
            let name: String
            let count: Int
            var id: String { name }
        }

        private var groups: [GroupItem] {
            var order: [String] = []
            var counts: [String: Int] = [:]
            for d in drafts {
                let k = (d.systemName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                let key = k.isEmpty ? "Unassigned" : k
                if counts[key] == nil { order.append(key) }
                counts[key, default: 0] += 1
            }
            return order.map { GroupItem(name: $0, count: counts[$0] ?? 0) }
        }

        var body: some View {
            Form {
                ForEach(groups) { g in
                    Picker(selection: Binding<String?>(
                        get: {
                            drafts.first(where: {
                                let k = ($0.systemName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                                return (k.isEmpty ? "Unassigned" : k) == g.name
                            })?.systemID
                        },
                        set: { newSysID in
                            for i in drafts.indices {
                                let k = (drafts[i].systemName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                                let key = k.isEmpty ? "Unassigned" : k
                                if key == g.name {
                                    drafts[i].systemID = newSysID
                                }
                            }
                        }
                    )) {
                        Text("Unmapped").tag(String?.none)
                        ForEach(subject.systems) { sys in
                            Text(sys.name).tag(Optional(sys.id))
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g.name)
                                .amgiFont(.bodyEmphasis)
                                .foregroundStyle(palette.textPrimary)
                            Text("\(g.count) module\(g.count == 1 ? "" : "s")")
                                .amgiFont(.micro)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                }
            }
            .navigationTitle("Map Sections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct LectureLinkPickerView: View {
    let moduleTitle: String
    let subject: PlanSubject
    @Binding var selection: [String]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var search = ""

    var body: some View {
        List {
            ForEach(subject.systems) { system in
                let chapters = filtered(system.chapters)
                if !chapters.isEmpty {
                    Section(system.name) {
                        ForEach(chapters) { chapter in
                            let selected = selection.contains(chapter.id)
                            Button {
                                if selected {
                                    selection.removeAll { $0 == chapter.id }
                                } else {
                                    selection.append(chapter.id)
                                }
                            } label: {
                                HStack {
                                    Text(chapter.name)
                                        .amgiFont(.body)
                                        .foregroundStyle(palette.textPrimary)
                                    Spacer()
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(palette.accent)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Filter lectures")
        .navigationTitle("Link Lectures")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .safeAreaInset(edge: .top) {
            if !moduleTitle.isEmpty {
                Text(moduleTitle)
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AmgiSpacing.lg)
                    .padding(.vertical, AmgiSpacing.xs)
                    .background(palette.surface)
            }
        }
    }

    private func filtered(_ chapters: [PlanChapter]) -> [PlanChapter] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return chapters }
        return chapters.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }
}
