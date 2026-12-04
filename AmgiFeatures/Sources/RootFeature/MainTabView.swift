//
//  MainTabView.swift
//  RootFeature
//
//  Created by Vladimir Gusev on 27.03.2026.
//

import AppCore
import AnkiKit
import DecksFeature
import PlanFeature
import ReaderFeature
import SettingsFeature
import SwiftUI
import SyncFeature

/// Root tab bar. Pure layout: each tab wraps a feature view in a
/// `NavigationStack`. `refreshID` (bumped by the host after sync / import /
/// review) now only drives the tabs not yet on `CollectionStore` — Library
/// and Study reload via the store's generation instead. All side effects are
/// forwarded to the host via closures or `\.startSync` so this view owns no
/// I/O or sync state.
///
/// `refreshID` is *handed to* the two tabs that reload from it, not applied as
/// an `.id()`. As an `.id()` it discarded each tab's whole subtree — scroll
/// position, search text, selected deck, pushed navigation — to trigger a
/// reload their own `.task` already performs. Settings took the teardown and
/// got nothing for it: its root has no data load at all.
struct MainTabView: View {
    let refreshID: UUID
    let showReaderTab: Bool
    let onImport: () -> Void
    let onSelectStudyDeck: (DeckID) -> Void

    @Environment(\.startSync) private var startSync

    @Binding var selection: MainTab

    var body: some View {
        TabView(selection: $selection) {
            // 1. Library
            Tab("Library", systemImage: "rectangle.stack", value: MainTab.library) {
                NavigationStack {
                    DeckListView(
                        onSwitchProfile: { await switchProfile(to: $0) },
                        onSync: { startSync() },
                        onImport: onImport
                    )
                }
                .focusMiniBar()
            }
            // 2. Plan: exam countdown, syllabus progress and cards due. It
            //    replaces the Study tab, whose due-cards summary it carries.
            Tab("Plan", systemImage: "calendar.badge.checkmark", value: MainTab.plan) {
                NavigationStack {
                    PlanView(
                        refreshID: refreshID,
                        onStudyDeck: onSelectStudyDeck,
                        onOpenCalendar: { selection = .calendar }
                    )
                }
                .focusMiniBar()
            }
            // 3. Calendar: the day's tasks on a timeline, and where they're added.
            Tab("Calendar", systemImage: "calendar.day.timeline.left", value: MainTab.calendar) {
                NavigationStack {
                    CalendarView(refreshID: refreshID, onStudyDeck: onSelectStudyDeck)
                }
                .focusMiniBar()
            }
            // 3. Reader (off by default; Settings › Reader brings it back).
            if showReaderTab {
                Tab("Read", systemImage: "book", value: MainTab.read) {
                    NavigationStack {
                        ReaderLibraryView(refreshID: refreshID)
                    }
                    .focusMiniBar()
                }
            }
            // 4. Stats
            Tab("Stats", systemImage: "chart.bar", value: MainTab.stats) {
                NavigationStack {
                    StatsHubView(refreshID: refreshID, onStudyDeck: onSelectStudyDeck)
                }
                .focusMiniBar()
            }
            // 5. Settings
            Tab("Settings", systemImage: "gearshape", value: MainTab.settings) {
                NavigationStack {
                    SettingsView(onSwitchProfile: { await switchProfile(to: $0) })
                }
                .focusMiniBar()
            }
        }
        .background {
            Button("Settings") { selection = .settings }
                .keyboardShortcut(",", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

}

/// The tabs, lifted out so RootView can switch tabs from a deep link.
enum MainTab: Hashable {
    case library, plan, calendar, read, stats, settings
}

