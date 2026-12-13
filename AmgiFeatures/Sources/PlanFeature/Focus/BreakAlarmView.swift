//
//  BreakAlarmView.swift
//  PlanFeature
//
//  Full-screen Break-End Alarm and keep-awake iPad Break Stand countdown,
//  driven strictly by today's completed planned tasks and upcoming study queue.
//

import AnkiKit
package import AppCore
import AppShared
package import Foundation
import Observation
package import SwiftUI
import Theme
import UI
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Observable
package final class BreakAlarmCoordinator {
    package static let shared = BreakAlarmCoordinator()

    package enum BreakOverlay: Equatable {
        case stand(PlanTask)
        case alarm(BreakEndBriefing)
    }

    package var activeOverlay: BreakOverlay?
    package var isAudioMuted = false

    @ObservationIgnored private var handledSignatures: Set<String> = []

    private init() {}

    package func openBreakStand(for task: PlanTask) {
        guard task.isBreak else { return }
        withAnimation(AmgiMotion.standard) {
            activeOverlay = .stand(task)
        }
    }

    package func triggerAlarm(forTaskID taskID: String, now: Date = Date()) {
        if let task = PlanModel.shared.tasks.tasks.first(where: { $0.id == taskID && $0.isBreak }) {
            presentAlarm(for: task, now: now)
            return
        }
        Task { @MainActor [weak self] in
            await PlanModel.shared.load()
            guard let self,
                  let reloaded = PlanModel.shared.tasks.tasks.first(where: { $0.id == taskID && $0.isBreak })
            else { return }
            self.presentAlarm(for: reloaded, now: Date())
        }
    }

    package func checkDueBreaks(now: Date = Date()) {
        if case .alarm = activeOverlay { return }
        let model = PlanModel.shared
        let calendar = Calendar.current
        // Only a break the user started can end; a planned one never fires.
        for task in model.tasks.tasks where task.isBreakStarted && !task.isDone(in: model.state.progress) {
            guard let endDate = Self.breakEndDate(for: task, calendar: calendar) else { continue }
            let elapsedSinceEnd = now.timeIntervalSince(endDate)
            guard elapsedSinceEnd >= 0, elapsedSinceEnd < 600 else { continue }
            let sig = Self.signature(for: task.id, endDate: endDate)
            guard !handledSignatures.contains(sig) else { continue }
            presentAlarm(for: task, now: now)
            return
        }
    }

    package func toggleMute() {
        isAudioMuted.toggle()
        if isAudioMuted {
            FocusAudioPlayer.shared.stopBreakAlarm()
        } else if case .alarm = activeOverlay {
            FocusAudioPlayer.shared.startBreakAlarm(style: PlanModel.shared.state.settings.breakAlarmSoundStyle)
        }
    }

    package func closeStand() {
        if case .stand = activeOverlay {
            withAnimation(AmgiMotion.standard) {
                activeOverlay = nil
            }
        }
    }

    package func closeOverlayFromSystem() {
        FocusAudioPlayer.shared.stopBreakAlarm()
        if case .alarm(let briefing) = activeOverlay {
            handledSignatures.insert(Self.signature(for: briefing.breakTaskID, endDate: briefing.breakEndDate))
        }
        activeOverlay = nil
    }

    package func dismissAlarm() {
        FocusAudioPlayer.shared.stopBreakAlarm()
        guard case .alarm(let briefing) = activeOverlay else {
            activeOverlay = nil
            return
        }
        handledSignatures.insert(Self.signature(for: briefing.breakTaskID, endDate: briefing.breakEndDate))
        withAnimation(AmgiMotion.standard) {
            activeOverlay = nil
        }
        Task {
            await PlanModel.shared.completeBreak(taskID: briefing.breakTaskID)
        }
    }

    package func snoozeAlarm(minutes: Int = 5) {
        FocusAudioPlayer.shared.stopBreakAlarm()
        guard case .alarm(let briefing) = activeOverlay else { return }
        handledSignatures.insert(Self.signature(for: briefing.breakTaskID, endDate: briefing.breakEndDate))
        withAnimation(AmgiMotion.standard) {
            activeOverlay = nil
        }
        Task {
            await PlanModel.shared.snoozeBreak(taskID: briefing.breakTaskID, minutes: minutes)
        }
    }

    package func startNextFromAlarm(onOpenLibraryReview: @escaping () -> Void) {
        FocusAudioPlayer.shared.stopBreakAlarm()
        guard case .alarm(let briefing) = activeOverlay else { return }
        handledSignatures.insert(Self.signature(for: briefing.breakTaskID, endDate: briefing.breakEndDate))
        let nextTask = briefing.nextTask
        withAnimation(AmgiMotion.standard) {
            activeOverlay = nil
        }
        Task { @MainActor in
            await PlanModel.shared.completeBreak(taskID: briefing.breakTaskID)
            if let next = nextTask {
                if next.kind == .flashcards && next.chapterID == nil {
                    onOpenLibraryReview()
                } else {
                    await FocusModel.shared.start(next, showStartPrompt: true)
                }
            }
        }
    }

    private func presentAlarm(for task: PlanTask, now: Date) {
        let model = PlanModel.shared
        let briefing = PlanMath.breakEndBriefing(
            for: task,
            state: model.state,
            tasks: model.tasks,
            studiedSecondsToday: Int(model.todayStudySeconds),
            cardsDue: model.cards.total,
            now: now
        )
        handledSignatures.insert(Self.signature(for: task.id, endDate: briefing.breakEndDate))
        withAnimation(AmgiMotion.standard) {
            activeOverlay = .alarm(briefing)
        }
        if !isAudioMuted {
            FocusAudioPlayer.shared.startBreakAlarm(style: model.state.settings.breakAlarmSoundStyle)
        }
    }

    fileprivate static func breakEndDate(for task: PlanTask, calendar: Calendar = .current) -> Date? {
        guard task.isBreak, let day = task.day, let startMin = task.startMinutes else { return nil }
        let endMin = task.endMinutes ?? (startMin + max(5, task.durationMinutes ?? PlanTask.defaultDuration))
        return calendar.date(byAdding: .minute, value: endMin, to: calendar.startOfDay(for: day))
    }

    private static func signature(for taskID: String, endDate: Date) -> String {
        "\(taskID)|\(Int(endDate.timeIntervalSince1970))"
    }
}

