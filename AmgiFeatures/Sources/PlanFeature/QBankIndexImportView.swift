//
//  QBankIndexImportView.swift
//  PlanFeature
//
//  On-device OCR importer for Marrow QBank scrolling screen recordings,
//  screenshots, or pasted module lists. Records module titles, question
//  counts, and optional many-to-many links to lecture chapters.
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
        var questionCount: Int
        var linkedChapterIDs: [String]
        var include: Bool
    }

    let model: PlanModel
    var initialSubjectID: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var selectedSubjectID: String
    @State private var mode: SourceMode = .recording
    @State private var replaceExisting = false

    @State private var pickedVideo: PhotosPickerItem?
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var listText = ""
    @State private var showFileImporter = false

    @State private var scanning = false
    @State private var scanProgress: Double = 0
    @State private var scanStatus = ""
    @State private var hasScanned = false
    @State private var drafts: [DraftModule] = []
    @State private var linkingDraftID: String?
    @State private var errorMessage: String?

    init(model: PlanModel, initialSubjectID: String) {
        self.model = model
        self.initialSubjectID = initialSubjectID
        _selectedSubjectID = State(initialValue: initialSubjectID)
    }

    private var subjects: [PlanSubject] { model.state.syllabus.subjects }
    private var selectedSubject: PlanSubject? { subjects.first { $0.id == selectedSubjectID } }
    private var selectedCount: Int { drafts.filter { $0.include && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count }

    var body: some View {
        List {
            scopeSection
            inputSection
            if hasScanned {
                reviewSection
            }
        }
        .navigationTitle("Import QBank Topics")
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
            recomputeSuggestedLinks()
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.plainText, .commaSeparatedText]
        ) { result in
            handleFileImport(result)
        }
        .sheet(item: Binding(
            get: { linkingDraftID.map(DraftRef.init) },
            set: { linkingDraftID = $0?.id }
        )) { ref in
            if let subject = selectedSubject,
               let draft = drafts.first(where: { $0.id == ref.id }) {
                NavigationStack {
                    LectureLinkPickerView(
                        moduleTitle: draft.title,
                        subject: subject,
                        selection: Binding(
                            get: { drafts.first(where: { $0.id == ref.id })?.linkedChapterIDs ?? [] },
                            set: { newLinks in
                                if let i = drafts.firstIndex(where: { $0.id == ref.id }) {
                                    drafts[i].linkedChapterIDs = newLinks
                                }
                            }
                        )
                    )
                }
            }
        }
        .alert("Couldn't import file", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private struct DraftRef: Identifiable { let id: String }

    private var scopeSection: some View {
        Section {
            Picker("Subject", selection: $selectedSubjectID) {
                ForEach(subjects) { subject in
                    Text(subject.name).tag(subject.id)
                }
            }
            Toggle("Replace existing QBank list", isOn: $replaceExisting)
        } header: {
            Text("Destination")
        } footer: {
            Text("QBank modules stay independent of your lecture videos so 1 module can link to 0, 1, or multiple lectures.")
        }
    }

    private var inputSection: some View {
        Section {
            Picker("Source", selection: $mode) {
                ForEach(SourceMode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            switch mode {
            case .recording:
                let buttonLabel = hasScanned ? "Scan Another Screen Recording…" : "Choose Screen Recording…"
                Text("Record yourself scrolling slowly through Marrow's QBank list for this subject. Vitals extracts topics, numbers, and MCQ counts completely on-device.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                PhotosPicker(selection: $pickedVideo, matching: .videos) {
                    Label(buttonLabel, systemImage: "record.circle")
                        .frame(minHeight: 44)
                }
                .disabled(scanning)

            case .screenshots:
                let photoLabel = hasScanned ? "Choose More Screenshots…" : "Choose Screenshots…"
                Text("Select screenshots of Marrow's QBank topic list.")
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
                Text("No QBank modules recognized yet. Try a clearer recording or screenshots showing the 'MCQs' count line.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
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
                        if let sys = draft.systemName {
                            Text(sys)
                                .amgiFont(.micro)
                                .foregroundStyle(palette.textSecondary)
                        }
                        Stepper(
                            "\(draft.questionCount) MCQs",
                            value: $draft.questionCount,
                            in: 1...500,
                            step: 1
                        )
                        .amgiFont(.captionBold, .monospacedDigits)
                    }

                    HStack {
                        let linkedCount = draft.linkedChapterIDs.count
                        Button {
                            linkingDraftID = draft.id
                        } label: {
                            Label(
                                linkedCount == 0
                                    ? "Standalone (tap to link lectures)"
                                    : "Linked to \(linkedCount) lecture\(linkedCount == 1 ? "" : "s")",
                                systemImage: "link"
                            )
                            .amgiFont(.micro)
                            .foregroundStyle(linkedCount == 0 ? palette.textTertiary : palette.info)
                        }
                        .buttonStyle(.plain)
                        Spacer()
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
            Text("Review module titles, MCQ counts, and optional lecture links. Swipe to delete false rows.")
        }
    }

    // MARK: - Actions

    private func importVideo(_ item: PhotosPickerItem) async {
        scanning = true
        scanProgress = 0
        scanStatus = "Scanning QBank recording frames…"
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

            let entries = try await QBankIndexScanner.scanVideo(at: movie.url) { progress in
                scanProgress = progress
            }
            applyExtracted(entries)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        scanning = true
        scanProgress = 0
        scanStatus = "Reading screenshots…"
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
            let links = selectedSubject.map { QBankIndexExtractor.suggestLectureLinks(for: entry, in: $0) } ?? []
            return DraftModule(
                id: "qbank::\(UUID().uuidString)",
                number: entry.number,
                title: entry.title,
                systemName: entry.systemName,
                questionCount: entry.questionCount,
                linkedChapterIDs: links,
                include: true
            )
        }
        hasScanned = true
    }

    private func recomputeSuggestedLinks() {
        guard let subject = selectedSubject else { return }
        for i in drafts.indices {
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
        let modules: [PlanQBankModule] = drafts.compactMap { d in
            let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard d.include, !title.isEmpty else { return nil }
            return PlanQBankModule(
                id: d.id,
                number: d.number,
                title: title,
                systemName: d.systemName,
                questionCount: max(1, d.questionCount),
                linkedChapterIDs: d.linkedChapterIDs
            )
        }
        Task {
            await model.saveQBankModules(subjectID: subject.id, modules: modules, replace: replaceExisting)
        }
        dismiss()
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
