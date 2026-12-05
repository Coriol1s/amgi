//
//  VideoDurationImportView.swift
//  PlanFeature
//
//  Imports Marrow lecture video durations on-device from lecture index
//  screenshots, scrolling screen recordings, or pasted/imported text/CSV
//  lists, matches them to syllabus chapters, and saves synced minutes.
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

private struct ImportedVideoFile: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { item in
            SentTransferredFile(item.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("vitals-index-\(UUID().uuidString)")
                .appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest)
        }
    }
}

private enum LectureDurationScanner {
    static func scanImage(_ data: Data) async throws -> [LectureOCRLine] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return [] }
        return try await recognizeLines(in: cg)
    }

    static func scanVideo(
        at url: URL,
        onProgress: @MainActor @Sendable (Double) -> Void
    ) async throws -> [ExtractedLectureEntry] {
        let asset = AVURLAsset(url: url)
        let durationTime = try await asset.load(.duration)
        let totalSeconds = CMTimeGetSeconds(durationTime)
        guard totalSeconds.isFinite, totalSeconds > 0 else { return [] }

        let maxFrames = 60
        let stepSeconds = max(0.65, totalSeconds / Double(maxFrames))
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
        generator.maximumSize = CGSize(width: 1440, height: 1440)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

        var entries: [ExtractedLectureEntry] = []
        for (idx, time) in times.enumerated() {
            if let result = try? await generator.image(at: time),
               let frameLines = try? await recognizeLines(in: result.image) {
                entries.append(contentsOf: LectureDurationExtractor.extractEntries(from: frameLines))
            }
            await onProgress(Double(idx + 1) / Double(times.count))
        }
        return entries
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

struct VideoDurationImportView: View {
    private enum SourceMode: String, CaseIterable, Identifiable {
        case screenshots = "Screenshots"
        case recording = "Screen Recording"
        case textList = "Paste / File"

        var id: String { rawValue }
    }

    private struct ReviewMatch: Identifiable {
        let chapterID: String
        let chapterName: String
        let subjectName: String
        let systemName: String
        let extractedTitle: String
        var minutes: Int
        var include: Bool

        var id: String { chapterID }
    }

    let model: PlanModel
    var initialSubjectID: String? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var mode: SourceMode = .screenshots
    @State private var selectedSubjectID: String?
    @State private var selectedSystemID: String?
    @State private var didInitScope = false

    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var pickedVideo: PhotosPickerItem?
    @State private var listText = ""
    @State private var showFileImporter = false

    @State private var scanning = false
    @State private var scanProgress: Double = 0
    @State private var scanStatus = ""
    @State private var hasScanned = false
    @State private var extractedEntries: [ExtractedLectureEntry] = []
    @State private var matches: [ReviewMatch] = []
    @State private var unmatched: [ExtractedLectureEntry] = []
    @State private var manualOverrides: [String: Int] = [:]
    @State private var errorMessage: String?

    private var subjects: [PlanSubject] { model.state.syllabus.subjects }
    private var selectedSubject: PlanSubject? { subjects.first { $0.id == selectedSubjectID } }
    private var systems: [PlanSystem] { selectedSubject?.systems ?? [] }

    private var selectedUpdates: [String: Int] {
        var result: [String: Int] = manualOverrides
        for item in matches where item.include && (1...600).contains(item.minutes) {
            result[item.chapterID] = item.minutes
        }
        return result
    }

    var body: some View {
        List {
            scopeSection
            inputSection
            if hasScanned {
                reviewSection
                if !unmatched.isEmpty {
                    unmatchedSection
                }
            }
        }
        .navigationTitle("Import Video Lengths")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save \(selectedUpdates.count)") { saveAndClose() }
                    .disabled(selectedUpdates.isEmpty || scanning)
            }
        }
        .onAppear {
            guard !didInitScope else { return }
            didInitScope = true
            selectedSubjectID = initialSubjectID
        }
        .onChange(of: selectedSubjectID) { _, newValue in
            if let sysID = selectedSystemID,
               !(subjects.first { $0.id == newValue }?.systems.contains { $0.id == sysID } ?? false) {
                selectedSystemID = nil
            }
            if hasScanned {
                recomputeMatches()
            }
        }
        .onChange(of: selectedSystemID) { _, _ in
            if hasScanned {
                recomputeMatches()
            }
        }
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            Task { await importPhotos(items) }
        }
        .onChange(of: pickedVideo) { _, item in
            guard let item else { return }
            Task { await importVideo(item) }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.plainText, .commaSeparatedText]
        ) { result in
            handleFileImport(result)
        }
        .alert("Couldn't import file", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Sections

    private var scopeSection: some View {
        Section {
            Picker("Subject", selection: $selectedSubjectID) {
                Text("All Subjects").tag(String?.none)
                ForEach(subjects) { subject in
                    Text(subject.name).tag(Optional(subject.id))
                }
            }
            if !systems.isEmpty {
                Picker("System", selection: $selectedSystemID) {
                    Text("All Systems").tag(String?.none)
                    ForEach(systems) { system in
                        Text(system.name).tag(Optional(system.id))
                    }
                }
            }
        } header: {
            Text("Syllabus scope")
        } footer: {
            Text("Optional: narrow matching to one Subject or System when titles overlap.")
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
            case .screenshots:
                Text("Select screenshots of Marrow's lecture index. Vitals pairs each video duration with its title above and matches by topic name.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                PhotosPicker(selection: $pickedPhotos, maxSelectionCount: 30, matching: .images) {
                    Label(hasScanned ? "Choose More Screenshots…" : "Choose Screenshots…", systemImage: "photo.on.rectangle")
                        .frame(minHeight: 44)
                }
                .disabled(scanning)

            case .recording:
                Text("Pick a short scrolling screen recording of a Marrow subject index. Frames are read on-device and matched automatically.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                PhotosPicker(selection: $pickedVideo, matching: .videos) {
                    Label("Choose Screen Recording…", systemImage: "record.circle")
                        .frame(minHeight: 44)
                }
                .disabled(scanning)

            case .textList:
                Text("Paste lines like \"Diarrhea - 40 min\" or \"Diarrhea, 40\" or import a .txt / .csv file.")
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
            if matches.isEmpty {
                Text("No syllabus chapters matched yet. Try scoping to the Subject or pasting the list.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            }
            ForEach($matches) { $match in
                VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                    Toggle(isOn: $match.include) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(match.chapterName)
                                .amgiFont(.bodyEmphasis)
                                .foregroundStyle(palette.textPrimary)
                            Text("\(match.subjectName) › \(match.systemName)")
                                .amgiFont(.micro)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    HStack {
                        let suggested = model.state.settings.suggestedVideoMinutes(forRawMinutes: match.minutes)
                        Text("Suggested task: \(durationText(suggested))")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.accent)
                        Spacer()
                        Stepper(
                            "\(match.minutes) min",
                            value: $match.minutes,
                            in: 1...600,
                            step: 1
                        )
                        .amgiFont(.captionBold, .monospacedDigits)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("\(matches.count) matched chapter\(matches.count == 1 ? "" : "s")")
        } footer: {
            Text("Suggested task lengths update from Plan Settings › Video duration estimate (\(String(format: "%.2g", model.state.settings.videoPlaybackSpeed))× speed, +\(model.state.settings.videoNotesBufferPercent)% buffer).")
        }
    }

    private var unmatchedSection: some View {
        Section {
            ForEach(unmatched) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.textPrimary)
                        Text("\(entry.minutes) min" + (entry.contextHints.isEmpty ? "" : " · \(entry.contextHints.joined(separator: " › "))"))
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    if let assignChapters = linkableChapters, !assignChapters.isEmpty {
                        Menu("Link…") {
                            ForEach(assignChapters) { ch in
                                Button(ch.name) {
                                    manualOverrides[ch.id] = entry.minutes
                                    unmatched.removeAll { $0.id == entry.id }
                                    if !matches.contains(where: { $0.chapterID == ch.id }),
                                       let loc = model.state.syllabus.location(of: ch.id) {
                                        matches.append(
                                            ReviewMatch(
                                                chapterID: ch.id,
                                                chapterName: ch.name,
                                                subjectName: loc.subject.name,
                                                systemName: loc.system.name,
                                                extractedTitle: entry.title,
                                                minutes: entry.minutes,
                                                include: true
                                            )
                                        )
                                    }
                                }
                            }
                        }
                        .amgiFont(.captionBold)
                    }
                }
            }
        } header: {
            Text("\(unmatched.count) unmatched (e.g. intro videos)")
        }
    }

    private var linkableChapters: [PlanChapter]? {
        if let selectedSubject {
            if let selectedSystemID, let sys = selectedSubject.systems.first(where: { $0.id == selectedSystemID }) {
                return sys.chapters
            }
            return selectedSubject.chapters.count <= 250 ? selectedSubject.chapters : nil
        }
        return nil
    }

    // MARK: - Actions

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        scanning = true
        scanProgress = 0
        scanStatus = "Reading screenshots…"
        var collected: [ExtractedLectureEntry] = []
        for (idx, item) in items.enumerated() {
            if let data = try? await item.loadTransferable(type: Data.self),
               let lines = try? await LectureDurationScanner.scanImage(data) {
                collected.append(contentsOf: LectureDurationExtractor.extractEntries(from: lines))
            }
            scanProgress = Double(idx + 1) / Double(items.count)
        }
        extractedEntries = collected
        recomputeMatches()
        hasScanned = true
        scanning = false
        pickedPhotos = []
    }

    private func importVideo(_ item: PhotosPickerItem) async {
        scanning = true
        scanProgress = 0
        scanStatus = "Scanning screen recording…"
        defer {
            scanning = false
            pickedVideo = nil
        }
        do {
            guard let movie = try await item.loadTransferable(type: ImportedVideoFile.self) else {
                errorMessage = "Could not open the selected video."
                return
            }
            defer { try? FileManager.default.removeItem(at: movie.url) }

            extractedEntries = try await LectureDurationScanner.scanVideo(at: movie.url) { progress in
                scanProgress = progress
            }
            recomputeMatches()
            hasScanned = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func parsePastedText() {
        extractedEntries = LectureDurationExtractor.parseTextList(listText)
        recomputeMatches()
        hasScanned = true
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

    private func recomputeMatches() {
        let report = LectureDurationExtractor.match(
            entries: extractedEntries,
            in: model.state.syllabus,
            existingDurations: model.state.videoDurations,
            scopedSubjectID: selectedSubjectID,
            scopedSystemID: selectedSystemID
        )
        matches = report.matched.map { item in
            ReviewMatch(
                chapterID: item.chapterID,
                chapterName: item.chapterName,
                subjectName: item.subjectName,
                systemName: item.systemName,
                extractedTitle: item.extractedTitle,
                minutes: item.minutes,
                include: true
            )
        }
        unmatched = report.unmatched
    }

    private func saveAndClose() {
        let updates = selectedUpdates
        Task { await model.saveVideoDurations(updates) }
        dismiss()
    }
}
