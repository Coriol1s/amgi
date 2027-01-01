//
//  SubjectView.swift
//  PlanFeature
//
//  One subject with independent Lectures (videos, notes, linked cards) and
//  QBank modules (topics, MCQ counts, scores, many-to-many lecture links), plus
//  1-tap syllabus repair & editing.
//

import AnkiKit
import AppCore
import AppShared
import Foundation
import SwiftUI
import Theme
import UI

struct SubjectView: View {
    let model: PlanModel
    let subjectID: String
    var onStudyDeck: ((DeckID) -> Void)? = nil
    /// A system to open and scroll to on arrival.
    var initialSystemID: String? = nil

    @Environment(\.palette) private var palette
    @State private var didOpenInitialSystem = false
    @State private var sectionTab: SubjectSectionTab = .lectures
    @State private var expanded: Set<String> = []
    @State private var qbankChapter: String?
    @State private var loggingQBankModule: PlanQBankModule?
    @State private var linkingQBankModuleID: String?
    @State private var showImportDurations = false
    @State private var showImportQBank = false
    @State private var showImportSchema = false
    @State private var showQBankEditor = false
    @State private var showSyllabusEditor = false
    @State private var showAddQBankModule = false
    @State private var filter: ChapterFilter = .all

    private enum SubjectSectionTab: String, CaseIterable, Identifiable {
        case lectures = "Lectures"
        case qbank = "QBank"

        var id: String { rawValue }
    }

    private enum ChapterFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case unwatched = "Unwatched"
        case needsQBank = "Needs QBank"
        case hasCards = "Has Cards"
        case dueRevision = "Due Revision"

