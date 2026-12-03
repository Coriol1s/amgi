//
//  WeakAreasView.swift
//  PlanFeature
//
//  Which chapters are weak, judged by flashcard performance (plus QBank
//  scores), with one-tap decks of their weak cards.
//

import AnkiKit
import AppCore
import SwiftUI
import Theme
import UI

struct WeakAreasView: View {
    let model: PlanModel
    let onStudyDeck: (DeckID) -> Void

    @Environment(\.palette) private var palette
    @State private var sort: Sort = .weakest
    @State private var building: String?

    enum Sort: String, CaseIterable, Identifiable {
        case weakest = "Weakest first"
        case subject = "By subject"
        var id: String { rawValue }
    }

    var body: some View {
        List {
            Section {
                Text("From your flashcard reviews (cards failed in the last 30 days, cards you've probably forgotten, cards failed three or more times) and your QBank scores. Chapters without flashcards are judged on their QBank score alone.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                if let progress = model.weaknessProgress {
                    ProgressView(value: progress) { Text("Checking chapters…").amgiFont(.caption) }
                } else {
                    Button {
                        Task { await model.computeWeakness() }
                    } label: {
                        Label(model.weakness.isEmpty ? "Check My Chapters" : "Refresh", systemImage: "arrow.clockwise")
                            .frame(minHeight: 44)
                    }
                    if let date = model.weakness.values.map(\.computedAt).max() {
                        Text("Last checked \(date.formatted(.relative(presentation: .named)))")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textTertiary)
                    }
                }
                Picker("Sort", selection: $sort) {
                    ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            switch sort {
            case .weakest: weakestSections
            case .subject: subjectSections
            }
        }
        .navigationTitle("Weak Areas")
        .task {
            if model.weakness.isEmpty { await model.computeWeakness() }
        }
    }

    // MARK: Weakest first

    @ViewBuilder
    private var weakestSections: some View {
        let items = model.weakChapters
        let flagged = items.filter { $0.weakness.level >= .watch }
        Section {
            if flagged.isEmpty {
                Text(model.weakness.isEmpty && items.isEmpty ? "Not checked yet." : "No weak chapters right now.")
                    .foregroundStyle(palette.textSecondary)
            }
            ForEach(flagged) { item in
                chapterRow(item.chapter, weakness: item.weakness, subtitle: "\(item.subjectName) › \(item.systemName)")
            }
        } header: {
            Text("Needs work")
        } footer: {
            let unknown = model.state.syllabus.allChapters.filter { $0.tag != nil && (model.weakness[$0.id]?.level ?? .notEnoughData) == .notEnoughData }.count
            if unknown > 0 {
                Text("\(unknown) chapters don't have enough reviews yet to judge.")
            }
        }
    }

    // MARK: By subject

    @ViewBuilder
    private var subjectSections: some View {
        let judged = Dictionary(model.weakChapters.map { ($0.id, $0.weakness) }, uniquingKeysWith: { a, _ in a })
        ForEach(model.state.syllabus.subjects.filter { subject in subject.chapters.contains { judged[$0.id] != nil } }) { subject in
            Section(subject.name) {
                ForEach(subject.systems.filter { system in system.chapters.contains { judged[$0.id] != nil } }) { system in
                    let chapters = system.chapters.compactMap { c -> WeakPair? in
                        judged[c.id].map { WeakPair(chapter: c, weakness: $0) }
                    }
                    let total = ChapterWeakness.combine(chapters.map { $0.weakness })
                    DisclosureGroup {
                        ForEach(chapters) { pair in
                            chapterRow(pair.chapter, weakness: pair.weakness, subtitle: nil)
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(system.name).amgiFont(.bodyEmphasis)
                                if let total { statsLine(total) }
                            }
                            Spacer()
                            if let total { badge(total.level) }
                        }
                        .contextMenu {
                            if let tag = system.chapters.first?.tag.flatMap(WeaknessQueries.parent) {
                                Button("Study Weak Cards in \(system.name)", systemImage: "play.fill") {
                                    study(tag: tag, title: system.name)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Rows

    private func chapterRow(_ chapter: PlanChapter, weakness: ChapterWeakness, subtitle: String?) -> some View {
        HStack(alignment: .center, spacing: AmgiSpacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(chapter.name).amgiFont(.body)
                if let subtitle {
                    Text(subtitle).amgiFont(.micro).foregroundStyle(palette.textTertiary)
                }
                statsLine(weakness)
            }
            Spacer(minLength: AmgiSpacing.xs)
            if weakness.level >= .watch, let tag = chapter.tag {
                Button {
                    study(tag: tag, title: chapter.name)
                } label: {
                    if building == tag {
                        ProgressView().frame(width: 44, height: 44)
                    } else {
                        Label("Study", systemImage: "play.fill")
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                    }
                }
                .buttonStyle(.bordered)
                .tint(palette.accent)
                .accessibilityLabel("Study weak cards in \(chapter.name)")
            }
            badge(weakness.level)
        }
        .padding(.vertical, 2)
    }

    private func statsLine(_ w: ChapterWeakness) -> some View {
        var parts: [String] = []
        if let rate = w.failRate { parts.append("Failed \(Int((rate * 100).rounded()))%") }
        if w.forgotten > 0 { parts.append("\(w.forgotten) forgotten") }
        if w.trouble > 0 { parts.append("\(w.trouble) trouble") }
        if let q = w.qbank { parts.append("QBank \(q.correct)/\(q.total)") }
        if parts.isEmpty { parts.append("\(w.seen) cards seen") }
        return Text(parts.joined(separator: " · "))
            .amgiFont(.micro, .monospacedDigits)
            .foregroundStyle(palette.textSecondary)
    }

    private func badge(_ level: WeaknessLevel) -> some View {
        let color: Color = switch level {
        case .weak: palette.danger
        case .watch: palette.warning
        case .strong: palette.positive
        case .notEnoughData: palette.textTertiary
        }
        return Text(level == .notEnoughData ? "–" : level.title)
            .amgiFont(.micro)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.14)))
            .foregroundStyle(color)
            .fixedSize()
    }

    private func study(tag: String, title: String) {
        building = tag
        Task {
            if let id = await model.buildWeakDeck(tag: tag, title: title) {
                onStudyDeck(id)
            }
            building = nil
        }
    }
}

private struct WeakPair: Identifiable {
    var chapter: PlanChapter
    var weakness: ChapterWeakness
    var id: String { chapter.id }
}