package extension View {
    /// Presents the keep-awake iPad Break Stand and the full-screen Break-End Alarm.
    func breakAlarmFlow(onOpenLibraryReview: @escaping () -> Void) -> some View {
        modifier(BreakAlarmFlowModifier(onOpenLibraryReview: onOpenLibraryReview))
    }
}

private struct BreakAlarmFlowModifier: ViewModifier {
    let onOpenLibraryReview: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var coordinator = BreakAlarmCoordinator.shared

    private var isPresented: Binding<Bool> {
        Binding(
            get: { coordinator.activeOverlay != nil },
            set: { newValue in
                if !newValue {
                    coordinator.closeOverlayFromSystem()
                }
            }
        )
    }

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: isPresented) {
                ZStack {
                    switch coordinator.activeOverlay {
                    case .stand(let breakTask):
                        BreakStandView(task: breakTask)
                            .transition(AmgiMotion.reveal)
                    case .alarm(let briefing):
                        BreakAlarmFullScreenView(
                            briefing: briefing,
                            onOpenLibraryReview: onOpenLibraryReview
                        )
                        .transition(AmgiMotion.reveal)
                    case .none:
                        EmptyView()
                    }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    coordinator.checkDueBreaks()
                }
            }
            .task {
                coordinator.checkDueBreaks()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled else { break }
                    if scenePhase == .active {
                        coordinator.checkDueBreaks()
                    }
                }
            }
    }
}

