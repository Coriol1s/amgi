//
//  CatchUpView.swift
//  PlanFeature
//
//  Log a backlog in one go: read screenshots of Marrow's progress screens,
//  find the chapter names on them, and tick the chosen ones.
//

import AppCore
import PhotosUI
import SwiftUI
import Theme
import UI

struct CatchUpView: View {
    let model: PlanModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var picked: [PhotosPickerItem] = []
    @State private var reading = false
    @State private var matches: [Match] = []
    @State private var markVideo = true
    @State private var markQBank = false
    @State private var scanned = false

    struct Match: Identifiable {
        var id: String { chapter.id }
        var chapter: PlanChapter
        var systemName: String
        var include: Bool
    }

    var body: some View {
        List {
            Section {
                Text("Screenshot Marrow's list of chapters you've finished, then choose the screenshots here. Vitals finds the chapter names on them and lets you tick them all at once.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                // The label closure is @Sendable: read the state outside it.
                let pickerTitle = scanned ? "Choose Different Screenshots…" : "Choose Screenshots…"
                PhotosPicker(selection: $picked, maxSelectionCount: 30, matching: .screenshots) {
                    Label(pickerTitle, systemImage: "photo.on.rectangle")
                        .frame(minHeight: 44)
                }
                if reading { ProgressView("Reading…") }
            }
            if scanned {
                Section {
                    Toggle("Mark video watched", isOn: $markVideo)
                    Toggle("Mark QBank done", isOn: $markQBank)
                }
                Section {
                    if matches.isEmpty {
                        Text("No chapter names found on these screenshots.")
                            .foregroundStyle(palette.textSecondary)
                    }
                    ForEach($matches) { $match in
                        Toggle(isOn: $match.include) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(match.chapter.name).amgiFont(.body)
                                Text(match.systemName).amgiFont(.micro).foregroundStyle(palette.textTertiary)
                            }
                        }
                        .frame(minHeight: 44)
                    }
                } header: {
                    Text("\(matches.count) chapters found")
                }
            }
        }
        .navigationTitle("Catch Up")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Mark \(matches.filter(\.include).count)") { apply() }
                    .disabled(matches.filter(\.include).isEmpty || (!markVideo && !markQBank))
            }
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            Task { await read(items) }
        }
    }

    private func read(_ items: [PhotosPickerItem]) async {
        reading = true
        var lines: [String] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let page = try? await QuestionScanner.scan(data) else { continue }
            for block in page.blocks {
                if case .line(let l) = block { lines.append(l.text) }
            }
        }
        matches = Self.match(lines: lines, in: model.state.syllabus, progress: model.state.progress)
        scanned = true
        reading = false
        picked = []
    }

    /// Chapters whose name (without its number) appears in a line.
    static func match(lines: [String], in syllabus: PlanSyllabus, progress: PlanProgress) -> [Match] {
        func words(_ s: String) -> [String] {
            s.lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
                .filter { !$0.allSatisfy(\.isNumber) && $0.count > 1 }
        }
        let lineWords = lines.map { Set(words($0)) }.filter { !$0.isEmpty }
        var result: [Match] = []
        for subject in syllabus.subjects {
            for system in subject.systems {
                for chapter in system.chapters {
                    let name = words(chapter.name)
                    guard !name.isEmpty else { continue }
                    let found = lineWords.contains { line in
                        let shared = name.filter { line.contains($0) }.count
                        return Double(shared) / Double(name.count) >= 0.8 && Double(shared) / Double(line.count) >= 0.5
                    }
                    if found {
                        let alreadyDone = progress[chapter.id].isDone(.video)
                        result.append(Match(chapter: chapter, systemName: "\(subject.name) › \(system.name)", include: !alreadyDone))
                    }
                }
            }
        }
        return result
    }

    private func apply() {
        let chosen = matches.filter(\.include).map(\.chapter.id)
        let video = markVideo, qbank = markQBank
        Task {
            for id in chosen {
                if video { await model.set(.video, chapterID: id, done: true, result: nil, reward: false) }
                if qbank { await model.set(.qbank, chapterID: id, done: true, result: nil, reward: false) }
            }
        }
        dismiss()
    }
}
