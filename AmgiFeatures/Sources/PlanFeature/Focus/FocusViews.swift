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

package struct FocusSheetView: View {
    let onStudyDeck: (DeckID) -> Void

    package init(onStudyDeck: @escaping (DeckID) -> Void) {
        self.onStudyDeck = onStudyDeck
    }

    @State private var focus = FocusModel.shared
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    package var body: some View {
        Group {
            if let active = focus.active {
                content(active)
            } else {
                ContentUnavailableView("No timer running", systemImage: FocusStyle.symbol, description: Text("Tap ▶ on a task in the Calendar to start one."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background)
        .overlay(alignment: .top) { FocusToastBanner(focus: focus) }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func content(_ active: ActiveFocus) -> some View {
        let color = FocusStyle.color(active)
        return TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            let stopped = active.isStopped(at: now)
            VStack(spacing: AmgiSpacing.lg) {
                VStack(spacing: AmgiSpacing.sm) {
                    let badge = FocusStyle.badge(active)
                    if !badge.isEmpty {
                        Text(badge)
                            .amgiFont(.captionBold)
                            .foregroundStyle(color)
                            .padding(.horizontal, AmgiSpacing.md)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(color.opacity(0.2)))
                    }
                    Text(active.title)
                        .amgiFont(size: 32, weight: .bold, relativeTo: .largeTitle)
                        .foregroundStyle(palette.textPrimary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                }
                .padding(.top, AmgiSpacing.xl)

                ring(active, color: color, now: now)
                    .frame(width: 270, height: 270)
                    .padding(.vertical, AmgiSpacing.md)

                if let link = linkTitle(active) {
                    Button {
                        openLink(active)
                    } label: {
                        Label(link, systemImage: "arrow.up.right")
                            .labelStyle(TrailingIconLabelStyle())
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                            .padding(.horizontal, AmgiSpacing.xl)
                            .frame(minHeight: 52)
                            .background(RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous).fill(palette.surfaceElevated))
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)

                HStack(spacing: AmgiSpacing.md) {
                    Button {
                        Task { await focus.togglePause() }
                    } label: {
                        Label(stopped ? "Resume" : "Pause", systemImage: stopped ? "play.fill" : "pause.fill")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(Capsule().fill(palette.surfaceElevated))
                    }
                    .buttonStyle(.plain)
                    Button {
                        Task { await focus.finish() }
                    } label: {
                        Label("Finish & Log", systemImage: "checkmark.circle")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(FocusStyle.onActionBlue)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(Capsule().fill(FocusStyle.actionBlue))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.bottom, AmgiSpacing.lg)
            }
        }
    }

    private func ring(_ active: ActiveFocus, color: Color, now: Date) -> some View {
        let fraction = active.fraction(at: now)
        let stopped = active.isStopped(at: now)
        return ZStack {
            Circle()
                .stroke(palette.surfaceElevated, lineWidth: 16)
            // Glow under the progress arc.
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(color.opacity(0.55), style: StrokeStyle(lineWidth: 22, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .blur(radius: 12)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(color, style: StrokeStyle(lineWidth: 16, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 6) {
                Text(FocusFormat.clock(active.elapsed(at: now)))
                    .amgiFont(size: 64, weight: .semibold, relativeTo: .largeTitle)
                    .monospacedDigit()
                    .foregroundStyle(palette.textPrimary)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                Text("\(FocusFormat.duration(active.plannedSeconds)) planned")
                    .amgiFont(.body)
                    .foregroundStyle(palette.textSecondary)
                if active.hitCap(at: now) {
                    Text("Paused at 2× planned")
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.warning)
                } else if stopped {
                    Text("Paused")
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.textTertiary)
                }
            }
            .padding(.horizontal, 28)
        }
        .animation(AmgiMotion.standard, value: fraction)
        .accessibilityElement(children: .combine)
    }

    private func linkTitle(_ active: ActiveFocus) -> String? {
        switch active.kind {
        case .video, .qbank: "Open Marrow"
        case .flashcards: "Open Flashcards"
        default: nil
        }
    }

    private func openLink(_ active: ActiveFocus) {
        if active.kind == .flashcards {
            Task {
                if let deck = await focus.flashcardDeck() {
                    focus.showSheet = false
                    onStudyDeck(deck)
                }
            }
        } else {
            FocusMarrow.open()
        }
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
                    roundButton("stop.fill", label: "Finish and log") {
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
        }
    }

    private func roundButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .frame(width: 48, height: 48)
                .background(Circle().fill(palette.surfaceElevated.opacity(0.9)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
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
    let onStudyDeck: (DeckID) -> Void

    @State private var focus = FocusModel.shared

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
            .sheet(item: $focus.qbankTarget) { target in
                NavigationStack {
                    LogQBankView(model: PlanModel.shared, chapterID: target.chapterID)
                }
            }
            .alert(
                startTitle,
                isPresented: Binding(get: { focus.startPrompt != nil }, set: { if !$0 { focus.startPrompt = nil } }),
                presenting: focus.startPrompt
            ) { prompt in
                switch prompt {
                case .marrow:
                    Button("Open Marrow") { FocusMarrow.open() }
                case .flashcards:
                    Button("Open Flashcards") {
                        Task {
                            if let deck = await focus.flashcardDeck() { onStudyDeck(deck) }
                        }
                    }
                }
                Button("Not Now", role: .cancel) {}
            } message: { prompt in
                switch prompt {
                case .marrow(let title):
                    Text("The timer for \(title) is running. Open Marrow to watch or practise?")
                case .flashcards(let title):
                    Text("The timer for \(title) is running. Open its flashcards?")
                }
            }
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
            .alert(
                "Finish \(focus.active?.title ?? "the running timer")?",
                isPresented: Binding(get: { focus.switchTarget != nil }, set: { if !$0 { focus.switchTarget = nil } })
            ) {
                Button("Finish & Start") { Task { await focus.confirmSwitch() } }
                Button("Cancel", role: .cancel) { focus.switchTarget = nil }
            } message: {
                Text("One timer runs at a time. Log the running one and start \(focus.switchTarget?.title ?? "this task")?")
            }
            .confirmationDialog(
                "Did you finish \(focus.marrowQuestion?.title ?? "it")?",
                isPresented: Binding(get: { focus.marrowQuestion != nil }, set: { if !$0 { focus.marrowQuestion = nil } }),
                titleVisibility: .visible,
                presenting: focus.marrowQuestion
            ) { asked in
                Button(asked.kind == .qbank ? "Log Score" : "Mark Watched") {
                    Task { await focus.answerMarrowQuestion(finished: true) }
                }
                Button("Not Now", role: .cancel) {
                    Task { await focus.answerMarrowQuestion(finished: false) }
                }
            } message: { _ in
                Text("The timer keeps running until you finish it.")
            }
            .alert(
                focus.message ?? "",
                isPresented: Binding(get: { focus.message != nil }, set: { if !$0 { focus.message = nil } })
            ) {
                Button("OK", role: .cancel) { focus.message = nil }
            }
    }

    private var startTitle: String {
        switch focus.startPrompt {
        case .flashcards: "Open flashcards?"
        default: "Open Marrow?"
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