// MARK: - Full-Screen Break-End Alarm

private struct BreakAlarmFullScreenView: View {
    let briefing: BreakEndBriefing
    let onOpenLibraryReview: () -> Void

    @Environment(\.palette) private var palette
    @State private var coordinator = BreakAlarmCoordinator.shared
    @State private var pulseActive = false

    private var ringColor: Color {
        briefing.isNearFinish ? palette.positive : palette.accent
    }

    var body: some View {
        ZStack {
            palette.background.ignoresSafeArea()

            VStack(spacing: 0) {
                topStatusBar
                    .padding(.horizontal, AmgiSpacing.lg)
                    .padding(.top, AmgiSpacing.md)
                    .padding(.bottom, AmgiSpacing.sm)

                GeometryReader { geo in
                    let isWide = geo.size.width >= 760
                    ScrollView {
                        Group {
                            if isWide {
                                HStack(alignment: .top, spacing: AmgiSpacing.xl) {
                                    motivationColumn
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    nextActionColumn
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, AmgiSpacing.xl)
                                .padding(.vertical, AmgiSpacing.lg)
                            } else {
                                VStack(spacing: AmgiSpacing.lg) {
                                    motivationColumn
                                    nextActionColumn
                                }
                                .padding(.horizontal, AmgiSpacing.lg)
                                .padding(.vertical, AmgiSpacing.md)
                            }
                        }
                        .frame(minHeight: geo.size.height, alignment: isWide ? .center : .top)
                    }
                }
            }
        }
        .onAppear {
            withAnimation(AmgiMotion.standard.repeatForever(autoreverses: true)) {
                pulseActive = true
            }
        }
        .onDisappear {
            FocusAudioPlayer.shared.stopBreakAlarm()
        }
    }

    private var topStatusBar: some View {
        HStack(spacing: AmgiSpacing.md) {
            HStack(spacing: AmgiSpacing.sm) {
                Circle()
                    .fill(palette.positive)
                    .frame(width: 8, height: 8)
                    .scaleEffect(pulseActive ? 1.25 : 0.85)
                    .opacity(pulseActive ? 1.0 : 0.55)
                Text("BREAK COMPLETE")
                    .amgiFont(.micro, .monospaced)
                    .foregroundStyle(palette.positive)
                Text("·")
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textTertiary)
                Text(briefing.breakTitle)
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, AmgiSpacing.md)
            .padding(.vertical, AmgiSpacing.xs + 2)
            .background(
                Capsule()
                    .fill(palette.surfaceElevated)
                    .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
            )

            Spacer(minLength: AmgiSpacing.sm)

            if let days = briefing.daysUntilExam {
                Label("\(days)d to \(briefing.examName)", systemImage: "calendar.badge.clock")
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, AmgiSpacing.md)
                    .padding(.vertical, AmgiSpacing.xs + 2)
                    .background(
                        Capsule()
                            .fill(palette.surface)
                            .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                    )
            }