        var id: String { rawValue }
    }

    private var dueRevisionIDs: Set<String> {
        Set(model.dueRevisions.map(\.chapterID))
    }

    private var subject: PlanSubject? {
        model.state.syllabus.subjects.first { $0.id == subjectID }
    }

    private func filteredChapters(in system: PlanSystem) -> [PlanChapter] {
        system.chapters.filter { chapter in
            let p = model.progress(chapter.id)
            switch filter {
            case .all: return true
            case .unwatched: return p.video == nil
            case .needsQBank: return p.qbank == nil
            case .hasCards: return model.hasCards(chapter) ?? (!chapter.allTags.isEmpty)
            case .dueRevision: return dueRevisionIDs.contains(chapter.id)
            }
        }
    }

    var body: some View {
        Group {
            if let subject {
                ScrollViewReader { proxy in
                    List {
                        Section {
                            summary(subject)
                        }

                        if let map = BodyMap(subject: subject, progress: model.state.progress) {
                            Section {
                                BodyMapCard(map: map) { openChapters(of: $0, with: proxy) }
                                    .padding(.vertical, AmgiSpacing.xs)
                            }
                        }

                        Section {
                            let qbankCount = subject.qbankModules.count
                            Picker("Section", selection: $sectionTab) {
                                Text("Lectures (\(subject.chapters.count))")
                                    .tag(SubjectSectionTab.lectures)
                                Text(qbankCount > 0 ? "QBank (\(qbankCount))" : "QBank")
                                    .tag(SubjectSectionTab.qbank)
                            }
                            .pickerStyle(.segmented)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets())
                        }

                        if sectionTab == .lectures {
                            lecturesSections(subject)
                        } else {
                            qbankSections(subject)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .navigationTitle(subject.name)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Menu {
                                Button {
                                    showSyllabusEditor = true
                                } label: {
                                    Label("Edit / Fix Lecture List", systemImage: "slider.horizontal.3")
                                }
                                Button {
                                    showQBankEditor = true
                                } label: {
                                    Label("Edit / Fix QBank List", systemImage: "list.bullet.clipboard")
                                }
                                Button {
                                    showImportQBank = true
                                } label: {
                                    Label("Import QBank List Recording", systemImage: "record.circle")
                                }
                                Button {
                                    showImportSchema = true
                                } label: {
                                    Label("Import QBank Schema Topics", systemImage: "list.bullet.indent")
                                }
                                Button {
                                    showImportDurations = true
                                } label: {
                                    Label("Import Video Lengths", systemImage: "film.stack")
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                        }
                    }
                    .task(id: subject.id) {
                        await model.loadCardCounts(for: subject, prioritizedSystemIDs: expanded)
                    }
                    .onChange(of: expanded) { _, newExpanded in
                        Task { await model.loadCardCounts(for: subject, prioritizedSystemIDs: newExpanded) }
                    }
                    .onAppear {
                        if let initialSystemID, !didOpenInitialSystem {
                            didOpenInitialSystem = true
                            openChapters(of: initialSystemID, with: proxy)
                        }
                        if expanded.isEmpty,
                           let next = model.nextVideo,
                           let system = subject.systems.first(where: { $0.chapters.contains { $0.id == next.chapterID } }) {
                            expanded.insert(system.id)
                        }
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
        .sheet(item: $loggingQBankModule) { mod in
            NavigationStack {
                LogQBankModuleView(model: model, module: mod)
            }
        }
        .sheet(item: Binding(
            get: { linkingQBankModuleID.map(ModuleRef.init) },
            set: { linkingQBankModuleID = $0?.id }
        )) { ref in
            if let subject,
               let mod = subject.qbankModules.first(where: { $0.id == ref.id }) {
                NavigationStack {
                    LectureLinkPickerView(
                        moduleTitle: mod.title,
                        subject: subject,
                        selection: Binding(
                            get: {
                                self.subject?.qbankModules.first(where: { $0.id == ref.id })?.linkedChapterIDs ?? []
                            },
                            set: { newLinks in
                                guard var copy = self.subject,
                                      let i = copy.qbankModules.firstIndex(where: { $0.id == ref.id }) else { return }
                                copy.qbankModules[i].linkedChapterIDs = newLinks
                                Task { await model.updateSubject(copy) }
                            }
                        )
                    )
                }
            }
        }
        .sheet(isPresented: $showImportDurations) {
            NavigationStack {
                VideoDurationImportView(model: model, initialSubjectID: subjectID)
            }
        }
        .sheet(isPresented: $showImportQBank) {
            NavigationStack {
                QBankIndexImportView(model: model, initialSubjectID: subjectID)
            }
        }
        .sheet(isPresented: $showImportSchema) {
            NavigationStack {
                QBankIndexImportView(model: model, initialSubjectID: subjectID, initialKind: .schemaTopics)
            }
        }
        .sheet(isPresented: $showQBankEditor) {
            NavigationStack {
                SubjectQBankEditorView(model: model, subjectID: subjectID)
            }
        }
        .sheet(isPresented: $showSyllabusEditor) {
            NavigationStack {
                SubjectSyllabusEditorView(model: model, subjectID: subjectID)
            }
        }
        .sheet(isPresented: $showAddQBankModule) {
            NavigationStack {
                AddQBankModuleView(model: model, subjectID: subjectID)
            }
        }
    }

    private struct ChapterRef: Identifiable { let id: String }
    private struct ModuleRef: Identifiable { let id: String }
    private struct QBankModuleGroup: Identifiable {
        let system: String
        let modules: [PlanQBankModule]
        var id: String { system }
    }

    /// Opens a system's chapters and scrolls to them.
    private func openChapters(of systemID: String, with proxy: ScrollViewProxy) {
        sectionTab = .lectures
        filter = .all
        expanded.insert(systemID)
        Task {
            // The list needs a moment to lay the rows out.
            try? await Task.sleep(for: .milliseconds(200))
            withAnimation(AmgiMotion.standard) { proxy.scrollTo(systemID, anchor: .top) }
        }
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(id) },
            set: { open in
                if open { expanded.insert(id) } else { expanded.remove(id) }
            }
        )
    }

    // MARK: - Summary

    private func summary(_ subject: PlanSubject) -> some View {
        let tally = PlanMath.tally(subject.chapters, progress: model.state.progress)
        let qbTally = PlanMath.qbankTally(for: subject, progress: model.state.progress)
        let cards = model.subjectCards[subject.id]
        let workload = model.videoWorkload(for: subject.chapters)

        return VStack(alignment: .leading, spacing: AmgiSpacing.md) {
            HStack(alignment: .top, spacing: AmgiSpacing.md) {
                stat("Videos", "\(tally.videos)", "/\(tally.chapters)", Double(tally.videos) / Double(max(1, tally.chapters)), palette.accent)
                stat("QBanks", "\(qbTally.modulesDone)", "/\(qbTally.modulesTotal)", qbTally.fraction, palette.warning)
                if let cards, cards.total > 0 {
                    stat("Cards seen", "\(cards.seen)", "/\(cards.total)", cards.fraction, palette.cardStateMature)
                }
            }
            if qbTally.usesIndependentModules && qbTally.questionsTotal > 0 {
                Text("QBank coverage: \(qbTally.questionsDone)/\(qbTally.questionsTotal) MCQs across \(qbTally.modulesTotal) module\(qbTally.modulesTotal == 1 ? "" : "s")")
                    .amgiFont(.micro, .monospacedDigits)
                    .foregroundStyle(palette.warning)
            }
            if workload.remainingChapters > 0 {
                Text("Remaining video study: \(hoursLabel(workload.totalAdjustedMinutes)) (\(workload.knownCount) exact · \(workload.estimatedCount) est.)")
                    .amgiFont(.micro, .monospacedDigits)
                    .foregroundStyle(palette.textSecondary)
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

    // MARK: - Lectures Tab

    @ViewBuilder
    private func lecturesSections(_ subject: PlanSubject) -> some View {
        let dupGroups = model.lectureDuplicateCount(for: subject)
        if dupGroups > 0 {
            Section {
                HStack(spacing: AmgiSpacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(dupGroups) duplicate chapter group\(dupGroups == 1 ? "" : "s") found")
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.warning)
                        Text("Merge split entries cleanly without losing durations or flashcards.")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    Button("Fix") {
                        showSyllabusEditor = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.warning)
                    .amgiFont(.captionBold)
                }
                .padding(.vertical, 2)
            }
        }

        Section {
            let visibleFilters = ChapterFilter.allCases.filter {
                !(subject.usesIndependentQBank && $0 == .needsQBank)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AmgiSpacing.xs) {
                    ForEach(visibleFilters) { item in
                        let active = filter == item
                        Button {
                            withAnimation(AmgiMotion.quick) {
                                filter = item
                                if item != .all {
                                    expanded.formUnion(subject.systems.map(\.id))
                                }
                            }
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

        let linkedByChapter: [String: [PlanQBankModule]] = {
            var map: [String: [PlanQBankModule]] = [:]
            for mod in subject.qbankModules {
                for cid in mod.linkedChapterIDs {
                    map[cid, default: []].append(mod)
                }
            }
            return map
        }()

        ForEach(subject.systems) { system in
            let rows = filteredChapters(in: system)
            if !rows.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: binding(for: system.id)) {
                        ForEach(rows) { chapter in
                            chapterRow(chapter, in: subject, linkedModules: linkedByChapter[chapter.id] ?? [])
                        }
                    } label: {
                        systemLabel(system, in: subject)
                    }
                    .id(system.id)
                }
            }
        }
    }

    // MARK: - QBank Tab

    @ViewBuilder
    private func qbankSections(_ subject: PlanSubject) -> some View {
        if subject.qbankModules.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                    Text("No QBank modules recorded yet")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Text("QBank topics don't always match lectures 1:1. Upload a screen recording of Marrow's QBank list for \(subject.name) to track exact module titles, MCQ counts, and system progress.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                    HStack(spacing: AmgiSpacing.sm) {
                        Button {
                            showImportQBank = true
                        } label: {
                            Label("Import Recording", systemImage: "record.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)

                        Button {
                            showAddQBankModule = true
                        } label: {
                            Label("Add", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, AmgiSpacing.xs)
            }
        } else {
            let health = model.qbankHealth(for: subject)
            let dupModules = health.duplicates
            let noisyModules = health.noisy
            if dupModules > 0 || noisyModules > 0 {
                Section {
                    HStack(spacing: AmgiSpacing.sm) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("QBank list needs cleanup")
                                .amgiFont(.captionBold)
                                .foregroundStyle(palette.warning)
                            Text("\(dupModules) duplicate group\(dupModules == 1 ? "" : "s") · \(noisyModules) noisy OCR row\(noisyModules == 1 ? "" : "s")")
                                .amgiFont(.micro)
                                .foregroundStyle(palette.textSecondary)
                        }
                        Spacer()
                        Button("Fix") {
                            showQBankEditor = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.warning)
                        .amgiFont(.captionBold)
                    }
                    .padding(.vertical, 2)
                }
            }

            let systemNameByID = Dictionary(uniqueKeysWithValues: subject.systems.map { ($0.id, $0.name) })
            let grouped = groupedQBankModules(subject.qbankModules)
            ForEach(grouped) { group in
                Section {
                    ForEach(group.modules) { mod in
                        qbankRow(mod, in: subject, systemNameByID: systemNameByID)
                    }
                } header: {
                    Text(group.system)
                }
            }

            Section {
                Button {
                    showQBankEditor = true
                } label: {
                    Label("Edit / Fix QBank List & Map Systems", systemImage: "slider.horizontal.3")
                }
                Button {
                    showImportSchema = true
                } label: {
                    Label("Import Marrow Schema Topics", systemImage: "list.bullet.indent")
                }
                Button {
                    showImportQBank = true
                } label: {
                    Label("Import QBank Recording / Screenshots", systemImage: "record.circle")
                }
                Button {
                    showAddQBankModule = true
                } label: {
                    Label("Add QBank Module Manually", systemImage: "plus.circle")
                }
            }
        }
    }

    private func groupedQBankModules(_ modules: [PlanQBankModule]) -> [QBankModuleGroup] {
        var order: [String] = []
        var bySys: [String: [PlanQBankModule]] = [:]
        for mod in modules {
            let sys = mod.systemName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = (sys?.isEmpty == false) ? sys! : "Modules"
            if bySys[key] == nil {
                order.append(key)
                bySys[key] = []
            }
            bySys[key]?.append(mod)
        }
        return order.map { QBankModuleGroup(system: $0, modules: bySys[$0] ?? []) }
    }

    private func qbankRow(
        _ mod: PlanQBankModule,
        in subject: PlanSubject,
        systemNameByID: [String: String]
    ) -> some View {
        let mp = model.qbankProgress(mod.id)
        let isDone = model.isQBankModuleDone(mod)
        let mappedSysName = subject.resolvedSystemID(for: mod).flatMap { systemNameByID[$0] }

        return HStack(spacing: AmgiSpacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: AmgiSpacing.xs) {
                    if let num = mod.number {
                        Text(String(format: "%02d", num))
                            .amgiFont(.captionBold, .monospacedDigits)
                            .foregroundStyle(palette.accent)
                    }
                    Text(mod.title)
                        .amgiFont(.body)
                        .foregroundStyle(palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: AmgiSpacing.sm) {
                    if mod.questionCount > 0 {
                        Text("\(mod.questionCount) MCQs")
                            .foregroundStyle(palette.textSecondary)
                    }
                    if let res = mp.result {
                        Text("\(res.correct)/\(res.total) (\(Int((res.fraction * 100).rounded()))%)")
                            .foregroundStyle(res.fraction >= 0.6 ? palette.positive : palette.danger)
                    } else if isDone {
                        Text("Completed").foregroundStyle(palette.positive)
                    }
                    if let mappedSysName,
                       SyllabusBuilder.normalise(mappedSysName) != SyllabusBuilder.normalise(mod.systemName ?? "") {
                        Text("→ \(mappedSysName)")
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
            Spacer(minLength: AmgiSpacing.xs)
            PlanCheckButton(isOn: isDone, label: "QBank done: \(mod.title)", tint: palette.warning, rewardKey: RewardKey.module(mod.id)) {
                if isDone {
                    Task { await model.setQBankModule(mod, done: false, result: nil) }
                } else {
                    loggingQBankModule = mod
                }
            }
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleteQBankModule(mod.id, in: subject)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                linkingQBankModuleID = mod.id
            } label: {
                Label("Link Lectures", systemImage: "link")
            }
            .tint(palette.info)
        }
        .swipeActions(edge: .leading) {
            Button {
                loggingQBankModule = mod
            } label: {
                Label("Log Score", systemImage: "list.bullet.clipboard")
            }
            .tint(palette.warning)

            if let onStudyDeck, !mod.schemaTopics.isEmpty || !mod.linkedChapterIDs.isEmpty {
                Button {
                    Task {
                        if let deck = await model.qbankSchemaDeck(for: mod, in: subject) {
                            onStudyDeck(deck)
                        }
                    }
                } label: {
                    Label("Study Cards", systemImage: "rectangle.stack")
                }
                .tint(palette.cardStateMature)
            }
        }
    }

    private func deleteQBankModule(_ id: String, in subject: PlanSubject) {
        var copy = subject
        copy.qbankModules.removeAll { $0.id == id }
        Task { await model.updateSubject(copy) }
    }

    // MARK: - Lecture Rows

    private func systemLabel(_ system: PlanSystem, in subject: PlanSubject) -> some View {
        let tally = PlanMath.tally(system.chapters, progress: model.state.progress)
        let sysWorkload = model.videoWorkload(for: system.chapters)
        let doneCount = subject.usesIndependentQBank ? tally.videos : tally.complete
        let barFraction = subject.usesIndependentQBank
            ? (tally.chapters > 0 ? Double(tally.videos) / Double(tally.chapters) : 0)
            : tally.fraction
        let complete = tally.chapters > 0 && doneCount == tally.chapters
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
                    Text("\(doneCount)/\(tally.chapters)" + (sysWorkload.totalAdjustedMinutes > 0 ? " · \(hoursLabel(sysWorkload.totalAdjustedMinutes))" : ""))
                        .amgiFont(.caption, .monospacedDigits)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            PlanBar(value: barFraction, color: complete ? palette.positive : palette.accent, height: 5)
        }
        .padding(.vertical, AmgiSpacing.xs)
    }

    private func hoursLabel(_ minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        if h == 0 { return "\(m)m" }
        if m == 0 { return "\(h)h" }
        return "\(h)h \(m)m"
    }

    /// The only chapter left in its system.
    private func isLastChapter(_ chapter: PlanChapter, in subject: PlanSubject) -> Bool {
        let progress = model.state.progress
        guard RewardCenter.shared.settings.isOn,
              !RewardMath.isChapterDone(chapter.id, in: subject, progress: progress),
              let system = subject.systems.first(where: { $0.chapters.contains { $0.id == chapter.id } })
        else { return false }
        return RewardMath.lastChapterID(of: system, in: subject, progress: progress) == chapter.id
    }

    private func chapterRow(
        _ chapter: PlanChapter,
        in subject: PlanSubject,
        linkedModules: [PlanQBankModule]
    ) -> some View {
        let p = model.progress(chapter.id)
        let cards = model.chapterCards[chapter.id]
        let hideChapterQBank = subject.usesIndependentQBank
        let isLast = isLastChapter(chapter, in: subject)

        return HStack(spacing: AmgiSpacing.xs) {
            VStack(alignment: .leading, spacing: 2) {
                Text(chapter.name)
                    .amgiFont(.body)
                    .foregroundStyle(palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: AmgiSpacing.sm) {
                    if isLast { LastOneLabel(color: palette.positive) }
                    if let videoMins = model.rawVideoMinutes(for: chapter.id) {
                        Label("\(videoMins)m", systemImage: "film")
                            .foregroundStyle(palette.textSecondary)
                    }
                    if !hideChapterQBank {
                        if let result = p.qbankResult {
                            Text("QBank \(result.correct)/\(result.total)")
                                .foregroundStyle(result.fraction >= 0.6 ? palette.positive : palette.danger)
                        } else if p.qbank != nil {
                            Text("QBank done").foregroundStyle(palette.positive)
                        }
                    }
                    if let firstLinked = linkedModules.first {
                        Text("Q: \(firstLinked.title)")
                            .foregroundStyle(palette.warning)
                            .lineLimit(1)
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
                PlanCheckButton(isOn: p.video != nil, label: "Video watched: \(chapter.name)", tint: palette.accent, rewardKey: RewardKey.chapter(chapter.id, .video)) {
                    Task { await model.toggle(.video, chapterID: chapter.id) }
                }
                Text("Video").amgiFont(.micro).foregroundStyle(palette.textTertiary)
            }
            if !hideChapterQBank {
                VStack(spacing: 0) {
                    PlanCheckButton(isOn: p.qbank != nil, label: "QBank done: \(chapter.name)", tint: palette.warning, rewardKey: RewardKey.chapter(chapter.id, .qbank)) {
                        if p.qbank != nil {
                            Task { await model.set(.qbank, chapterID: chapter.id, done: false, result: nil) }
                        } else {
                            qbankChapter = chapter.id
                        }
                    }
                    Text("QBank").amgiFont(.micro).foregroundStyle(palette.textTertiary)
                }
            }
        }
        .padding(.vertical, 2)
        .modifier(LastOneGlow(isLast: isLast, color: palette.positive))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task { await model.toggle(.video, chapterID: chapter.id) }
            } label: {
                Label(p.video == nil ? "Watched" : "Unwatch", systemImage: p.video == nil ? "checkmark" : "arrow.uturn.backward")
            }
            .tint(palette.accent)
        }
        .swipeActions(edge: .trailing) {
            if !hideChapterQBank {
                Button {
                    qbankChapter = chapter.id
                } label: {
                    Label("Log QBank", systemImage: "list.bullet.clipboard")
                }
                .tint(palette.warning)
            }
            Button {
                showSyllabusEditor = true
            } label: {
                Label("Edit Topic / Tags", systemImage: "slider.horizontal.3")
            }
            .tint(palette.info)
        }
    }
}

private struct LogQBankModuleView: View {
    let model: PlanModel
    let module: PlanQBankModule

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var correctText = ""
    @State private var totalText: String

    init(model: PlanModel, module: PlanQBankModule) {
        self.model = model
        self.module = module
        _totalText = State(initialValue: module.questionCount > 0 ? "\(module.questionCount)" : "")
    }

    var body: some View {
        Form {
            Section {
                Text(module.title)
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)
                if module.questionCount > 0 {
                    Text("\(module.questionCount) MCQs")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            Section("Score (optional)") {
                HStack {
                    TextField("Correct", text: $correctText).keyboardType(.numberPad)
                    Text("/").foregroundStyle(palette.textSecondary)
                    TextField("Total", text: $totalText).keyboardType(.numberPad)
                }
            }
            Section {
                Button {
                    save(withScore: true)
                } label: {
                    Text("Save Score & Mark Done")
                        .frame(maxWidth: .infinity)
                }
                .disabled(parsedResult == nil)
                .buttonStyle(.borderedProminent)
                .tint(palette.warning)

                Button("Mark Done Without Score") {
                    save(withScore: false)
                }
            }
        }
        .navigationTitle("Log QBank Module")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
    }

    private var parsedResult: QBankResult? {
        guard let c = Int(correctText.trimmingCharacters(in: .whitespaces)),
              let t = Int(totalText.trimmingCharacters(in: .whitespaces)),
              t > 0, c >= 0, c <= t else { return nil }
        return QBankResult(correct: c, total: t)
    }

    private func save(withScore: Bool) {
        let result = withScore ? parsedResult : nil
        Task {
            await model.setQBankModule(module, done: true, result: result)
        }
        dismiss()
    }
}

private struct AddQBankModuleView: View {
    let model: PlanModel
    let subjectID: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var title = ""
    @State private var systemName = ""
    @State private var questionCount = 25

    private var cleanTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            Section {
                TextField("Module title", text: $title)
                    .amgiFont(.body)
                TextField("System / section (optional)", text: $systemName)
                    .amgiFont(.body)
                Stepper(
                    "\(questionCount) MCQs",
                    value: $questionCount,
                    in: 1...500,
                    step: 1
                )
                .amgiFont(.bodyEmphasis, .monospacedDigits)
            } header: {
                Text("Module Details")
            } footer: {
                Text("Independent QBank modules appear under the QBank tab and can link to any lectures afterward.")
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .navigationTitle("Add QBank Module")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") { addModule() }
                    .disabled(cleanTitle.isEmpty)
            }
        }
    }

    private func addModule() {
        guard let subject = model.state.syllabus.subjects.first(where: { $0.id == subjectID }),
              !cleanTitle.isEmpty else { return }
        var copy = subject
        let nextNum = (copy.qbankModules.compactMap(\.number).max() ?? copy.qbankModules.count) + 1
        let sys = systemName.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.qbankModules.append(
            PlanQBankModule(
                number: nextNum,
                title: cleanTitle,
                systemName: sys.isEmpty ? nil : sys,
                questionCount: questionCount
            )
        )
        Task { await model.updateSubject(copy) }
        dismiss()
    }
}
