//
//  StatsHubView.swift
//  RootFeature
//
//  The Stats tab: plan stats (Overview, Syllabus, QBank) next to the
//  existing flashcard dashboard, switched with a segmented control.
//

import AnkiKit
import PlanFeature
import StatsFeature
import SwiftUI

struct StatsHubView: View {
    let refreshID: UUID
    let onStudyDeck: (DeckID) -> Void

    @AppStorage("vitals.stats.section") private var sectionRaw = "Overview"

    private enum Section: String, CaseIterable, Identifiable {
        case overview = "Overview", syllabus = "Syllabus", qbank = "QBank", cards = "Cards"
        var id: String { rawValue }
    }

    private var section: Section { Section(rawValue: sectionRaw) ?? .overview }

    var body: some View {
        Group {
            switch section {
            case .overview: PlanStatsView(section: .overview, refreshID: refreshID, onStudyDeck: onStudyDeck)
            case .syllabus: PlanStatsView(section: .syllabus, refreshID: refreshID, onStudyDeck: onStudyDeck)
            case .qbank: PlanStatsView(section: .qbank, refreshID: refreshID, onStudyDeck: onStudyDeck)
            case .cards: StatsDashboardView(refreshID: refreshID)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("Section", selection: $sectionRaw) {
                ForEach(Section.allCases) { Text($0.rawValue).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .navigationTitle("Stats")
    }
}
