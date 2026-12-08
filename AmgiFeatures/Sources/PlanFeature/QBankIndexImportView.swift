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
import UIKit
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
    enum ScanMode: Sendable {
        case unified
        case listOnly
        case schemaOnly
    }

    struct VideoScanResult: Sendable {
        var entries: [ExtractedQBankEntry]
        var schemas: [ExtractedQBankSchema]
    }

    @concurrent
    static func scanImage(_ data: Data) async throws -> [ExtractedQBankEntry] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return [] }
        let lines = try await recognizeLines(in: cg)
        return QBankIndexExtractor.extractEntries(from: lines, cropScrollingEdges: false)
    }

    @concurrent
    static func scanSchemaImage(
        _ data: Data,
        knownSubjectName: String? = nil
    ) async throws -> [ExtractedQBankSchema] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return [] }
        let lines = try await recognizeLines(in: cg)
        return QBankIndexExtractor.extractSchema(from: lines, knownSubjectName: knownSubjectName).map { [$0] } ?? []
    }

    @concurrent
    static func scanImageUnified(
        _ data: Data,
        knownSubjectName: String?
    ) async throws -> (entries: [ExtractedQBankEntry], schema: ExtractedQBankSchema?) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return ([], nil) }
        let lines = try await recognizeLines(in: cg)
        switch QBankIndexExtractor.classifyScreen(from: lines) {
        case .schemaDetail:
            return ([], QBankIndexExtractor.extractSchema(from: lines, knownSubjectName: knownSubjectName))
        case .moduleList:
            return (QBankIndexExtractor.extractEntries(from: lines, cropScrollingEdges: false), nil)
        case .transitionOrIgnored:
            let entries = QBankIndexExtractor.extractEntries(from: lines, cropScrollingEdges: false)
            if !entries.isEmpty { return (entries, nil) }
            return ([], QBankIndexExtractor.extractSchema(from: lines, knownSubjectName: knownSubjectName))
        }
    }

    @concurrent
    static func scanVideo(
        at url: URL,
        knownSubjectName: String?,
        mode: ScanMode,
        onProgress: @MainActor @Sendable (Double) -> Void
    ) async throws -> VideoScanResult {
        let asset = AVURLAsset(url: url)
        let durationTime = try await asset.load(.duration)
        let totalSeconds = CMTimeGetSeconds(durationTime)
        guard totalSeconds.isFinite, totalSeconds > 0 else {
            return VideoScanResult(entries: [], schemas: [])
        }

        // Stage 1: Fast 240x240 scout pass to reject stationary pauses, blank frames, and fast-scroll blur.
        let stepSeconds = max(0.35, totalSeconds / 900.0)
        var probeTimes: [CMTime] = []
        var t = 0.15
        while t <= totalSeconds {
            probeTimes.append(CMTime(seconds: t, preferredTimescale: 600))
            t += stepSeconds
        }
        if probeTimes.isEmpty {
            probeTimes = [CMTime(seconds: 0.1, preferredTimescale: 600)]
        }

        let scoutGen = AVAssetImageGenerator(asset: asset)
        scoutGen.appliesPreferredTrackTransform = true
        scoutGen.maximumSize = CGSize(width: 240, height: 240)
        scoutGen.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
        scoutGen.requestedTimeToleranceAfter = CMTime(seconds: 0.08, preferredTimescale: 600)

        struct ScoutSample {
            var time: CMTime
            var sig: [UInt8]
            var contrast: UInt8
        }
        var samples: [ScoutSample] = []
        samples.reserveCapacity(probeTimes.count)
        for (idx, time) in probeTimes.enumerated() {
            if let res = try? await scoutGen.image(at: time),
               let parsed = thumbnailSignature(from: res.image) {
                samples.append(ScoutSample(time: time, sig: parsed.bytes, contrast: parsed.range))
            }
            if idx % 6 == 0 || idx + 1 == probeTimes.count {
                await onProgress(0.22 * Double(idx + 1) / Double(probeTimes.count))
            }
        }

        var candidateTimes: [CMTime] = []
        var lastAcceptedSig: [UInt8]?
        for i in samples.indices {
            let cur = samples[i]
            guard cur.contrast >= 18 else { continue }
            let madPrev = i > 0 ? meanAbsDiff(cur.sig, samples[i - 1].sig) : nil
            let madNext = i + 1 < samples.count ? meanAbsDiff(cur.sig, samples[i + 1].sig) : nil
            let isSteady: Bool = if i == 0 || i + 1 == samples.count {
                (madPrev ?? 0) < 15.0 || (madNext ?? 0) < 15.0
            } else {
                min(madPrev ?? 99, madNext ?? 99) < 6.5
            }
            guard isSteady else { continue }
            if let prevAcc = lastAcceptedSig, meanAbsDiff(cur.sig, prevAcc) < 3.0 {
                continue
            }
            candidateTimes.append(cur.time)
            lastAcceptedSig = cur.sig
        }

        if candidateTimes.count < 8 {
            candidateTimes = probeTimes
        }
        let maxOCRFrames = 360
        if candidateTimes.count > maxOCRFrames {
            let strideStep = Double(candidateTimes.count) / Double(maxOCRFrames)
            candidateTimes = (0..<maxOCRFrames).map { i in
                candidateTimes[min(candidateTimes.count - 1, Int(Double(i) * strideStep))]
            }
        }

        // Stage 2: High-res (1800px) OCR only on distinct, steady frames, classified per frame.
        let ocrGen = AVAssetImageGenerator(asset: asset)
        ocrGen.appliesPreferredTrackTransform = true
        ocrGen.maximumSize = CGSize(width: 1800, height: 1800)
        ocrGen.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
        ocrGen.requestedTimeToleranceAfter = CMTime(seconds: 0.08, preferredTimescale: 600)

        var listFrames: [[ExtractedQBankEntry]] = []
        var rawSchemas: [ExtractedQBankSchema] = []
        var activeTitle: String?

        for (idx, time) in candidateTimes.enumerated() {
            if let result = try? await ocrGen.image(at: time),
               let lines = try? await recognizeLines(in: result.image) {
                switch QBankIndexExtractor.classifyScreen(from: lines) {
                case .transitionOrIgnored:
                    break
                case .moduleList:
                    activeTitle = nil
                    if mode != .schemaOnly {
                        let entries = QBankIndexExtractor.extractEntries(from: lines, cropScrollingEdges: true)
                        if !entries.isEmpty {
                            listFrames.append(entries)
                        }
                    }
                case .schemaDetail:
                    if mode != .listOnly {
                        if let extracted = QBankIndexExtractor.extractSchema(
                            from: lines,
                            activeModuleTitle: activeTitle,
                            knownSubjectName: knownSubjectName
                        ) {
                            activeTitle = extracted.moduleTitle
                            rawSchemas.append(extracted)
                        }
                    }
                }
            }
            if idx % 2 == 0 || idx + 1 == candidateTimes.count {
                await onProgress(0.22 + 0.78 * Double(idx + 1) / Double(candidateTimes.count))
            }
        }

        return VideoScanResult(
            entries: QBankIndexExtractor.mergeFrames(listFrames),
            schemas: QBankIndexExtractor.mergeSchemas(rawSchemas)
        )
    }

    private static func thumbnailSignature(from cgImage: CGImage) -> (bytes: [UInt8], range: UInt8)? {
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = cgImage.bytesPerRow
        let bytesPerPixel = max(1, cgImage.bitsPerPixel / 8)
        guard width >= 32, height >= 32,
              bytesPerRow >= width * bytesPerPixel,
              let data = cgImage.dataProvider?.data as Data?,
              data.count >= bytesPerRow * height
        else {
            return nil
        }

        let isAlphaFirst = cgImage.alphaInfo == .first
            || cgImage.alphaInfo == .premultipliedFirst
            || cgImage.alphaInfo == .noneSkipFirst
        let isLittleEndian = cgImage.bitmapInfo.contains(.byteOrder32Little)
        let skipFirstByte = bytesPerPixel == 4
            && ((isAlphaFirst && !isLittleEndian) || (!isAlphaFirst && isLittleEndian && cgImage.alphaInfo != .none))
        let channelOffset = skipFirstByte ? 1 : 0

        let grid = 32
        var signature = [UInt8]()
        signature.reserveCapacity(grid * grid)
        var minVal: UInt8 = 255
        var maxVal: UInt8 = 0

        for gy in 0..<grid {
            let yNorm = 0.10 + 0.82 * (Double(gy) / Double(grid - 1))
            let py = min(height - 1, max(0, Int(yNorm * Double(height))))
            let rowBase = py * bytesPerRow
            for gx in 0..<grid {
                let xNorm = 0.08 + 0.84 * (Double(gx) / Double(grid - 1))
                let px = min(width - 1, max(0, Int(xNorm * Double(width))))
                let offset = rowBase + px * bytesPerPixel
                let luma: UInt8
                if bytesPerPixel >= 3, offset + channelOffset + 2 < data.count {
                    let c0 = Int(data[offset + channelOffset])
                    let c1 = Int(data[offset + channelOffset + 1])
                    let c2 = Int(data[offset + channelOffset + 2])
                    luma = UInt8((c0 + c1 + c2) / 3)
                } else if offset < data.count {
                    luma = data[offset]
                } else {
                    luma = 0
                }
                if luma < minVal { minVal = luma }
                if luma > maxVal { maxVal = luma }
                signature.append(luma)
            }
        }
        return (signature, maxVal &- minVal)
    }

    private static func meanAbsDiff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let count = min(a.count, b.count)
        guard count > 0 else { return 0 }
        var sum = 0
        for i in 0..<count {
            let va = Int(a[i])
            let vb = Int(b[i])
            sum += va >= vb ? (va - vb) : (vb - va)
        }
        return Double(sum) / Double(count)
    }

    @concurrent
    private static func recognizeLines(in cgImage: CGImage) async throws -> [LectureOCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = false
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
        case unified = "Auto (List + Schema)"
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
        var schemaTopics: [String] = []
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
    var initialKind: ImportKind = .unified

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
    @State private var copiedPrompt = false

    @State private var scanning = false
    @State private var saving = false
    @State private var scanProgress: Double = 0
    @State private var scanStatus = ""
    @State private var hasScanned = false
    @State private var drafts: [DraftModule] = []
    @State private var schemaDrafts: [DraftSchema] = []
    @State private var errorMessage: String?

    init(model: PlanModel, initialSubjectID: String, initialKind: ImportKind = .unified) {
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
        switch importKind {
        case .schemaTopics:
            return schemaDrafts.filter { $0.include && !$0.schemaTopics.isEmpty }.count
        case .moduleList:
            return drafts.filter { $0.include && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        case .unified:
            let listCount = drafts.filter { $0.include && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
            let schemaCount = schemaDrafts.filter { $0.include && !$0.schemaTopics.isEmpty }.count
            return listCount > 0 ? listCount : schemaCount
        }
    }

    var body: some View {
        List {
            if saving {
                Section {
                    VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                        if model.isMatchingSchemas {
                            ProgressView(value: model.schemaMatchProgress)
                            Text("Matching Schema topics with Anki flashcards…")
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textSecondary)
                        } else {
                            HStack(spacing: AmgiSpacing.sm) {
                                ProgressView()
                                Text("Saving QBank import…")
                                    .amgiFont(.caption)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            scopeSection
            inputSection
            if hasScanned {
                switch importKind {
                case .schemaTopics:
                    schemaReviewSection
                case .moduleList:
                    reviewSection
                case .unified:
                    if !drafts.isEmpty {
                        reviewSection
                    }
                    if !schemaDrafts.isEmpty {
                        schemaReviewSection
                    }
                    if drafts.isEmpty && schemaDrafts.isEmpty {
                        reviewSection
                    }
                }
            }
        }
        .navigationTitle(importKind == .schemaTopics ? "Import QBank Schema" : "Import QBank Topics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .disabled(saving)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save \(selectedCount)") { saveAndClose() }
                    .disabled(selectedCount == 0 || scanning || saving || selectedSubject == nil)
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
        .onChange(of: importKind) { _, _ in
            hasScanned = false
            drafts = []
            schemaDrafts = []
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [
                .plainText,
                .json,
                .commaSeparatedText,
                UTType(filenameExtension: "md") ?? .plainText,
            ]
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
            .disabled(scanning || saving)

            Picker("Subject", selection: $selectedSubjectID) {
                ForEach(subjects) { subject in
                    Text(subject.name).tag(subject.id)
                }
            }
            .disabled(scanning || saving)

            if importKind != .schemaTopics {
                Toggle("Replace existing QBank list", isOn: $replaceExisting)
                    .disabled(scanning || saving)
            }
        } header: {
            Text("Destination")
        } footer: {
            let footerCopy: String = switch importKind {
            case .unified:
                "Automatically separates QBank module lists from opened Schema topic pages in one screen recording and matches lectures via Anki flashcards."
            case .moduleList:
                "Extracts Marrow QBank modules & MCQ counts and maps each QBank section cleanly to your Lecture systems."
            case .schemaTopics:
                "Reads Marrow Schema topics from module screens and auto-links lectures via your Anki flashcards."
            }
            Text(footerCopy)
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
                let recordingHint: String = switch importKind {
                case .unified:
                    "Record scrolling through the QBank list and opening module Schema pages in a single recording."
                case .moduleList:
                    "Record yourself scrolling slowly through Marrow's QBank list for this subject. Thumbnail text is filtered automatically."
                case .schemaTopics:
                    "Record yourself tapping into Marrow QBank modules so the Schema list appears on screen."
                }
                Text(recordingHint)
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                PhotosPicker(selection: $pickedVideo, matching: .videos) {
                    Label(buttonLabel, systemImage: "record.circle")
                        .frame(minHeight: 44)
                }
                .disabled(scanning || saving)

            case .screenshots:
                let photoLabel = hasScanned ? "Choose More Screenshots…" : "Choose Screenshots…"
                Text(
                    importKind == .schemaTopics
                        ? "Select screenshots of Marrow's QBank Schema screen (shows module name + Schema topic rows)."
                        : "Select screenshots of Marrow's QBank list or opened Schema screens."
                )
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                PhotosPicker(selection: $pickedPhotos, maxSelectionCount: 35, matching: .images) {
                    Label(photoLabel, systemImage: "photo.on.rectangle")
                        .frame(minHeight: 44)
                }
                .disabled(scanning || saving)

            case .textList:
                VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                    Text("Topic Hierarchy Format (Markdown or JSON)")
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.textPrimary)
                    Text("• `# System Name` starts a QBank section (e.g. `# General`, `# Endocrine System`).")
                    Text("• `Module Title - 20 MCQs` creates a module in exact order (numbers like `1.` are optional).")
                    Text("• `- Schema Topic` bullet lines underneath attach Schema topics for Anki flashcard matching.")
                    Text("• Or import/paste a structured `.md`, `.txt`, or `.json` file.")
                    Text("# General\nAcid-Base Disorders - 25 MCQs\n- Acidosis: Metabolic & Respiratory\n- Anion Gap")
                        .amgiFont(.micro, .monospaced)
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(AmgiSpacing.sm)
                        .background(
                            RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                                .fill(palette.surfaceElevated)
                        )
                }
                .amgiFont(.micro)
                .foregroundStyle(palette.textSecondary)

                Button {
                    UIPasteboard.general.string = QBankIndexExtractor.aiFormatPrompt
                    copiedPrompt = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copiedPrompt = false
                    }
                } label: {
                    Label(
                        copiedPrompt ? "Format Prompt Copied" : "Copy AI Format Prompt",
                        systemImage: copiedPrompt ? "checkmark" : "doc.on.doc"
                    )
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
                .tint(palette.accent)
                .disabled(scanning || saving)

                TextEditor(text: $listText)
                    .frame(minHeight: 150)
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
                    .disabled(listText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || scanning || saving)

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Import File…", systemImage: "doc")
                            .frame(minHeight: 40)
                    }
                    .buttonStyle(.bordered)
                    .disabled(scanning || saving)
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
                        if !draft.schemaTopics.isEmpty {
                            Text("\(draft.schemaTopics.count) schema")
                                .amgiFont(.micro, .monospacedDigits)
                                .foregroundStyle(palette.cardStateMature)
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
        scanStatus = switch importKind {
        case .unified: "Scanning QBank list & Schema frames…"
        case .moduleList: "Scanning QBank recording frames…"
        case .schemaTopics: "Scanning Schema frames…"
        }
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

            let scanMode: QBankIndexScanner.ScanMode = switch importKind {
            case .unified: .unified
            case .moduleList: .listOnly
            case .schemaTopics: .schemaOnly
            }
            let knownSubject = selectedSubject?.name
            let result = try await QBankIndexScanner.scanVideo(
                at: movie.url,
                knownSubjectName: knownSubject,
                mode: scanMode
            ) { progress in
                scanProgress = progress
                if progress < 0.22 {
                    let pct = Int((progress / 0.22) * 100)
                    scanStatus = "Filtering steady frames (\(pct)%)…"
                } else {
                    scanStatus = "Reading OCR text (\(Int(progress * 100))%)…"
                }
            }

            switch importKind {
            case .unified:
                applyUnified(entries: result.entries, schemas: result.schemas)
            case .moduleList:
                applyExtracted(result.entries)
            case .schemaTopics:
                applySchemas(result.schemas)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        scanning = true
        scanProgress = 0
        scanStatus = "Reading screenshots…"
        let knownSubject = selectedSubject?.name

        switch importKind {
        case .schemaTopics:
            var schemas: [ExtractedQBankSchema] = []
            for (idx, item) in items.enumerated() {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let found = try? await QBankIndexScanner.scanSchemaImage(data, knownSubjectName: knownSubject) {
                    schemas.append(contentsOf: found)
                }
                scanProgress = Double(idx + 1) / Double(items.count)
            }
            applySchemas(QBankIndexExtractor.mergeSchemas(schemas))

        case .moduleList:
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

        case .unified:
            var frames: [[ExtractedQBankEntry]] = []
            var schemas: [ExtractedQBankSchema] = []
            for (idx, item) in items.enumerated() {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let result = try? await QBankIndexScanner.scanImageUnified(data, knownSubjectName: knownSubject) {
                    if !result.entries.isEmpty {
                        frames.append(result.entries)
                    }
                    if let schema = result.schema {
                        schemas.append(schema)
                    }
                }
                scanProgress = Double(idx + 1) / Double(items.count)
            }
            applyUnified(
                entries: QBankIndexExtractor.mergeFrames(frames),
                schemas: QBankIndexExtractor.mergeSchemas(schemas)
            )
        }

        scanning = false
        pickedPhotos = []
    }

    private func parsePastedText() {
        let entries = QBankIndexExtractor.parseTextList(listText)
        let subjectName = selectedSubject?.name
        let extractedSchemas: [ExtractedQBankSchema] = entries.compactMap { entry in
            guard !entry.schemaTopics.isEmpty else { return nil }
            return ExtractedQBankSchema(
                moduleTitle: entry.title,
                subjectName: subjectName,
                questionCount: entry.questionCount,
                isCompleted: entry.isCompleted,
                schemaTopics: entry.schemaTopics
            )
        }

        if importKind == .schemaTopics {
            drafts = []
            applySchemas(extractedSchemas)
        } else {
            applyExtracted(entries, skipWeakTitleLinks: !extractedSchemas.isEmpty)
            if importKind == .unified {
                applySchemas(extractedSchemas)
            } else {
                schemaDrafts = []
            }
        }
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

    private func applyUnified(entries: [ExtractedQBankEntry], schemas: [ExtractedQBankSchema]) {
        applyExtracted(entries, skipWeakTitleLinks: !schemas.isEmpty)
        applySchemas(schemas)
        hasScanned = true
    }

    private func applyExtracted(_ entries: [ExtractedQBankEntry], skipWeakTitleLinks: Bool = false) {
        drafts = entries.map { entry in
            let sysID = selectedSubject.flatMap {
                SyllabusBuilder.matchSystemID(
                    forModuleTitle: entry.title,
                    qbankSystemName: entry.systemName,
                    in: $0
                )
            }
            let links = skipWeakTitleLinks
                ? []
                : (selectedSubject.map { QBankIndexExtractor.suggestLectureLinks(for: entry, in: $0) } ?? [])
            return DraftModule(
                id: "qbank::\(UUID().uuidString)",
                number: entry.number,
                title: SyllabusBuilder.medicalTitleCase(entry.title),
                systemName: entry.systemName.map(SyllabusBuilder.medicalTitleCase),
                systemID: sysID,
                questionCount: entry.questionCount,
                isCompleted: entry.isCompleted,
                schemaTopics: entry.schemaTopics.map(SyllabusBuilder.medicalTitleCase),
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
        let skipWeakTitleLinks = importKind == .unified && (!schemaDrafts.isEmpty || drafts.contains { !$0.schemaTopics.isEmpty })
        for i in drafts.indices {
            drafts[i].systemID = SyllabusBuilder.matchSystemID(
                forModuleTitle: drafts[i].title,
                qbankSystemName: drafts[i].systemName,
                in: subject
            )
            if skipWeakTitleLinks {
                drafts[i].linkedChapterIDs = []
            } else {
                let entry = ExtractedQBankEntry(
                    number: drafts[i].number,
                    title: drafts[i].title,
                    questionCount: drafts[i].questionCount,
                    systemName: drafts[i].systemName
                )
                drafts[i].linkedChapterIDs = QBankIndexExtractor.suggestLectureLinks(for: entry, in: subject)
            }
        }
    }

    private func saveAndClose() {
        guard let subject = selectedSubject else { return }
        let chosenSchemas = schemaDrafts.compactMap { d -> ExtractedQBankSchema? in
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
                systemID: d.systemID ?? SyllabusBuilder.matchSystemID(
                    forModuleTitle: formattedTitle,
                    qbankSystemName: formattedSys,
                    in: subject
                ),
                questionCount: max(1, d.questionCount),
                schemaTopics: d.schemaTopics.map(SyllabusBuilder.medicalTitleCase),
                linkedChapterIDs: d.linkedChapterIDs
            )
        }

        let synthesizedSchemas: [ExtractedQBankSchema] = modules.compactMap { mod in
            guard !mod.schemaTopics.isEmpty else { return nil }
            return ExtractedQBankSchema(
                moduleTitle: mod.title,
                subjectName: subject.name,
                questionCount: mod.questionCount,
                isCompleted: false,
                schemaTopics: mod.schemaTopics
            )
        }

        saving = true
        Task {
            defer { saving = false }
            switch importKind {
            case .schemaTopics:
                _ = await model.applyQBankSchemas(subjectID: subject.id, schemas: chosenSchemas)
            case .moduleList:
                if !synthesizedSchemas.isEmpty {
                    await model.saveUnifiedQBankImport(
                        subjectID: subject.id,
                        modules: modules,
                        schemas: synthesizedSchemas,
                        replace: replaceExisting
                    )
                } else {
                    await model.saveQBankModules(subjectID: subject.id, modules: modules, replace: replaceExisting)
                }
            case .unified:
                let schemasToApply = chosenSchemas.isEmpty ? synthesizedSchemas : chosenSchemas
                await model.saveUnifiedQBankImport(
                    subjectID: subject.id,
                    modules: modules,
                    schemas: schemasToApply,
                    replace: replaceExisting
                )
            }
            dismiss()
        }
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
