//
//  ChapterSearchSheet.swift
//  PlanFeature
//
//  Global cross-subject chapter search & quick scheduling (#14) and the
//  Spaced Chapter Revision queue sheet (#24).
//

import AppCore
import AppShared
import SwiftUI
import Theme
import UI

struct GlobalChapterSearchView: View {
    let model: PlanModel
    let onLogQBank: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var query = ""
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case unwatched = "Unwatched"
        case needsQBank = "Needs QBank"
        case dueRevision = "Due Revision"

        var id: String { rawValue }
    }

    private struct Entry: Identifiable {
        var id: String { chapter.id }
        var subject: PlanSubject
        var system: PlanSystem
        var chapter: PlanChapter
    }

    private var dueIDs: Set<String> {
        Set(model.dueRevisions.map(\.chapterID))
    }

    private var entries: [Entry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out: [Entry] = []
        for subject in model.state.syllabus.subjects {
            for system in subject.systems {
                for chapter in system.chapters {
                    let p = model.progress(chapter.id)
                    switch filter {
                    case .all: break
                    case .unwatched: if p.video != nil { continue }
                    case .needsQBank: if p.qbank != nil { continue }
                    case .dueRevision: if !dueIDs.contains(chapter.id) { continue }
                    }
                    if !q.isEmpty {
                        let match = chapter.name.lowercased().contains(q)
                            || system.name.lowercased().contains(q)
                            || subject.name.lowercased().contains(q)
                        if !match { continue }
                    }
                    out.append(Entry(subject: subject, system: system, chapter: chapter))
                }
            }
        }
        return out
    }

    var body: some View {
        List {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AmgiSpacing.xs) {
                        ForEach(Filter.allCases) { item in
                            let active = filter == item
                            Button {
                                filter = item
                            } label: {
                                Text(item.rawValue)
                                    .amgiFont(.captionBold)
                                    .foregroundStyle(active ? palette.background : palette.textPrimary)
                                    .padding(.horizontal, AmgiSpacing.md)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(active ? palette.accent : palette.surfaceElevated))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            if entries.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ForEach(entries.prefix(120)) { entry in
                    row(entry)
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: "Search chapters, systems, or subjects")
        .navigationTitle("Find Chapter")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }
            }
        }
    }

    private func row(_ entry: Entry) -> some View {
        let p = model.progress(entry.chapter.id)
        let hideChapterQBank = entry.subject.usesIndependentQBank
        let nextKind: PlanItemKind = p.video == nil ? .video : ((!hideChapterQBank && p.qbank == nil) ? .qbank : .notes)
        let subjectColor = model.color(for: model.subjectTags.tag(forSubjectName: entry.subject.name)) ?? palette.accent

        return HStack(spacing: AmgiSpacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(subjectColor).frame(width: 7, height: 7)
                    Text("\(entry.subject.name) › \(entry.system.name)")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
                Text(entry.chapter.name)
                    .amgiFont(.body)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(2)
                if let mins = model.rawVideoMinutes(for: entry.chapter.id) {
                    Text("\(mins)m video")
                        .amgiFont(.micro, .monospacedDigits)
                        .foregroundStyle(palette.textTertiary)
                }
            }

            Spacer(minLength: AmgiSpacing.xs)

            ChapterStageCircles(
                videoDone: p.isDone(.video),
                qbankDone: p.isDone(.qbank),
                flashcardsDone: p.isDone(.flashcards),
                showQBank: !hideChapterQBank,
                showFlashcards: true,
                size: 22
            )

            Menu {
                Button("Start Timer", systemImage: "play.fill") {
                    Task { await FocusModel.shared.startImmediateChapter(chapterID: entry.chapter.id, kind: nextKind) }
                    dismiss()
                }
                Button("Schedule in Free Time", systemImage: "calendar.badge.plus") {
                    Task { await model.scheduleInNextFreeSlot(chapterID: entry.chapter.id, kind: nextKind) }
                }
                Divider()
                Button(p.video == nil ? "Mark Video Watched" : "Unmark Video", systemImage: "play.rectangle") {
                    Task { await model.toggle(.video, chapterID: entry.chapter.id) }
                }
                if !hideChapterQBank {
                    Button("Log QBank Score…", systemImage: "list.bullet.clipboard") {
                        dismiss()
                        onLogQBank(entry.chapter.id)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 36, height: 36)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Spaced Revision Queue

struct SpacedRevisionSheet: View {
    let model: PlanModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        List {
            if model.dueRevisions.isEmpty {
                ContentUnavailableView(
                    "No revisions due",
                    systemImage: "checkmark.circle",
                    description: Text("Completed chapters resurface automatically according to your spaced revision intervals.")
                )
            } else {
                Section {
                    Text("Completed chapters due for quick notes or active recall review.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }

                ForEach(model.dueRevisions) { item in
                    revisionRow(item)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Due for Revision")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    private func revisionRow(_ item: SpacedRevisionItem) -> some View {
        let dotColor = model.color(for: model.subjectTags.tag(forSubjectName: item.subjectName)) ?? palette.accent
        return VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
            HStack(spacing: 6) {
                Circle().fill(dotColor).frame(width: 7, height: 7)
                Text("\(item.subjectName) › \(item.systemName)")
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                Spacer()
                Text(item.daysOverdue == 0 ? "Due today" : "\(item.daysOverdue)d overdue")
                    .amgiFont(.micro, .monospacedDigits)
                    .foregroundStyle(item.daysOverdue > 3 ? palette.warning : palette.link)
            }

            Text(item.chapterName)
                .amgiFont(.bodyEmphasis)
                .foregroundStyle(palette.textPrimary)

            HStack(spacing: AmgiSpacing.sm) {
                Text("\(item.intervalDays)d revisit")
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(palette.surfaceElevated))

                Spacer()

                Button("Schedule") {
                    Task { await model.scheduleInNextFreeSlot(chapterID: item.chapterID, kind: .notes, durationMinutes: 20) }
                }
                .amgiFont(.captionBold)
                .foregroundStyle(palette.link)
                .padding(.horizontal, AmgiSpacing.sm)
                .padding(.vertical, 5)
                .background(Capsule().fill(palette.accent.opacity(0.14)))
                .buttonStyle(.plain)

                Button("Mark Revised") {
                    Task { await model.markRevised(chapterID: item.chapterID) }
                }
                .amgiFont(.captionBold)
                .foregroundStyle(palette.positive)
                .padding(.horizontal, AmgiSpacing.sm)
                .padding(.vertical, 5)
                .background(Capsule().fill(palette.positive.opacity(0.16)))
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, AmgiSpacing.xxs)
    }
}