            Button {
                coordinator.toggleMute()
            } label: {
                Image(systemName: coordinator.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .amgiFont(.captionBold)
                    .foregroundStyle(coordinator.isAudioMuted ? palette.textTertiary : palette.accent)
                    .frame(width: 38, height: 38)
                    .background(
                        Circle()
                            .fill(palette.surfaceElevated)
                            .overlay(Circle().strokeBorder(palette.border, lineWidth: 1))
                    )
            }
            .accessibilityLabel(coordinator.isAudioMuted ? "Unmute alarm chime" : "Mute alarm chime")
        }
    }

    private var motivationColumn: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.lg) {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                Text(briefing.headline)
                    .amgiFont(.displayHero)
                    .foregroundStyle(palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(briefing.subline)
                    .amgiFont(.body)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: AmgiSpacing.lg) {
                HStack(spacing: AmgiSpacing.lg) {
                    ZStack {
                        Circle()
                            .stroke(palette.border.opacity(0.6), lineWidth: 10)
                        Circle()
                            .trim(from: 0, to: min(1, max(0, briefing.completionFraction)))
                            .stroke(
                                ringColor,
                                style: StrokeStyle(lineWidth: 10, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: AmgiSpacing.xxs) {
                            Text("\(briefing.percentComplete)%")
                                .amgiFont(.cardTitle, .monospaced)
                                .foregroundStyle(palette.textPrimary)
                            Text("of plan")
                                .amgiFont(.micro)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    .frame(width: 96, height: 96)

                    VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                        Text("Today's Progress")
                            .amgiFont(.cardTitle)
                            .foregroundStyle(palette.textPrimary)
                        if briefing.totalPlannedTasksCount > 0 {
                            Text("\(briefing.completedTasksCount) of \(briefing.totalPlannedTasksCount) planned tasks finished")
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textSecondary)
                        } else {
                            Text("No study blocks scheduled yet today")
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                        if briefing.cardsDue > 0 {
                            Text("\(briefing.cardsDue) flashcards due")
                                .amgiFont(.captionBold)
                                .foregroundStyle(palette.accent)
                        }
                    }
                }

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: AmgiSpacing.sm),
                        GridItem(.flexible(), spacing: AmgiSpacing.sm),
                    ],
                    spacing: AmgiSpacing.sm
                ) {
                    metricTile(
                        title: "Covered",
                        value: "\(briefing.completedTasksCount)/\(briefing.totalPlannedTasksCount) tasks",
                        tint: palette.positive
                    )
                    metricTile(
                        title: "Studied Today",
                        value: briefing.studiedMinutesToday > 0
                            ? FocusFormat.duration(TimeInterval(briefing.studiedMinutesToday * 60))
                            : "0m",
                        tint: palette.textPrimary
                    )
                    metricTile(
                        title: "Left Today",
                        value: briefing.remainingTasksCount > 0
                            ? "\(briefing.remainingTasksCount) · \(FocusFormat.duration(TimeInterval(briefing.remainingPlannedMinutesToday * 60)))"
                            : "All clear",
                        tint: palette.accent
                    )
                    metricTile(
                        title: "Projected Finish",
                        value: briefing.projectedFinishTime?.formatted(date: .omitted, time: .shortened) ?? "Finished",
                        tint: palette.textPrimary
                    )
                }

                if briefing.videoGoal > 0 || briefing.qbankGoal > 0 {
                    HStack(spacing: AmgiSpacing.md) {
                        if briefing.videoGoal > 0 {
                            Label(
                                "\(briefing.videosDoneToday)/\(briefing.videoGoal) videos",
                                systemImage: "play.rectangle.fill"
                            )
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.textSecondary)
                        }
                        if briefing.qbankGoal > 0 {
                            Label(
                                "\(briefing.qbanksDoneToday)/\(briefing.qbankGoal) QBanks",
                                systemImage: "checklist"
                            )
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.textSecondary)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(AmgiSpacing.cardInset)
            .background(
                RoundedRectangle(cornerRadius: AmgiRadius.card, style: .continuous)
                    .fill(palette.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: AmgiRadius.card, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 1)
                    )
            )
        }
    }

    private var nextActionColumn: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.lg) {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack(spacing: AmgiSpacing.sm) {
                    Text("UP NEXT")
                        .amgiFont(.micro, .monospaced)
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, AmgiSpacing.sm)
                        .padding(.vertical, AmgiSpacing.xs)
                        .background(
                            Capsule().fill(palette.accentSoft)
                        )

                    let breadcrumb = [briefing.nextTaskSubjectName, briefing.nextTaskSystemName]
                        .compactMap { $0 }
                        .joined(separator: " › ")
                    if !breadcrumb.isEmpty {
                        Text(breadcrumb)
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }
                }

                if let next = briefing.nextTask {
                    Text(next.title)
                        .amgiFont(.sectionHeading)
                        .foregroundStyle(palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: AmgiSpacing.sm) {
                        if let kind = next.kind {
                            Label(kind.title, systemImage: kindIcon(kind))
                                .amgiFont(.captionBold)
                                .foregroundStyle(palette.textSecondary)
                        }
                        Label(
                            "\(next.durationMinutes ?? PlanTask.defaultDuration)m",
                            systemImage: "clock"
                        )
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.textSecondary)

                        if let startDate = next.startDate() {
                            Text("· \(startDate.formatted(date: .omitted, time: .shortened))")
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textTertiary)
                        }
                    }

                    if let after = briefing.afterNextTask {
                        Divider()
                            .overlay(palette.separator)
                        HStack(spacing: AmgiSpacing.sm) {
                            Text("Then:")
                                .amgiFont(.captionBold)
                                .foregroundStyle(palette.textTertiary)
                            Text(after.title)
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                        }
                    }
                } else {
                    Text("All planned study tasks complete")
                        .amgiFont(.sectionHeading)
                        .foregroundStyle(palette.textPrimary)
                    Text(
                        briefing.cardsDue > 0
                            ? "You have \(briefing.cardsDue) flashcards due if you want one quick bonus round."
                            : "Enjoy your rest — your planned board is clear for today."
                    )
                    .amgiFont(.body)
                    .foregroundStyle(palette.textSecondary)
                }
            }
            .padding(AmgiSpacing.cardInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AmgiRadius.card, style: .continuous)
                    .fill(palette.surfaceElevated)
                    .overlay(
                        RoundedRectangle(cornerRadius: AmgiRadius.card, style: .continuous)
                            .strokeBorder(palette.accent.opacity(0.35), lineWidth: 1.5)
                    )
            )

            VStack(spacing: AmgiSpacing.md) {
                Button {
                    if briefing.nextTask != nil {
                        coordinator.startNextFromAlarm(onOpenLibraryReview: onOpenLibraryReview)
                    } else if briefing.cardsDue > 0 {
                        coordinator.dismissAlarm()
                        onOpenLibraryReview()
                    } else {
                        coordinator.dismissAlarm()
                    }
                } label: {
                    HStack(spacing: AmgiSpacing.sm) {
                        Image(systemName: briefing.nextTask != nil || briefing.cardsDue > 0 ? "play.fill" : "checkmark")
                        Text(
                            briefing.nextTask != nil
                                ? "Start Studying Now"
                                : (briefing.cardsDue > 0 ? "Start Flashcards Review" : "Done & Close")
                        )
                        .amgiFont(.bodyEmphasis)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, AmgiSpacing.xs)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                .controlSize(.large)

                HStack(spacing: AmgiSpacing.md) {
                    Button {
                        coordinator.snoozeAlarm(minutes: 5)
                    } label: {
                        Label("+5 min Snooze", systemImage: "bell.and.waves.left.and.right")
                            .amgiFont(.bodyEmphasis)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, AmgiSpacing.xs)
                    }
                    .buttonStyle(.bordered)
                    .tint(palette.textPrimary)
                    .controlSize(.large)

                    Button {
                        coordinator.dismissAlarm()
                    } label: {
                        Text("Dismiss")
                            .amgiFont(.bodyEmphasis)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, AmgiSpacing.xs)
                    }
                    .buttonStyle(.bordered)
                    .tint(palette.textSecondary)
                    .controlSize(.large)
                }
            }
        }
    }

    private func metricTile(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
            Text(title)
                .amgiFont(.micro)
                .foregroundStyle(palette.textSecondary)
            Text(value)
                .amgiFont(.captionBold)
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AmgiSpacing.md)
        .background(
            RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous)
                .fill(palette.surfaceElevated)
                .overlay(
                    RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous)
                        .strokeBorder(palette.border.opacity(0.75), lineWidth: 1)
                )
        )
    }

    private func kindIcon(_ kind: PlanItemKind) -> String {
        switch kind {
        case .video: "play.rectangle.fill"
        case .qbank: "checklist"
        case .flashcards: "rectangle.stack.fill"
        case .notes: "doc.text.fill"
        }
    }
}

