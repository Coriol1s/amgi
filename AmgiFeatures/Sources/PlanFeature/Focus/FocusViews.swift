//
//  FocusViews.swift
//  PlanFeature
//
//  The study timer on screen: the full focus sheet (ring, Open Marrow,
//  Pause and Finish & Log), the mini bar that floats above the tab bar on
//  every tab, and the prompts that go with starting and finishing.
//  Coloured by the task's subject tag, with the ECG mark as its icon.
//

package import AnkiKit
import AppCore
import AppShared
package import Foundation
package import SwiftUI
import Theme
import UI
import UIKit

// MARK: - Style

enum FocusStyle {
    static let symbol = "waveform.path.ecg"
    /// Finish & Log: the blue of the design, fixed across themes.
    static let actionBlue = hex("#8AB4F8") ?? Color(red: 0.54, green: 0.71, blue: 0.97)
    /// Text on `actionBlue`.
    static let onActionBlue = hex("#0B1F3A") ?? Color(red: 0.04, green: 0.12, blue: 0.23)
    /// The timer's red when a task has no subject colour.
    static let ecgRed = hex("#FF453A") ?? Color(red: 1, green: 0.27, blue: 0.23)
    /// Calm teal accent for break countdowns.
    static let breakTeal = hex("#2CC8A2") ?? Color(red: 0.17, green: 0.78, blue: 0.64)

    static func hex(_ value: String) -> Color? {
        UIColor(amgiHex: value).map { Color(uiColor: $0) }
    }

    static func color(_ focus: ActiveFocus?) -> Color {
        focus?.colorHex.flatMap(hex) ?? ecgRed
    }

    /// "Medicine • Video"
    static func badge(_ focus: ActiveFocus) -> String {
        [focus.subjectName, focus.kind?.title].compactMap { $0 }.joined(separator: " • ")
    }
}

/// The ECG mark in a tinted circle.
struct FocusGlyph: View {
    let color: Color
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: FocusStyle.symbol)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(Circle().fill(color.opacity(0.22)))
            .accessibilityHidden(true)
    }
}

// MARK: - Focus sheet

enum FocusClockMode: String, CaseIterable {
    case timer
    case countdown

    var title: String {
        switch self {
        case .timer: "Timer"
        case .countdown: "Countdown"
        }
    }
}

package struct FocusSheetView: View {
    let onStudyDeck: (DeckID) -> Void

    package init(onStudyDeck: @escaping (DeckID) -> Void) {
        self.onStudyDeck = onStudyDeck
    }

    @State private var focus = FocusModel.shared
    @State private var isFullscreen = false
    @AppStorage("vitals.focus.clockMode") private var clockModeRaw = FocusClockMode.timer.rawValue
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var clockMode: Binding<FocusClockMode> {
        Binding(
            get: { FocusClockMode(rawValue: clockModeRaw) ?? .timer },
            set: { clockModeRaw = $0.rawValue }
        )
    }

    package var body: some View {
        Group {
            if let active = focus.active {
                content(active)
            } else if let brk = focus.activeBreak {
                breakContent(brk)
            } else {
                ContentUnavailableView("No timer running", systemImage: FocusStyle.symbol, description: Text("Tap ▶ on a task in the Calendar to start one."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background)
        .overlay(alignment: .top) { FocusToastBanner(focus: focus) }
        .fullScreenCover(isPresented: $isFullscreen) {
            FocusFullscreenView(
                clockMode: clockMode,
                onStudyDeck: { deck in
                    isFullscreen = false
                    focus.showSheet = false
                    onStudyDeck(deck)
                }
            )
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            OrientationLock.acquire()
            if verticalSizeClass == .compact, focus.active != nil || focus.activeBreak != nil {
                isFullscreen = true
            }
        }
        .onDisappear { OrientationLock.release() }
        // Turning the phone to landscape opens the big clock. Only the turn
        // does it, so leaving fullscreen in landscape doesn't reopen it.
        .onChange(of: verticalSizeClass) { _, newValue in
            if newValue == .compact, !isFullscreen, focus.active != nil || focus.activeBreak != nil {
                isFullscreen = true
            }
        }
    }

    private func content(_ active: ActiveFocus) -> some View {
        let color = FocusStyle.color(active)
        let mode = clockMode.wrappedValue
        return TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            let stopped = active.isStopped(at: now)
            let elapsed = active.elapsed(at: now)
            let planned = max(1, active.plannedSeconds)
            let displayed = mode == .countdown ? max(0, planned - elapsed) : elapsed
            let progress = mode == .countdown
                ? min(1, max(0, (planned - elapsed) / planned))
                : min(1, max(0, elapsed / planned))

            VStack(spacing: AmgiSpacing.md) {
                HStack(spacing: AmgiSpacing.sm) {
                    FocusSoundButton(tint: color, darkSurface: false)

                    Spacer(minLength: AmgiSpacing.xs)

                    let badge = FocusStyle.badge(active)
                    if !badge.isEmpty {
                        Text(badge)
                            .amgiFont(.captionBold)
                            .foregroundStyle(color)
                            .padding(.horizontal, AmgiSpacing.md)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(color.opacity(0.2)))
                            .lineLimit(1)
                    }

                    Spacer(minLength: AmgiSpacing.xs)

                    Button {
                        isFullscreen = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(palette.surfaceElevated))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fullscreen timer")
                }
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.top, AmgiSpacing.md)

                VStack(spacing: AmgiSpacing.xs) {
                    Text(active.title)
                        .amgiFont(size: 24, weight: .bold, relativeTo: .title2)
                        .foregroundStyle(palette.textPrimary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                    FocusClockModePicker(mode: clockMode, tint: color, darkSurface: false)
                }
                .padding(.horizontal, AmgiSpacing.lg)

                FlipClockTimerCard(
                    displayedSeconds: displayed,
                    progress: progress,
                    isCountdown: mode == .countdown,
                    color: color,
                    isFullscreen: false
                )
                .padding(.horizontal, AmgiSpacing.lg)

                FocusClockSubtitle(active: active, now: now, mode: mode, darkSurface: false)

                if mode == .countdown {
                    HStack(spacing: AmgiSpacing.sm) {
                        extendActivePill(minutes: 5)
                        extendActivePill(minutes: 15)
                    }
                }

                HStack(spacing: AmgiSpacing.md) {
                    if let link = FocusSheetActions.linkTitle(active) {
                        Button {
                            FocusSheetActions.openLink(active, focus: focus, onStudyDeck: onStudyDeck)
                        } label: {
                            Label(link, systemImage: "arrow.up.right")
                                .labelStyle(TrailingIconLabelStyle())
                                .amgiFont(.bodyEmphasis)
                                .foregroundStyle(palette.textPrimary)
                                .padding(.horizontal, AmgiSpacing.lg)
                                .frame(minHeight: 52)
                                .background(Capsule().fill(palette.surfaceElevated))
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        Task { await focus.togglePause() }
                    } label: {
                        Label(stopped ? "Resume" : "Pause", systemImage: stopped ? "play.fill" : "pause.fill")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Capsule().fill(palette.surfaceElevated))
                    }
                    .buttonStyle(.plain)
                    Button {
                        Task { await focus.finish() }
                    } label: {
                        Label("Finish & Log", systemImage: "checkmark.circle")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(FocusStyle.onActionBlue)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Capsule().fill(FocusStyle.actionBlue))
                    }
                    .buttonStyle(.plain)
                    .contextMenu { Button("Stop, log only", systemImage: "stop.circle") { Task { await focus.finishLogOnly() } } }
                }
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.bottom, AmgiSpacing.md)
            }
            .onChange(of: Int(now.timeIntervalSinceReferenceDate)) { _, _ in
                focus.checkCountdownChime(now: now)
            }
        }
    }

    private func extendActivePill(minutes: Int) -> some View {
        Button {
            Task { await focus.extendActive(minutes: minutes) }
        } label: {
            Text("+\(minutes)m")
                .amgiFont(.captionBold, .monospacedDigits)
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, AmgiSpacing.md)
                .frame(minHeight: 34)
                .background(Capsule().fill(palette.surfaceElevated))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Extend countdown by \(minutes) minutes")
    }

    private func breakContent(_ brk: FocusBreak) -> some View {
        let color = FocusStyle.breakTeal
        return TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            VStack(spacing: AmgiSpacing.md) {
                HStack(spacing: AmgiSpacing.sm) {
                    FocusSoundButton(tint: color, darkSurface: false)

                    Spacer()

                    Text("Break")
                        .amgiFont(.captionBold)
                        .foregroundStyle(color)
                        .padding(.horizontal, AmgiSpacing.md)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(color.opacity(0.2)))

                    Spacer()

                    Button {
                        isFullscreen = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(palette.surfaceElevated))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fullscreen break")
                }
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.top, AmgiSpacing.md)

                if let after = brk.afterTitle {
                    Text("After \(after)")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }

                FlipClockTimerCard(
                    displayedSeconds: brk.remaining(at: now),
                    progress: brk.fraction(at: now),
                    isCountdown: true,
                    color: color,
                    isFullscreen: false
                )
                .padding(.horizontal, AmgiSpacing.lg)

                FocusBreakSubtitle(brk: brk, darkSurface: false)

                HStack(spacing: AmgiSpacing.sm) {
                    Button {
                        focus.toggleBreakPause()
                    } label: {
                        Label(brk.isPaused ? "Resume" : "Pause", systemImage: brk.isPaused ? "play.fill" : "pause.fill")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Capsule().fill(palette.surfaceElevated))
                    }
                    .buttonStyle(.plain)

                    Button {
                        focus.extendBreak(minutes: 5)
                    } label: {
                        Text("+5m")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                            .padding(.horizontal, AmgiSpacing.md)
                            .frame(minHeight: 52)
                            .background(Capsule().fill(palette.surfaceElevated))
                    }
                    .buttonStyle(.plain)

                    Button {
                        focus.extendBreak(minutes: 15)
                    } label: {
                        Text("+15m")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                            .padding(.horizontal, AmgiSpacing.md)
                            .frame(minHeight: 52)
                            .background(Capsule().fill(palette.surfaceElevated))
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await focus.endBreak(reopenNextUp: true) }
                    } label: {
                        Label("End Break", systemImage: "arrow.right.circle")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(FocusStyle.onActionBlue)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Capsule().fill(FocusStyle.actionBlue))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.bottom, AmgiSpacing.md)
            }
            .onChange(of: Int(now.timeIntervalSinceReferenceDate)) { _, _ in
                focus.checkCountdownChime(now: now)
            }
        }
    }
}

