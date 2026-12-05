//
//  SubjectView.swift
//  PlanFeature
//
//  One subject: its systems, each listing chapters with video and QBank
//  ticks, the QBank score and how many of the chapter's cards are seen.
//

import AppCore
import AppShared
import SwiftUI
import Theme
import UI

struct SubjectView: View {
    let model: PlanModel
    let subjectID: String

    @Environment(\.palette) private var palette
    @State private var expanded: Set<String> = []
    @State private var qbankChapter: String?
    @State private var showImportDurations = false

    private var subject: PlanSubject? {
        model.state.syllabus.subjects.first { $0.id == subjectID }
    }

    var body: some View {
        Group {
            if let subject {
                List {
                    Section {
                        summary(subject)
                    }
                    ForEach(subject.systems) { system in
                        Section {
                            DisclosureGroup(isExpanded: binding(for: system.id)) {
                                ForEach(system.chapters) { chapter in
                                    chapterRow(chapter)
                                }
                            } label: {
                                systemLabel(system)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .navigationTitle(subject.name)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showImportDurations = true
                        } label: {
                            Label("Video Lengths", systemImage: "film.stack")
                        }
                    }
                }
                .task(id: subject.id) { await model.loadCardCounts(for: subject) }
                .onAppear {
                    // Open the system holding the next unwatched chapter.
                    if expanded.isEmpty,
                       let next = model.nextVideo,
                       let system = subject.systems.first(where: { $0.chapters.contains { $0.id == next.chapterID } }) {
                        expanded.insert(system.id)
                    }
                }
            } else {
                ContentUnavailableView("Subject removed", systemImage: "books.vertical")
            }
        }
        .sheet(item: Binding(
            get: { qbankChapter.map(ChapterRef.init) },
            set: { qbankChapter = $0?.id }
        )) { ref in
            NavigationStack { LogQBankView(model: model, chapterID: ref.id) }
        }
        .background {
            Color.clear
                .sheet(isPresented: $showImportDurations) {
                    NavigationStack {
                        VideoDurationImportView(model: model, initialSubjectID: subjectID)
                    }
                }
        }
    }

    private struct ChapterRef: Identifiable { let id: String }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(id) },
            set: { open in
                if open { expanded.insert(id) } else { expanded.remove(id) }
            }
        )
    }

    // MARK: Summary

    private func summary(_ subject: PlanSubject) -> some View {
        let tally = PlanMath.tally(subject.chapters, progress: model.state.progress)
        let cards = model.subjectCards[subject.id]
        return VStack(spacing: AmgiSpacing.md) {
            HStack(alignment: .top, spacing: AmgiSpacing.md) {
                stat("Videos", "\(tally.videos)", "/\(tally.chapters)", Double(tally.videos) / Double(max(1, tally.chapters)), palette.accent)
                stat("QBanks", "\(tally.qbanks)", "/\(tally.chapters)", Double(tally.qbanks) / Double(max(1, tally.chapters)), palette.warning)
                if let cards, cards.total > 0 {
                    stat("Cards seen", "\(cards.seen)", "/\(cards.total)", cards.fraction, palette.cardStateMature)
                }
            }
        }
        .padding(.vertical, AmgiSpacing.xs)
    }

    private func stat(_ label: String, _ value: String, _ suffix: String, _ fraction: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
            Text(label)
                .amgiFont(.micro)
                .foregroundStyle(palette.textSecondary)
            HStack(spacing: 0) {
                Text(value).foregroundStyle(palette.textPrimary)
                Text(suffix).foregroundStyle(palette.textSecondary)
            }
            .amgiFont(.bodyEmphasis, .monospacedDigits)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            PlanBar(value: fraction, color: color, height: 5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Rows

    private func systemLabel(_ system: PlanSystem) -> some View {
        let tally = PlanMath.tally(system.chapters, progress: model.state.progress)
        let complete = tally.chapters > 0 && tally.complete == tally.chapters
        return VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
            HStack {
                Text(system.name)
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                if complete {
                    Text("Complete")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.positive)
                } else {
                    Text("\(tally.complete)/\(tally.chapters)")
                        .amgiFont(.caption, .monospacedDigits)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            PlanBar(value: tally.fraction, color: complete ? palette.positive : palette.accent, height: 5)
        }
        .padding(.vertical, AmgiSpacing.xs)
    }

    private func chapterRow(_ chapter: PlanChapter) -> some View {
        let p = model.progress(chapter.id)
        let cards = model.chapterCards[chapter.id]
        return HStack(spacing: AmgiSpacing.xs) {
            VStack(alignment: .leading, spacing: 2) {
                Text(chapter.name)
                    .amgiFont(.body)
                    .foregroundStyle(palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: AmgiSpacing.sm) {
                    if let videoMins = model.rawVideoMinutes(for: chapter.id) {
                        Label("\(videoMins)m", systemImage: "film")
                            .foregroundStyle(palette.textSecondary)
                    }
                    if let result = p.qbankResult {
                        Text("QBank \(result.correct)/\(result.total)")
                            .foregroundStyle(result.fraction >= 0.6 ? palette.positive : palette.danger)
                    } else if p.qbank != nil {
                        Text("QBank done").foregroundStyle(palette.positive)
                    }
                    if let cards, cards.total > 0 {
                        Text("\(cards.seen)/\(cards.total) cards")
                            .foregroundStyle(palette.textSecondary)
                        if cards.due > 0 {
                            Text("\(cards.due) due").foregroundStyle(palette.cardStateMature)
                        }
                    }
                }
                .amgiFont(.micro, .monospacedDigits)
            }
            Spacer(minLength: AmgiSpacing.xs)
            VStack(spacing: 0) {
                PlanCheckButton(isOn: p.video != nil, label: "Video watched: \(chapter.name)", tint: palette.accent) {
                    Task { await model.toggle(.video, chapterID: chapter.id) }
                }
                Text("Video").amgiFont(.micro).foregroundStyle(palette.textTertiary)
            }
            VStack(spacing: 0) {
                PlanCheckButton(isOn: p.qbank != nil, label: "QBank done: \(chapter.name)", tint: palette.warning) {
                    if p.qbank != nil {
                        Task { await model.set(.qbank, chapterID: chapter.id, done: false, result: nil) }
                    } else {
                        qbankChapter = chapter.id
                    }
                }
                Text("QBank").amgiFont(.micro).foregroundStyle(palette.textTertiary)
            }
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task { await model.toggle(.video, chapterID: chapter.id) }
            } label: {
                Label(p.video == nil ? "Watched" : "Unwatch", systemImage: p.video == nil ? "checkmark" : "arrow.uturn.backward")
            }
            .tint(palette.accent)
        }
        .swipeActions(edge: .trailing) {
            Button {
                qbankChapter = chapter.id
            } label: {
                Label("Log QBank", systemImage: "list.bullet.clipboard")
            }
            .tint(palette.warning)
            Button {
                Task { await model.toggle(.notes, chapterID: chapter.id) }
            } label: {
                Label(p.notes == nil ? "Notes read" : "Unread", systemImage: "book")
            }
            .tint(palette.info)
        }
    }
}