// MARK: - iPad Break Stand Mode (Keep-Awake Countdown)

private struct BreakStandView: View {
    let task: PlanTask

    @Environment(\.palette) private var palette
    @State private var coordinator = BreakAlarmCoordinator.shared
    @State private var model = PlanModel.shared
    @State private var showEditSheet = false

    private var liveTask: PlanTask {
        model.tasks.tasks.first(where: { $0.id == task.id }) ?? task
    }

    private var totalSeconds: TimeInterval {
        TimeInterval(max(5, liveTask.durationMinutes ?? PlanTask.defaultDuration) * 60)
    }

    private var endDate: Date {
        BreakAlarmCoordinator.breakEndDate(for: liveTask) ?? Date().addingTimeInterval(totalSeconds)
    }

    /// False while the break is only planned: nothing counts down yet.
    private var isStarted: Bool { liveTask.isBreakStarted }

    var body: some View {
        ZStack {
            palette.background.ignoresSafeArea()

            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = isStarted ? max(0, endDate.timeIntervalSince(context.date)) : totalSeconds
                let progress = min(1, max(0, 1 - (remaining / max(1, totalSeconds))))
                let briefing = PlanMath.breakEndBriefing(
                    for: liveTask,
                    state: model.state,
                    tasks: model.tasks,
                    studiedSecondsToday: Int(model.todayStudySeconds),
                    cardsDue: model.cards.total,
                    now: context.date
                )

                VStack(spacing: AmgiSpacing.xl) {
                    HStack(spacing: AmgiSpacing.sm) {
                        Label("BREAK STAND", systemImage: "cup.and.saucer.fill")
                            .amgiFont(.micro, .monospaced)
                            .foregroundStyle(FocusStyle.breakTeal)
                            .padding(.horizontal, AmgiSpacing.md)
                            .padding(.vertical, AmgiSpacing.xs + 2)
                            .background(
                                Capsule()
                                    .fill(palette.surfaceElevated)
                                    .overlay(Capsule().strokeBorder(palette.border, lineWidth: 1))
                            )

                        Spacer()

                        if let days = briefing.daysUntilExam {
                            Text("\(days)d to \(briefing.examName)")
                                .amgiFont(.captionBold)
                                .foregroundStyle(palette.textSecondary)
                        }

                        Button {
                            showEditSheet = true
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .amgiFont(.captionBold)
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 36, height: 36)
                                .background(
                                    Circle()
                                        .fill(palette.surfaceElevated)
                                        .overlay(Circle().strokeBorder(palette.border, lineWidth: 1))
                                )
                        }
                        .accessibilityLabel("Edit Break Time")

                        Button {
                            coordinator.closeStand()
                        } label: {
                            Image(systemName: "xmark")
                                .amgiFont(.captionBold)
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 36, height: 36)
                                .background(
                                    Circle()
                                        .fill(palette.surfaceElevated)
                                        .overlay(Circle().strokeBorder(palette.border, lineWidth: 1))
                                )
                        }
                        .accessibilityLabel("Close Break Stand")
                    }
                    .padding(.horizontal, AmgiSpacing.xl)
                    .padding(.top, AmgiSpacing.md)

                    Spacer(minLength: 0)

                    ZStack {
                        Circle()
                            .stroke(palette.border.opacity(0.45), lineWidth: 14)
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(
                                FocusStyle.breakTeal,
                                style: StrokeStyle(lineWidth: 14, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))

                        VStack(spacing: AmgiSpacing.sm) {
                            Text(liveTask.title)
                                .amgiFont(.captionBold)
                                .foregroundStyle(palette.textSecondary)

                            Text(formatRemaining(remaining))
                                .amgiFont(size: 56, weight: .bold, tracking: -1.5, relativeTo: .largeTitle)
                                .monospacedDigit()
                                .foregroundStyle(palette.textPrimary)

                            Text(isStarted
                                ? "Until \(endDate.formatted(date: .omitted, time: .shortened))"
                                : "Starts when you tap Start Break")
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textTertiary)
                        }
                    }
                    .frame(width: 264, height: 264)