private enum FocusSheetActions {
    static func linkTitle(_ active: ActiveFocus) -> String? {
        switch active.kind {
        case .video, .qbank: "Open Marrow"
        case .flashcards: "Open Flashcards"
        default: nil
        }
    }

    @MainActor
    static func openLink(_ active: ActiveFocus, focus: FocusModel, onStudyDeck: @escaping (DeckID) -> Void) {
        if active.kind == .flashcards {
            Task {
                if let deck = await focus.flashcardDeck() {
                    focus.showSheet = false
                    onStudyDeck(deck)
                }
            }
        } else {
            if active.kind == .video {
                FocusAudioPlayer.shared.pauseForVideo()
            }
            FocusMarrow.open()
        }
    }
}

// MARK: - Fullscreen flip clock

private struct FocusFullscreenView: View {
    @Binding var clockMode: FocusClockMode
    let onStudyDeck: (DeckID) -> Void

    @State private var focus = FocusModel.shared
    @State private var chromeVisible = true
    @State private var chromeResetID = UUID()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Landscape on a phone leaves little height, so the rows sit closer.
    private var rowSpacing: CGFloat {
        verticalSizeClass == .compact ? AmgiSpacing.xs : AmgiSpacing.md
    }

    /// In landscape the rows float over the clock, so they sit on a soft dark
    /// fade to stay readable over the digits.
    @ViewBuilder
    private func scrim(top: Bool) -> some View {
        if verticalSizeClass == .compact {
            LinearGradient(
                colors: [Color.black.opacity(0.8), Color.black.opacity(0)],
                startPoint: top ? .top : .bottom,
                endPoint: top ? .bottom : .top
            )
        } else {
            Color.clear
        }
    }

    private var isPausedNow: Bool {
        let now = Date()
        if let active = focus.active { return active.isStopped(at: now) }
        if let brk = focus.activeBreak { return brk.isPaused }
        return true
    }

    private func revealChrome() {
        withAnimation(AmgiMotion.quick) { chromeVisible = true }
        chromeResetID = UUID()
    }

