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
        var planSection: PlanStatsSection? {
            switch self {
            case .overview: .overview
            case .syllabus: .syllabus
            case .qbank: .qbank
            case .cards: nil
            }
        }
    }

    private var section: Section { Section(rawValue: sectionRaw) ?? .overview }

    var body: some View {
        Group {
            if let planSection = section.planSection {
                PlanStatsView(section: planSection, refreshID: refreshID, onStudyDeck: onStudyDeck)
            } else {
                StatsDashboardView(refreshID: refreshID)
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