                    if briefing.totalPlannedTasksCount > 0 {
                        HStack(spacing: AmgiSpacing.sm) {
                            Text("\(briefing.completedTasksCount) of \(briefing.totalPlannedTasksCount) tasks complete")
                                .amgiFont(.captionBold)
                                .foregroundStyle(palette.positive)
                            Text("·")
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textTertiary)
                            Text(briefing.headline)
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, AmgiSpacing.lg)
                    }

                    if let next = briefing.nextTask {
                        HStack(spacing: AmgiSpacing.md) {
                            VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
                                Text("UP NEXT AFTER BREAK")
                                    .amgiFont(.micro, .monospaced)
                                    .foregroundStyle(palette.accent)
                                Text(next.title)
                                    .amgiFont(.bodyEmphasis)
                                    .foregroundStyle(palette.textPrimary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: AmgiSpacing.sm)
                            Text("\(next.durationMinutes ?? PlanTask.defaultDuration)m")
                                .amgiFont(.captionBold, .monospaced)
                                .foregroundStyle(palette.textSecondary)
                        }
                        .padding(AmgiSpacing.lg)
                        .frame(maxWidth: 520)
                        .background(
                            RoundedRectangle(cornerRadius: AmgiRadius.hero, style: .continuous)
                                .fill(palette.surface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: AmgiRadius.hero, style: .continuous)
                                        .strokeBorder(palette.border, lineWidth: 1)
                                )
                        )
                        .padding(.horizontal, AmgiSpacing.lg)
                    }

                    Spacer(minLength: 0)

                    if isStarted {
                        HStack(spacing: AmgiSpacing.md) {
                            Button {
                                Task { await model.snoozeBreak(taskID: liveTask.id, minutes: 5) }
                            } label: {
                                Label("+5 min", systemImage: "plus.circle")
                                    .amgiFont(.bodyEmphasis)
                            }
                            .buttonStyle(.bordered)
                            .tint(palette.textPrimary)
                            .controlSize(.large)

                            Button {
                                coordinator.triggerAlarm(forTaskID: liveTask.id, now: endDate)
                            } label: {
                                Text("End Break Now")
                                    .amgiFont(.bodyEmphasis)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.accent)
                            .controlSize(.large)
                        }
                        .padding(.bottom, AmgiSpacing.xl)
                    } else {
                        Button {
                            Task { await model.startBreak(taskID: liveTask.id) }
                        } label: {
                            Label("Start Break", systemImage: "play.fill")
                                .amgiFont(.bodyEmphasis)
                                .frame(minWidth: 180)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(FocusStyle.breakTeal)
                        .controlSize(.large)
                        .padding(.bottom, AmgiSpacing.xl)
                    }
                }
                .task(id: isStarted && remaining <= 0) {
                    if isStarted && remaining <= 0 {
                        coordinator.triggerAlarm(forTaskID: liveTask.id, now: Date())
                    }
                }
            }
        }
        .sheet(isPresented: $showEditSheet) {
            NavigationStack {
                TaskComposerView(model: model, target: .edit(liveTask))
            }
            .presentationDetents([.large])
        }
        .onAppear {
            #if canImport(UIKit) && !os(watchOS)
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
        }
        .onDisappear {
            #if canImport(UIKit) && !os(watchOS)
            UIApplication.shared.isIdleTimerDisabled = false
            #endif
        }
    }

    private func formatRemaining(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}