    var body: some View {
        ZStack {
            Color(white: 0.01).ignoresSafeArea()
            if let active = focus.active {
                activeFullscreen(active)
            } else if let brk = focus.activeBreak {
                breakFullscreen(brk)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { revealChrome() }
        .overlay(alignment: .top) { FocusToastBanner(focus: focus) }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .task(id: chromeResetID) {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            if !isPausedNow {
                withAnimation(AmgiMotion.standard) { chromeVisible = false }
            }
        }
        .onChange(of: focus.active == nil && focus.activeBreak == nil) { _, ended in
            if ended { dismiss() }
        }
        .onAppear {
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
            OrientationLock.acquire()
            revealChrome()
        }
        .onDisappear {
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = false
            #endif
            OrientationLock.release()
        }
    }

    private func activeFullscreen(_ active: ActiveFocus) -> some View {
        let color = FocusStyle.color(active)
        return TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            let stopped = active.isStopped(at: now)
            let elapsed = active.elapsed(at: now)
            let planned = max(1, active.plannedSeconds)
            let displayed = clockMode == .countdown ? max(0, planned - elapsed) : elapsed
            let progress = clockMode == .countdown
                ? min(1, max(0, (planned - elapsed) / planned))
                : min(1, max(0, elapsed / planned))

            FocusFullscreenLayout(overlaysClock: verticalSizeClass == .compact, spacing: rowSpacing) {
                HStack(spacing: AmgiSpacing.sm) {
                    FocusClockModePicker(mode: $clockMode, tint: color, darkSurface: true)
                    FocusSoundButton(tint: color, darkSurface: true)

                    Spacer(minLength: AmgiSpacing.xs)

                    if let link = FocusSheetActions.linkTitle(active) {
                        Button {
                            revealChrome()
                            FocusSheetActions.openLink(active, focus: focus, onStudyDeck: onStudyDeck)
                        } label: {
                            Label(link, systemImage: "arrow.up.right")
                                .labelStyle(TrailingIconLabelStyle())
                                .amgiFont(.captionBold)
                                .foregroundStyle(Color(white: 0.94))
                                .padding(.horizontal, AmgiSpacing.lg)
                                .frame(height: 38)
                                .background(Capsule().fill(color.opacity(0.26)))
                                .overlay(Capsule().stroke(color.opacity(0.55), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer(minLength: AmgiSpacing.xs)

                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color(white: 0.78))
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color(white: 0.14)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Exit fullscreen")
                }
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.top, AmgiSpacing.sm)
                .background(scrim(top: true))
                .opacity(chromeVisible ? 1 : 0)
                .allowsHitTesting(chromeVisible)

                FlipClockTimerCard(
                    displayedSeconds: displayed,
                    progress: progress,
                    isCountdown: clockMode == .countdown,
                    color: color,
                    isFullscreen: true,
                    fillsSpace: verticalSizeClass == .compact
                )
                .padding(.horizontal, verticalSizeClass == .compact ? 2 : AmgiSpacing.lg)

                HStack(spacing: AmgiSpacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(active.title)
                            .amgiFont(.captionBold)
                            .foregroundStyle(Color(white: 0.78))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        FocusClockSubtitle(active: active, now: now, mode: clockMode, darkSurface: true)
                    }

                    Spacer(minLength: AmgiSpacing.xs)

                    if clockMode == .countdown {
                        Button {
                            revealChrome()
                            Task { await focus.extendActive(minutes: 5) }
                        } label: {
                            Text("+5m")
                                .amgiFont(.captionBold, .monospacedDigits)
                                .foregroundStyle(Color(white: 0.94))
                                .padding(.horizontal, AmgiSpacing.md)
                                .frame(height: 44)
                                .background(Capsule().fill(Color(white: 0.14)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            revealChrome()
                            Task { await focus.extendActive(minutes: 15) }
                        } label: {
                            Text("+15m")
                                .amgiFont(.captionBold, .monospacedDigits)
                                .foregroundStyle(Color(white: 0.94))
                                .padding(.horizontal, AmgiSpacing.md)
                                .frame(height: 44)
                                .background(Capsule().fill(Color(white: 0.14)))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        revealChrome()
                        Task { await focus.togglePause() }
                    } label: {
                        Label(stopped ? "Resume" : "Pause", systemImage: stopped ? "play.fill" : "pause.fill")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(Color(white: 0.94))
                            .padding(.horizontal, AmgiSpacing.lg)
                            .frame(height: 44)
                            .background(Capsule().fill(Color(white: 0.14)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        dismiss()
                        Task { await focus.finish() }
                    } label: {
                        Label("Finish & Log", systemImage: "checkmark.circle")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(FocusStyle.onActionBlue)
                            .padding(.horizontal, AmgiSpacing.lg)
                            .frame(height: 44)
                            .background(Capsule().fill(FocusStyle.actionBlue))
                    }
                    .buttonStyle(.plain)
                    .contextMenu { Button("Stop, log only", systemImage: "stop.circle") { Task { await focus.finishLogOnly() } } }
                }
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.bottom, AmgiSpacing.sm)
                .background(scrim(top: false))
                .opacity(chromeVisible ? 1 : 0)
                .allowsHitTesting(chromeVisible)
            }
            .ignoresSafeArea(.container, edges: verticalSizeClass == .compact ? [.top, .bottom] : [])
            .onChange(of: stopped) { _, isStopped in
                #if canImport(UIKit)
                UIApplication.shared.isIdleTimerDisabled = true
                #endif
                if isStopped {
                    withAnimation(AmgiMotion.quick) { chromeVisible = true }
                } else {
                    revealChrome()
                }
            }
            .onChange(of: Int(now.timeIntervalSinceReferenceDate)) { _, _ in
                focus.checkCountdownChime(now: now)
            }
            .onAppear {
                #if canImport(UIKit)
                UIApplication.shared.isIdleTimerDisabled = true
                #endif
            }
        }
    }

    private func breakFullscreen(_ brk: FocusBreak) -> some View {
        let color = FocusStyle.breakTeal
        return TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            FocusFullscreenLayout(overlaysClock: verticalSizeClass == .compact, spacing: rowSpacing) {
                HStack(spacing: AmgiSpacing.sm) {
                    Text("BREAK")
                        .amgiFont(.captionBold)
                        .foregroundStyle(color)
                        .padding(.horizontal, AmgiSpacing.md)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(color.opacity(0.22)))
                    FocusSoundButton(tint: color, darkSurface: true)

                    Spacer()

                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color(white: 0.78))
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color(white: 0.14)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Exit fullscreen")
                }
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.top, AmgiSpacing.sm)
                .background(scrim(top: true))
                .opacity(chromeVisible ? 1 : 0)
                .allowsHitTesting(chromeVisible)

                FlipClockTimerCard(
                    displayedSeconds: brk.remaining(at: now),
                    progress: brk.fraction(at: now),
                    isCountdown: true,
                    color: color,
                    isFullscreen: true,
                    fillsSpace: verticalSizeClass == .compact
                )
                .padding(.horizontal, verticalSizeClass == .compact ? 2 : AmgiSpacing.lg)

                HStack(spacing: AmgiSpacing.sm) {
                    FocusBreakSubtitle(brk: brk, darkSurface: true)

                    Spacer(minLength: AmgiSpacing.xs)

                    Button {
                        revealChrome()
                        focus.toggleBreakPause()
                    } label: {
                        Label(brk.isPaused ? "Resume" : "Pause", systemImage: brk.isPaused ? "play.fill" : "pause.fill")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(Color(white: 0.94))
                            .padding(.horizontal, AmgiSpacing.lg)
                            .frame(height: 44)
                            .background(Capsule().fill(Color(white: 0.14)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        revealChrome()
                        focus.extendBreak(minutes: 5)
                    } label: {
                        Text("+5m")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(Color(white: 0.94))
                            .padding(.horizontal, AmgiSpacing.md)
                            .frame(height: 44)
                            .background(Capsule().fill(Color(white: 0.14)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        revealChrome()
                        focus.extendBreak(minutes: 15)
                    } label: {
                        Text("+15m")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(Color(white: 0.94))
                            .padding(.horizontal, AmgiSpacing.md)
                            .frame(height: 44)
                            .background(Capsule().fill(Color(white: 0.14)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        dismiss()
                        Task { await focus.endBreak(reopenNextUp: true) }
                    } label: {
                        Label("End Break", systemImage: "arrow.right.circle")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(FocusStyle.onActionBlue)
                            .padding(.horizontal, AmgiSpacing.lg)
                            .frame(height: 44)
                            .background(Capsule().fill(FocusStyle.actionBlue))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.bottom, AmgiSpacing.sm)
                .background(scrim(top: false))
                .opacity(chromeVisible ? 1 : 0)
                .allowsHitTesting(chromeVisible)
            }
            .ignoresSafeArea(.container, edges: verticalSizeClass == .compact ? [.top, .bottom] : [])
            .onChange(of: brk.isPaused) { _, isPaused in
                #if canImport(UIKit)
                UIApplication.shared.isIdleTimerDisabled = true
                #endif
                if isPaused {
                    withAnimation(AmgiMotion.quick) { chromeVisible = true }
                } else {
                    revealChrome()
                }
            }
            .onChange(of: Int(now.timeIntervalSinceReferenceDate)) { _, _ in
                focus.checkCountdownChime(now: now)
            }
            .onAppear {
                #if canImport(UIKit)
                UIApplication.shared.isIdleTimerDisabled = true
                #endif
            }
        }
    }
}

// MARK: - Ambient brown noise & FlipClock components

private struct FocusSoundButton: View {
    let tint: Color
    let darkSurface: Bool

    @State private var audio = FocusAudioPlayer.shared
    @State private var showControls = false
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 2) {
            Button {
                audio.toggle()
            } label: {
                Image(systemName: audio.isPlaying ? "speaker.wave.2.fill" : "speaker.slash")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(audio.isPlaying ? Color.white : (darkSurface ? Color(white: 0.72) : palette.textSecondary))
                    .frame(width: 34, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(audio.isPlaying ? "Pause brown noise" : "Play brown noise")

            Button {
                showControls = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(audio.isPlaying ? Color.white.opacity(0.9) : (darkSurface ? Color(white: 0.6) : palette.textTertiary))
                    .frame(width: 28, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Brown noise settings")
            .popover(isPresented: $showControls) {
                VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                    HStack {
                        Label("Brown Noise", systemImage: "waveform")
                            .amgiFont(.bodyEmphasis)
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { audio.isPlaying },
                            set: { on in if on { audio.start() } else { audio.stop() } }
                        ))
                        .labelsHidden()
                    }
                    Picker("Tone", selection: $audio.tone) {
                        ForEach(BrownNoiseTone.allCases) { t in
                            Text(t.title).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Volume").amgiFont(.caption).foregroundStyle(palette.textSecondary)
                        Slider(value: $audio.volume, in: 0.05...1.0)
                    }
                    Toggle("Chime when time finishes", isOn: $audio.chimeEnabled)
                        .amgiFont(.caption)
                    Text("Keeps playing in the background during QBank and flashcards. Pauses automatically for videos.")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(AmgiSpacing.lg)
                .frame(width: 290)
                .presentationCompactAdaptation(.popover)
            }
        }
        .padding(.horizontal, 4)
        .background(
            Capsule().fill(
                audio.isPlaying
                    ? tint.opacity(darkSurface ? 0.45 : 0.85)
                    : (darkSurface ? Color(white: 0.14) : palette.surfaceElevated)
            )
        )
    }
}

private struct FocusClockModePicker: View {
    @Binding var mode: FocusClockMode
    let tint: Color
    let darkSurface: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 4) {
            ForEach(FocusClockMode.allCases, id: \.self) { item in
                let selected = mode == item
                Button {
                    withAnimation(AmgiMotion.standard) { mode = item }
                } label: {
                    Text(item.title)
                        .amgiFont(.captionBold)
                        .foregroundStyle(selected ? Color.white : (darkSurface ? Color(white: 0.65) : palette.textSecondary))
                        .padding(.horizontal, AmgiSpacing.md)
                        .padding(.vertical, 7)
                        .background(
                            Capsule().fill(selected ? tint.opacity(darkSurface ? 0.45 : 0.85) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule().fill(darkSurface ? Color(white: 0.13) : palette.surfaceElevated))
    }
}

private struct FocusClockSubtitle: View {
    let active: ActiveFocus
    let now: Date
    let mode: FocusClockMode
    let darkSurface: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        let elapsed = active.elapsed(at: now)
        let overtime = max(0, elapsed - active.plannedSeconds)
        let stopped = active.isStopped(at: now)
        let secondary = darkSurface ? Color(white: 0.56) : palette.textSecondary

        HStack(spacing: 8) {
            if active.hitCap(at: now) {
                Text("Paused at 2× planned")
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.warning)
            } else if mode == .countdown, overtime > 0 {
                Text("Overtime +\(FocusFormat.clock(overtime))")
                    .amgiFont(.captionBold)
                    .monospacedDigit()
                    .foregroundStyle(palette.warning)
                if stopped {
                    Text("· Paused")
                        .amgiFont(.captionBold)
                        .foregroundStyle(secondary)
                }
            } else {
                Text("\(FocusFormat.duration(active.plannedSeconds)) planned")
                    .amgiFont(.caption)
                    .foregroundStyle(secondary)
                if stopped {
                    Text("· Paused")
                        .amgiFont(.captionBold)
                        .foregroundStyle(secondary)
                }
            }
        }
    }
}

private struct FocusBreakSubtitle: View {
    let brk: FocusBreak
    let darkSurface: Bool

    var body: some View {
        let secondary = darkSurface ? Color(white: 0.62) : Color.secondary
        HStack(spacing: 6) {
            Text("\(FocusFormat.duration(brk.durationSeconds)) break")
                .amgiFont(.caption)
                .foregroundStyle(secondary)
            if brk.isPaused {
                Text("· Paused")
                    .amgiFont(.captionBold)
                    .foregroundStyle(secondary)
            }
        }
    }
}

/// Large split-flap clock framed by a rounded-rectangle progress border.
/// Scales to occupy most of the sheet or fullscreen display.
private struct FlipClockTimerCard: View {
    let displayedSeconds: TimeInterval
    let progress: Double
    let isCountdown: Bool
    let color: Color
    let isFullscreen: Bool
    /// Stretches the tiles to the whole area instead of keeping the clock's
    /// shape: the landscape phone timer wants every pixel.
    var fillsSpace: Bool = false

    private var segments: [String] {
        let total = max(0, Int(displayedSeconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return [String(format: "%02d", h), String(format: "%02d", m), String(format: "%02d", s)]
        }
        return [String(format: "%02d", m), String(format: "%02d", s)]
    }

    var body: some View {
        let count = segments.count
        let outerRadius: CGFloat = fillsSpace ? 30 : (isFullscreen ? 36 : 28)
        let innerRadius: CGFloat = fillsSpace ? 22 : (isFullscreen ? 26 : 18)
        let borderWidth: CGFloat = fillsSpace ? 6 : (isFullscreen ? 7 : 5)
        let inset: CGFloat = fillsSpace ? 12 : (isFullscreen ? 20 : 14)
        let spacing: CGFloat = fillsSpace ? 12 : (isFullscreen ? 18 : 12)
        let aspect: CGFloat = count == 3 ? 2.35 : 1.62

        GeometryReader { geo in
            let availW = max(120, geo.size.width)
            let availH = max(fillsSpace ? 60 : 100, geo.size.height)
            let frameW = fillsSpace ? availW : min(availW, availH * aspect)
            let frameH = fillsSpace ? availH : frameW / aspect
            let cardW = (frameW - inset * 2 - spacing * CGFloat(count - 1)) / CGFloat(count)
            let cardH = frameH - inset * 2

            ZStack {
                // Dark recessed backdrop inside the rounded progress border.
                TopCenterRoundedRect(cornerRadius: outerRadius)
                    .fill(Color(white: 0.05))

                // Track border.
                TopCenterRoundedRect(cornerRadius: outerRadius)
                    .stroke(Color(white: 0.2), lineWidth: borderWidth)

                // Soft glow under the progress stroke.
                TopCenterRoundedRect(cornerRadius: outerRadius)
                    .trim(from: 0, to: progress)
                    .stroke(color.opacity(0.5), style: StrokeStyle(lineWidth: borderWidth + 4, lineCap: .round))
                    .blur(radius: 8)

                // Progress border sweeping clockwise from top-center.
                TopCenterRoundedRect(cornerRadius: outerRadius)
                    .trim(from: 0, to: progress)
                    .stroke(color, style: StrokeStyle(lineWidth: borderWidth, lineCap: .round))

                HStack(spacing: spacing) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, text in
                        FlipDigitTile(
                            text: text,
                            cornerRadius: innerRadius,
                            countsDown: isCountdown
                        )
                        .frame(width: max(20, cardW), height: max(20, cardH))
                    }
                }
                .padding(inset)
            }
            .frame(width: frameW, height: frameH)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minHeight: fillsSpace ? 0 : (isFullscreen ? 200 : 180))
        .layoutPriority(1)
        .animation(AmgiMotion.standard, value: progress)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(isCountdown ? "Remaining" : "Elapsed") \(FocusFormat.clock(displayedSeconds))")
    }
}

/// One matte-black mechanical split-flap digit tile (e.g. "25" or "00").
/// When `text` changes, the old top half folds down 90° and the new bottom
/// half unfolds from 90° to flat, just like a physical flip clock.
private struct FlipDigitTile: View {
    let text: String
    let cornerRadius: CGFloat
    let countsDown: Bool

    @State private var current: String
    @State private var previous: String
    @State private var flipProgress: Double = 1

    init(text: String, cornerRadius: CGFloat, countsDown: Bool) {
        self.text = text
        self.cornerRadius = cornerRadius
        self.countsDown = countsDown
        _current = State(initialValue: text)
        _previous = State(initialValue: text)
    }

    var body: some View {
        MechanicalFlipCard(
            previous: previous,
            current: current,
            cornerRadius: cornerRadius,
            progress: flipProgress
        )
        .onChange(of: text) { oldValue, newValue in
            guard oldValue != newValue else { return }
            previous = oldValue
            current = newValue
            flipProgress = 0
            withAnimation(.easeInOut(duration: 0.45)) {
                flipProgress = 1
            }
        }
    }
}

private struct MechanicalFlipCard: View, Animatable {
    let previous: String
    let current: String
    let cornerRadius: CGFloat
    var progress: Double

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let halfH = h / 2
            let fontSize = min(h * 0.78, w * 0.68)
            let splitHeight = max(2, h * 0.018)
            let isFirstHalf = progress < 0.5
            let topPhase = min(1, max(0, progress * 2))
            let bottomPhase = min(1, max(0, (progress - 0.5) * 2))

            ZStack {
                // Static background: new top half + old bottom half (new once settled).
                VStack(spacing: 0) {
                    flapHalf(text: current, isTop: true, width: w, fullHeight: h, fontSize: fontSize)
                    flapHalf(
                        text: progress >= 1 ? current : previous,
                        isTop: false,
                        width: w,
                        fullHeight: h,
                        fontSize: fontSize
                    )
                }

                // Animated flap: old top folding down (0...0.5), then new bottom unfolding (0.5...1).
                if progress < 1 {
                    if isFirstHalf {
                        VStack(spacing: 0) {
                            flapHalf(text: previous, isTop: true, width: w, fullHeight: h, fontSize: fontSize)
                                .overlay(Color.black.opacity(0.45 * topPhase))
                                .rotation3DEffect(
                                    .degrees(-90 * topPhase),
                                    axis: (x: 1, y: 0, z: 0),
                                    anchor: .bottom,
                                    perspective: 0.35
                                )
                            Spacer(minLength: halfH)
                        }
                    } else {
                        VStack(spacing: 0) {
                            Spacer(minLength: halfH)
                            flapHalf(text: current, isTop: false, width: w, fullHeight: h, fontSize: fontSize)
                                .overlay(Color.black.opacity(0.45 * (1 - bottomPhase)))
                                .rotation3DEffect(
                                    .degrees(90 * (1 - bottomPhase)),
                                    axis: (x: 1, y: 0, z: 0),
                                    anchor: .top,
                                    perspective: 0.35
                                )
                        }
                    }
                }

                // Classic center split hinge line.
                Rectangle()
                    .fill(Color.black.opacity(0.9))
                    .frame(height: splitHeight)
            }
        }
    }

    private func flapHalf(text: String, isTop: Bool, width: CGFloat, fullHeight: CGFloat, fontSize: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: Color(white: 0.135), location: 0),
                            .init(color: Color(white: 0.105), location: 0.49),
                            .init(color: Color(white: 0.092), location: 0.51),
                            .init(color: Color(white: 0.118), location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.white.opacity(0.05), lineWidth: 1)
                )

            Text(text)
                .font(.system(size: fontSize, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color(white: 0.87))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .frame(width: width, height: fullHeight)
        .frame(width: width, height: fullHeight / 2, alignment: isTop ? .top : .bottom)
        .clipped()
    }
}

/// Rounded rectangle whose path starts at top-center and runs clockwise, so
/// `.trim(from: 0, to: progress)` sweeps cleanly around the perimeter.
private struct TopCenterRoundedRect: Shape {
    var cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, rect.width / 2, rect.height / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(
            center: CGPoint(x: rect.maxX - r, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addArc(
            center: CGPoint(x: rect.maxX - r, y: rect.maxY - r),
            radius: r,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addArc(
            center: CGPoint(x: rect.minX + r, y: rect.maxY - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(
            center: CGPoint(x: rect.minX + r, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )
        p.closeSubpath()
        return p
    }
}

/// Text, then the icon: "Open Marrow ↗".
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.title
            configuration.icon
        }
    }
}

/// Opens Marrow directly via `marrow://`. When Marrow isn't installed or the
/// scheme cannot be opened, shows a brief non-intrusive banner instead of
/// bouncing through the Shortcuts app.
package enum FocusMarrow {
    package static let url = URL(string: "marrow://")!
    package static let fallbackToast = "Timer started — switch to Marrow"

    @MainActor
    package static func open(
        canOpen: (URL) -> Bool = { UIApplication.shared.canOpenURL($0) },
        launch: (URL, @escaping @MainActor @Sendable (Bool) -> Void) -> Void = { url, completion in
            UIApplication.shared.open(url, options: [:]) { opened in
                Task { @MainActor in completion(opened) }
            }
        }
    ) {
        guard canOpen(url) else {
            FocusModel.shared.toast = fallbackToast
            return
        }
        launch(url) { opened in
            if !opened {
                FocusModel.shared.toast = fallbackToast
            }
        }
    }
}

// MARK: - Mini bar

/// The running timer above the tab bar, on every tab.
struct FocusMiniBar: View {
    @State private var focus = FocusModel.shared
    @State private var audio = FocusAudioPlayer.shared
    @Environment(\.palette) private var palette

    var body: some View {
        if let active = focus.active {
            let color = FocusStyle.color(active)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let stopped = active.isStopped(at: context.date)
                HStack(spacing: AmgiSpacing.md) {
                    FocusGlyph(color: color, size: 48)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(active.title)
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                        Text(FocusFormat.clock(active.elapsed(at: context.date)))
                            .amgiFont(size: 24, weight: .semibold, relativeTo: .title2)
                            .monospacedDigit()
                            .foregroundStyle(stopped ? palette.textSecondary : palette.textPrimary)
                    }
                    Spacer(minLength: 0)
                    roundButton(stopped ? "play.fill" : "pause.fill", label: stopped ? "Resume" : "Pause") {
                        Task { await focus.togglePause() }
                    }
                    roundButton("stop.fill", label: "Finish and log", logOnly: true) {
                        Task { await focus.finish() }
                    }
                }
                .padding(.vertical, AmgiSpacing.sm)
                .padding(.horizontal, AmgiSpacing.sm)
                .amgiMaterial(.regular, in: Capsule(), interactive: true)
                .contentShape(Capsule())
                .onTapGesture { focus.showSheet = true }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Study timer: \(active.title)")
                .accessibilityAddTraits(.isButton)
            }
            .padding(.horizontal, AmgiSpacing.md)
            .padding(.bottom, AmgiSpacing.sm)
            .transition(AmgiMotion.slide(from: .bottom))
        } else if let brk = focus.activeBreak {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let paused = brk.isPaused
                HStack(spacing: AmgiSpacing.md) {
                    FocusGlyph(color: FocusStyle.breakTeal, size: 48)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Break")
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                        Text(FocusFormat.clock(brk.remaining(at: context.date)))
                            .amgiFont(size: 24, weight: .semibold, relativeTo: .title2)
                            .monospacedDigit()
                            .foregroundStyle(paused ? palette.textSecondary : palette.textPrimary)
                    }
                    Spacer(minLength: 0)
                    roundButton(paused ? "play.fill" : "pause.fill", label: paused ? "Resume break" : "Pause break") {
                        focus.toggleBreakPause()
                    }
                    roundButton("stop.fill", label: "End break") {
                        Task { await focus.endBreak(reopenNextUp: true) }
                    }
                }
                .padding(.vertical, AmgiSpacing.sm)
                .padding(.horizontal, AmgiSpacing.sm)
                .amgiMaterial(.regular, in: Capsule(), interactive: true)
                .contentShape(Capsule())
                .onTapGesture { focus.showSheet = true }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Break timer")
                .accessibilityAddTraits(.isButton)
            }
            .padding(.horizontal, AmgiSpacing.md)
            .padding(.bottom, AmgiSpacing.sm)
            .transition(AmgiMotion.slide(from: .bottom))
        } else if audio.isPlaying {
            HStack(spacing: AmgiSpacing.md) {
                Image(systemName: "waveform")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(FocusStyle.breakTeal)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(FocusStyle.breakTeal.opacity(0.22)))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 0) {
                    Text("Brown Noise")
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Text(audio.tone.title)
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                }

                Spacer(minLength: 0)

                FocusSoundButton(tint: FocusStyle.breakTeal, darkSurface: false)

                roundButton("stop.fill", label: "Stop brown noise") {
                    audio.stop()
                }
            }
            .padding(.vertical, AmgiSpacing.sm)
            .padding(.horizontal, AmgiSpacing.sm)
            .amgiMaterial(.regular, in: Capsule(), interactive: true)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Brown noise playing: \(audio.tone.title)")
            .padding(.horizontal, AmgiSpacing.md)
            .padding(.bottom, AmgiSpacing.sm)
            .transition(AmgiMotion.slide(from: .bottom))
        }
    }

    private func roundButton(_ symbol: String, label: String, logOnly: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .frame(width: 48, height: 48)
                .background(Circle().fill(palette.surfaceElevated.opacity(0.9)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .contextMenu {
            if logOnly {
                Button("Stop, log only", systemImage: "stop.circle") {
                    Task { await focus.finishLogOnly() }
                }
            }
        }
    }
}

package extension View {
    /// Docks the running timer's mini bar at the bottom, above the tab bar.
    func focusMiniBar() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) { FocusMiniBar() }
    }

    /// The timer's sheet and prompts. Apply once, at the root.
    func focusFlows(onStudyDeck: @escaping (DeckID) -> Void) -> some View {
        modifier(FocusFlows(onStudyDeck: onStudyDeck))
    }
}

// MARK: - Prompts

private struct FocusFlows: ViewModifier {
    private enum AlertKind {
        case start(FocusStartPrompt)
        case switchTask(PlanTask)
        case message(String)
    }

    let onStudyDeck: (DeckID) -> Void

    @State private var focus = FocusModel.shared

    private var activeAlert: AlertKind? {
        if let message = focus.message { return .message(message) }
        if let switchTarget = focus.switchTarget { return .switchTask(switchTarget) }
        if let startPrompt = focus.startPrompt { return .start(startPrompt) }
        return nil
    }

    private func alertTitle(for kind: AlertKind?) -> String {
        switch kind {
        case .start(.flashcards): "Open flashcards?"
        case .start(.marrow): "Open Marrow?"
        case .switchTask: "Finish \(focus.active?.title ?? "the running timer")?"
        case .message(let text): text
        case .none: ""
        }
    }

    private func clearAlert() {
        if focus.message != nil {
            focus.message = nil
        } else if focus.switchTarget != nil {
            focus.switchTarget = nil
        } else if focus.startPrompt != nil {
            focus.startPrompt = nil
        }
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if !focus.showSheet {
                    FocusToastBanner(focus: focus)
                }
            }
            .sheet(isPresented: $focus.showSheet, onDismiss: { focus.sheetDidDismiss() }) {
                FocusSheetView(onStudyDeck: onStudyDeck)
            }
            .background {
                Color.clear
                    .sheet(item: $focus.qbankTarget) { target in
                        NavigationStack {
                            LogQBankView(
                                model: PlanModel.shared,
                                chapterID: target.chapterID,
                                willSave: { focus.qbankSheetWillSave(chapterID: target.chapterID) }
                            ) {
                                Task { await focus.qbankSheetDidSave(chapterID: target.chapterID, taskID: target.taskID, startedAt: target.startedAt) }
                            }
                        }
                    }
            }
            .background {
                Color.clear
                    .alert(
                        alertTitle(for: activeAlert),
                        isPresented: Binding(get: { activeAlert != nil }, set: { if !$0 { clearAlert() } }),
                        presenting: activeAlert
                    ) { alert in
                        switch alert {
                        case .start(.marrow):
                            Button("Open Marrow") {
                                if focus.active?.kind == .video {
                                    FocusAudioPlayer.shared.pauseForVideo()
                                }
                                focus.startPrompt = nil
                                FocusMarrow.open()
                            }
                            Button("Not Now", role: .cancel) {
                                focus.startPrompt = nil
                            }
                        case .start(.flashcards):
                            Button("Open Flashcards") {
                                focus.startPrompt = nil
                                Task {
                                    if let deck = await focus.flashcardDeck() { onStudyDeck(deck) }
                                }
                            }
                            Button("Not Now", role: .cancel) {
                                focus.startPrompt = nil
                            }
                        case .switchTask:
                            Button("Finish & Start") { Task { await focus.confirmSwitch() } }
                            Button("Cancel", role: .cancel) { focus.switchTarget = nil }
                        case .message:
                            Button("OK", role: .cancel) { focus.message = nil }
                        }
                    } message: { alert in
                        switch alert {
                        case .start(.marrow(let title)):
                            Text("The timer for \(title) is running. Open Marrow to watch or practise?")
                        case .start(.flashcards(let title)):
                            Text("The timer for \(title) is running. Open its flashcards?")
                        case .switchTask(let nextTask):
                            Text("One timer runs at a time. Log the running one and start \(nextTask.title)?")
                        case .message:
                            EmptyView()
                        }
                    }
            }
            .modifier(FocusCompletionDialogs(focus: focus))
    }
}

private struct FocusCompletionDialogs: ViewModifier {
    @Bindable var focus: FocusModel

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                focus.finishPrompt?.question ?? "",
                isPresented: Binding(get: { focus.finishPrompt != nil }, set: { if !$0 { focus.finishPrompt = nil } }),
                titleVisibility: .visible,
                presenting: focus.finishPrompt
            ) { prompt in
                Button(prompt.confirmTitle) {
                    Task { await focus.markDone(prompt.focus) }
                }
                Button("Not Yet", role: .cancel) {}
            } message: { prompt in
                Text("Logged \(FocusFormat.duration(prompt.logged)).")
            }
            .confirmationDialog(
                "Did you finish \(focus.marrowQuestion?.title ?? "it")?",
                isPresented: Binding(get: { focus.marrowQuestion != nil }, set: { if !$0 { focus.marrowQuestion = nil } }),
                titleVisibility: .visible,
                presenting: focus.marrowQuestion
            ) { asked in
                Button(asked.kind == .qbank ? "Log Score" : "Mark Watched") {
                    Task { await focus.answerMarrowQuestion(asked, finished: true) }
                }
                Button("Not Now", role: .cancel) {
                    Task { await focus.answerMarrowQuestion(asked, finished: false) }
                }
            } message: { _ in
                Text("The timer keeps running until you finish it.")
            }
            .confirmationDialog(
                "Mark \(focus.flashcardsPrompt?.title ?? "flashcards") completed?",
                isPresented: Binding(get: { focus.flashcardsPrompt != nil }, set: { if !$0 { focus.flashcardsPrompt = nil } }),
                titleVisibility: .visible,
                presenting: focus.flashcardsPrompt
            ) { prompt in
                Button("Mark Completed") {
                    Task { await focus.confirmFlashcardsCompleted(prompt) }
                }
                Button("Not Now", role: .cancel) {
                    focus.flashcardsPrompt = nil
                }
            } message: { prompt in
                if prompt.activeFocus != nil {
                    Text("Stops the timer and marks flashcards completed.")
                } else {
                    Text("Marks flashcards completed in your Plan.")
                }
            }
            .background {
                Color.clear
                    .sheet(item: $focus.nextUpPrompt) { prompt in
                        NavigationStack {
                            FocusNextUpSheet(prompt: prompt)
                        }
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                    }
            }
    }
}

