//
//  RootView.swift
//  RootFeature
//
//  Created by Vladimir Gusev on 29.08.2026.
//

public import SwiftUI
import AppCore
import AppShared
import Combine
import Theme
import AnkiKit
import Dependencies
import Foundation
import PlanFeature
import ReaderFeature
import ReviewFeature
import Sharing
import SyncFeature
import SettingsFeature
#if canImport(UIKit)
import UIKit
#endif

/// The app's whole view composition. The host target supplies only `@main`.
///
/// Owns the routing between onboarding, the tab bar, and the startup-error
/// screen; the cross-cutting flows above the tabs (sync, deck import, the
/// review cover); and the root chrome (`.themedRoot()`, the app font, the
/// profile re-id, the deep link, the scene-phase widget refresh).
public struct RootView: View {
    public init() {}

    @Shared(.onboardingCompleted) private var onboardingCompleted
    @Environment(\.scenePhase) private var scenePhase
    @Shared(.appStorage(AppearancePreferences.Keys.appFont))
    private var appFontRaw: String = AppFont.editorial.rawValue

    @Dependency(\.collectionStore) private var store
    @Bindable private var accountStore = AccountStore.shared

    @State private var pendingReviewDeckId: DeckID?
    @State private var showImport = false
    @State private var refreshID = UUID()
    @State private var lastLoad = Date()

    @Shared(.appStorage(ReaderPreferences.Keys.showTab))
    private var showReaderTab: Bool = false
    @State private var selectedTab: MainTab = .plan