private struct FocusToastBanner: View {
    @Bindable var focus: FocusModel
    @Environment(\.palette) private var palette

    var body: some View {
        if let toast = focus.toast {
            Label(toast, systemImage: FocusStyle.symbol)
                .amgiFont(.captionBold)
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.vertical, AmgiSpacing.sm)
                .background(Capsule().fill(palette.surfaceElevated))
                .amgiChromeShadow(Capsule())
                .padding(.top, AmgiSpacing.md)
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
                .task(id: toast) {
                    try? await Task.sleep(for: .seconds(3))
                    withAnimation(AmgiMotion.standard) {
                        if focus.toast == toast { focus.toast = nil }
                    }
                }
        }
    }
}

private struct FocusNextUpSheet: View {
    private enum NextChoice: Hashable {
        case item(chapterID: String, kind: PlanItemKind)
        case breakTimer
    }

    let prompt: FocusNextUpPrompt

    @State private var focus = FocusModel.shared
    @State private var choice: NextChoice
    @State private var minutes: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    private static let presets = [5, 10, 15, 20, 30, 45, 60]

    init(prompt: FocusNextUpPrompt) {
        self.prompt = prompt
        if let first = prompt.remainingKinds.first {
            _choice = State(initialValue: .item(chapterID: prompt.chapterID, kind: first))
            _minutes = State(initialValue: Self.suggestedMinutes(forChapterID: prompt.chapterID, kind: first))
        } else if let nextID = prompt.nextChapterID {
            _choice = State(initialValue: .item(chapterID: nextID, kind: .video))
            _minutes = State(initialValue: Self.suggestedMinutes(forChapterID: nextID, kind: .video))
        } else {
            _choice = State(initialValue: .breakTimer)
            _minutes = State(initialValue: 10)
        }
    }

    private static func suggestedMinutes(forChapterID chapterID: String, kind: PlanItemKind) -> Int {
        switch kind {
        case .video:
            PlanModel.shared.suggestedVideoMinutes(for: chapterID) ?? 30
        case .qbank:
            30
        case .flashcards, .notes:
            20
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AmgiSpacing.lg) {
                headerCard
                choicesSection
                durationSection
                actionsSection
            }
            .padding(AmgiSpacing.lg)
        }
        .background(palette.background)
        .navigationTitle("What's next?")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { closeWithoutStarting() }
            }
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
            Label("Finished \(prompt.completedTitle)", systemImage: "checkmark.circle.fill")
                .amgiFont(.bodyEmphasis)
                .foregroundStyle(palette.positive)
            Text("\(prompt.subjectName) › \(prompt.systemName)")
                .amgiFont(.caption)
                .foregroundStyle(palette.textSecondary)
            if prompt.remainingKinds.isEmpty {
                Text("Chapter complete! Ready to start the next chapter or take a break.")
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.textPrimary)
                    .padding(.top, AmgiSpacing.xxs)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AmgiSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                .fill(palette.surfaceElevated)
        )
    }

    private var choicesSection: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
            Text(prompt.remainingKinds.isEmpty ? "Next step" : "Up next in this chapter")
                .amgiFont(.captionBold)
                .foregroundStyle(palette.textSecondary)

            ForEach(prompt.remainingKinds) { kind in
                let rawHint = kind == .video ? PlanModel.shared.rawVideoMinutes(for: prompt.chapterID).map { " · \($0)m lecture" } ?? "" : ""
                choiceRow(
                    title: "Start \(kind.title)",
                    subtitle: "Continue this chapter\(rawHint)",
                    symbol: kind.symbol,
                    tint: tint(for: kind),
                    target: .item(chapterID: prompt.chapterID, kind: kind),
                    defaultMinutes: Self.suggestedMinutes(forChapterID: prompt.chapterID, kind: kind)
                )
            }

            if prompt.remainingKinds.isEmpty || prompt.completedKind == .qbank || prompt.completedKind == .flashcards,
               let nextID = prompt.nextChapterID,
               let nextName = prompt.nextChapterName {
                let rawHint = PlanModel.shared.rawVideoMinutes(for: nextID).map { " · \($0)m" } ?? ""
                choiceRow(
                    title: "Start Next Chapter",
                    subtitle: "Video · \(nextName)\(rawHint)",
                    symbol: "play.rectangle.fill",
                    tint: palette.accent,
                    target: .item(chapterID: nextID, kind: .video),
                    defaultMinutes: Self.suggestedMinutes(forChapterID: nextID, kind: .video)
                )
            }

            choiceRow(
                title: "Take a Break",
                subtitle: "Added to your calendar, the rest of the day moves",
                symbol: "cup.and.saucer.fill",
                tint: FocusStyle.breakTeal,
                target: .breakTimer,
                defaultMinutes: 10
            )
        }
    }

    private func choiceRow(
        title: String,
        subtitle: String,
        symbol: String,
        tint: Color,
        target: NextChoice,
        defaultMinutes: Int
    ) -> some View {
        let selected = choice == target
        return Button {
            choice = target
            minutes = defaultMinutes
        } label: {
            HStack(spacing: AmgiSpacing.md) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(tint.opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Text(subtitle)
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(selected ? tint : palette.textSecondary.opacity(0.4))
            }
            .padding(AmgiSpacing.md)
            .background(
                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                    .fill(selected ? tint.opacity(0.1) : palette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                    .strokeBorder(selected ? tint : palette.separator, lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var durationSection: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
            HStack {
                Text("Duration")
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.textSecondary)
                Spacer()
                Text("\(minutes) min")
                    .amgiFont(.bodyEmphasis, .monospacedDigits)
                    .foregroundStyle(palette.textPrimary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AmgiSpacing.xs) {
                    ForEach(Self.presets, id: \.self) { preset in
                        let active = minutes == preset
                        Button("\(preset)m") {
                            minutes = preset
                        }
                        .amgiFont(.captionBold, .monospacedDigits)
                        .foregroundStyle(active ? Color.white : palette.textPrimary)
                        .padding(.horizontal, AmgiSpacing.md)
                        .padding(.vertical, AmgiSpacing.sm)
                        .background(
                            Capsule().fill(active ? activeTint : palette.surfaceElevated)
                        )
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: AmgiSpacing.md) {
                Button {
                    minutes = max(5, minutes - 5)
                } label: {
                    Label("5m", systemImage: "minus")
                        .amgiFont(.captionBold)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(Capsule().fill(palette.surfaceElevated))
                }
                .buttonStyle(.plain)

                Button {
                    minutes = min(180, minutes + 5)
                } label: {
                    Label("5m", systemImage: "plus")
                        .amgiFont(.captionBold)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(Capsule().fill(palette.surfaceElevated))
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(palette.textPrimary)
        }
    }

    private var actionsSection: some View {
        VStack(spacing: AmgiSpacing.sm) {
            Button {
                startSelected()
            } label: {
                Text(primaryButtonTitle)
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(choice == .breakTimer ? Color.white : FocusStyle.onActionBlue)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Capsule().fill(choice == .breakTimer ? FocusStyle.breakTeal : FocusStyle.actionBlue))
            }
            .buttonStyle(.plain)

            Button("Done for now") {
                closeWithoutStarting()
            }
            .amgiFont(.bodyEmphasis)
            .foregroundStyle(palette.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private var activeTint: Color {
        switch choice {
        case .item(_, let kind): tint(for: kind)
        case .breakTimer: FocusStyle.breakTeal
        }
    }

    private func tint(for kind: PlanItemKind) -> Color {
        switch kind {
        case .video: palette.accent
        case .qbank: palette.warning
        case .flashcards: palette.cardStateMature
        case .notes: palette.textSecondary
        }
    }

    private var primaryButtonTitle: String {
        switch choice {
        case .breakTimer:
            return "Start Break (\(minutes)m)"
        case .item(let chapterID, let kind):
            if chapterID == prompt.chapterID {
                return "Start \(kind.title) (\(minutes)m)"
            }
            return "Start Next Chapter (\(minutes)m)"
        }
    }

    private func startSelected() {
        switch choice {
        case .item(let chapterID, let kind):
            Task { await focus.startChainedItem(chapterID: chapterID, kind: kind, durationMinutes: minutes) }
        case .breakTimer:
            Task { await focus.startBreak(minutes: minutes, afterChapterID: prompt.chapterID, afterTitle: prompt.completedTitle) }
        }
    }

    private func closeWithoutStarting() {
        focus.nextUpPrompt = nil
        dismiss()
    }
}


/// Lays out the fullscreen timer's three parts: the top row, the clock, the bottom row.
/// Normally they stack. With `overlaysClock` (landscape phone) the clock fills the whole area and
/// the two rows float over its top and bottom edges, so hiding the controls leaves only the clock.
private struct FocusFullscreenLayout: Layout {
    var overlaysClock: Bool
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 400, height: 300))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let rowProposal = ProposedViewSize(width: bounds.width, height: nil)
        let topHeight = subviews[0].sizeThatFits(rowProposal).height
        let bottomHeight = subviews[2].sizeThatFits(rowProposal).height

        if overlaysClock {
            subviews[1].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: topHeight)
            )
            subviews[2].place(
                at: CGPoint(x: bounds.minX, y: bounds.maxY - bottomHeight),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: bottomHeight)
            )
        } else {
            let clockHeight = max(0, bounds.height - topHeight - bottomHeight - spacing * 2)
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: topHeight)
            )
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + topHeight + spacing),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: clockHeight)
            )
            subviews[2].place(
                at: CGPoint(x: bounds.minX, y: bounds.maxY - bottomHeight),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: bottomHeight)
            )
        }
    }
}