    public var body: some View {
        routed
            // Rebuild the entire view tree when the active profile changes —
            // every screen holds state derived from the previously open
            // collection. `.id(_:)` sets identity for `routed` and its
            // subtree only; it does not touch state held on `RootView`
            // itself, so `pendingReviewDeckId` needs the explicit clear
            // below.
            .id(accountStore.selectedID)
            .onChange(of: accountStore.selectedID) {
                pendingReviewDeckId = nil
            }
            // `initial: true` so a cold launch syncs too; it does not
            // always deliver a change from `.inactive` to `.active`.
            .onChange(of: scenePhase, initial: true) { oldPhase, newPhase in
                if newPhase == .background {
                    // Push what changed here (a started timer, a moved task)
                    // while iOS still gives a few seconds of runtime.
                    AutoSync.runInBackground()
                    Task { await LiveSync.shared.stop() }
                }
                if newPhase == .active {
                    LiveSync.shared.start()
                    Task {
                        let applied = await PlanRepository.applyPendingMarks()
                        await PlanModel.shared.refreshOnForeground(forceWidgetUpdate: applied)
                        if applied { refreshID = UUID() }
                        // The timer may have changed on the Live Activity or
                        // the other device.
                        await FocusModel.shared.load()
                        // Anything ticked on a widget or the Lock Screen meanwhile.
                        await RewardCenter.shared.presentPending()
                    }
                    // The engine does one job at a time. Let the first screen
                    // load before the widget refresh and the sync queue up
                    // behind it. Syncing on every return (at most every 30 s)
                    // is what brings a timer or task from the other device.
                    // The sync starts after ~1 s; the widget refresh no longer
                    // delays it.
                    AutoSync.requestQuick(after: .seconds(1), minimumInterval: .seconds(5))
                    Task {
                        try? await Task.sleep(for: .seconds(3))
                        await writeWidgetSnapshot()
                    }
                }
                // A suspended app can resume past the scheduler's day
                // rollover; due counts and today's stats would otherwise
                // stay frozen until the next mutation (#64).
                if oldPhase == .background, newPhase != .background {
                    refreshIfDayRolledOver()
                }
            }
            // While the app is open, look for changes from the other device
            // every 30 s so a timer started there shows up here by itself.
            // Live sync brings them at once, so it isn't needed then.
            // The loop ends with the view or when the app leaves the
            // foreground.
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    guard !Task.isCancelled else { return }
                    guard !LiveSync.shared.isConnected else { continue }
                    AutoSync.requestQuick(after: .zero, minimumInterval: .seconds(20))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AutoSync.didPullChanges)) { _ in
                store.invalidateAll()
                refreshID = UUID()
            }
            .onChange(of: FocusModel.shared.calendarRequest) { _, request in
                if request != nil { selectedTab = .calendar }
            }
            .onReceive(NotificationCenter.default.publisher(for: PlanNotifications.didOpenPlanPrompt)) { _ in
                selectedTab = .plan
            }
            .onOpenURL { url in
                if let action = FocusLink.parse(url) {
                    selectedTab = .calendar
                    Task {
                        switch action {
                        case .open: FocusModel.shared.showSheet = true
                        case .finish: await FocusModel.shared.finish()
                        case .marrowClosed: await FocusModel.shared.marrowClosedInApp()
                        case .logScore: await FocusModel.shared.logScoreFromLink()
                        }
                    }
                    return
                }
                if url.scheme == PlanLink.scheme, url.host == PlanLink.host {
                    selectedTab = url.path == "/calendar" ? .calendar : .plan
                    if let mark = PlanLink.parseMark(url) {
                        Task {
                            try? await PlanRepository.mark(chapterID: mark.chapterID, kind: mark.kind)
                            refreshID = UUID()
                        }
                    }
                    return
                }
                guard url.scheme == "amgi",
                      url.host == "review",
                      let deckIdStr = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                          .queryItems?.first(where: { $0.name == "deckId" })?.value,
                      let deckId = Int64(deckIdStr)
                else { return }
                pendingReviewDeckId = DeckID(deckId)
            }
            .themedRoot()
            .environment(\.appFont, AppFont(rawValue: appFontRaw) ?? .editorial)
            .onAppear { applyNavigationBarFont(AppFont(rawValue: appFontRaw) ?? .editorial) }
            .onChange(of: appFontRaw) { _, raw in
                applyNavigationBarFont(AppFont(rawValue: raw) ?? .editorial)
            }
    }

    private func applyNavigationBarFont(_ font: AppFont) {
        #if canImport(UIKit)
        let usesSerif = (font == .editorial || font == .serif)
        let appearance = UINavigationBar.appearance()
        if usesSerif {
            let largeBase = UIFont.preferredFont(forTextStyle: .largeTitle)
            let inlineBase = UIFont.preferredFont(forTextStyle: .headline)
            let largeDesc = largeBase.fontDescriptor.withDesign(.serif)?.withSymbolicTraits(.traitBold)
                ?? largeBase.fontDescriptor
            let inlineDesc = inlineBase.fontDescriptor.withDesign(.serif)?.withSymbolicTraits(.traitBold)
                ?? inlineBase.fontDescriptor
            appearance.largeTitleTextAttributes = [.font: UIFont(descriptor: largeDesc, size: largeBase.pointSize)]
            appearance.titleTextAttributes = [.font: UIFont(descriptor: inlineDesc, size: inlineBase.pointSize)]
        } else {
            appearance.largeTitleTextAttributes = [:]
            appearance.titleTextAttributes = [:]
        }
        #endif
    }

    @ViewBuilder
    private var routed: some View {
        if let startupError = AmgiRoot.startupError {
            StartupErrorView(message: startupError)
        } else if onboardingCompleted {
            main
        } else {
            OnboardingView()
        }
    }

    private func refreshIfDayRolledOver() {
        let now = Date()
        guard AnkiDay.shouldRefreshOnResume(
            lastLoad: lastLoad, now: now,
            rolloverHour: WidgetSnapshotStore.read(deckId: 0)?.forecast?.rolloverHour
        ) else { return }
        lastLoad = now
        store.invalidateAll()
        refreshID = UUID()
    }

    private var main: some View {
        MainTabView(
            refreshID: refreshID,
            showReaderTab: showReaderTab,
            onImport: { showImport = true },
            onSelectStudyDeck: { pendingReviewDeckId = $0 },
            selection: $selectedTab
        )
        .focusFlows(onStudyDeck: { pendingReviewDeckId = $0 })
        .breakAlarmFlow(onOpenLibraryReview: {
            selectedTab = .library
            NotificationCenter.default.post(name: PlanNotifications.didTriggerTodaysReview, object: nil)
        })
        .alert(
            "Couldn't switch profile",
            isPresented: $accountStore.hasSwitchFailure
        ) {
            Button("OK", role: .cancel) { accountStore.switchFailure = nil }
        } message: {
            Text(accountStore.switchFailure ?? "")
        }
        // still drives the tabs not yet on CollectionStore
        .syncFlow { refreshID = UUID() }
        .deckImport(isPresented: $showImport) {
            store.invalidateAll()
            refreshID = UUID()
        }
        .fullScreenCover(item: $pendingReviewDeckId) { deckId in
            ReviewView(deckId: deckId) {
                pendingReviewDeckId = nil
                store.invalidateAll()
                refreshID = UUID()
            }
        }
        .environment(\.lookupPopup, ReaderLookupPopup())
        .environment(\.dictionarySettings, ReaderDictionarySettings())
    }
}
