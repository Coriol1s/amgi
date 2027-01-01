//
//  RewardCenter.swift
//  PlanFeature
//
//  Decides what finishing something earns: a pop and a heartbeat for every
//  task, a banner for a chapter, a card after a timer and a full screen for
//  a day, system or subject. Only things finished on this device by hand get
//  here; changes that arrive by sync never do.
//

package import AppCore
import Foundation
import Observation
import SwiftUI
import Theme
import UIKit

/// The newest tick, so the row showing it can pop.
struct RewardTick: Equatable {
    var id = UUID()
    var key: String
}

/// The banner that drops in over any screen.
struct RewardBanner: Equatable {
    var id = UUID()
    var title: String
    var subtitle: String
    var note: String?
    var done: Int = 0
    var total: Int = 0
    var color: Color
    /// A system, subject or day rather than one chapter.
    var isBig = false
}

/// The card after a study timer.
struct RewardTimerCard: Identifiable {
    enum Next {
        case task(PlanTask)
        case chapterItem(chapterID: String, kind: PlanItemKind, title: String)

        var title: String {
            switch self {
            case .task(let task): task.title
            case .chapterItem(_, _, let title): title
            }
        }
    }

    var id = UUID()
    var title: String
    var subtitle: String
    var note: String?
    var color: Color
    var ringDone: Int
    var ringTotal: Int
    var ringLabel: String
    /// Whether this session moved the ring by one.
    var ringMoved: Bool
    var sessionSeconds: TimeInterval
    var minutesEarly: Int?
    var todaySeconds: TimeInterval
    var next: Next?
    /// The full list of choices, behind "More options".
    var prompt: FocusNextUpPrompt?
    var isSample = false
}

/// The full screen for a finished day, system or subject.
struct RewardFinale: Identifiable {
    struct Stat: Identifiable {
        var value: String
        var label: String
        var id: String { label }
    }

    var id = UUID()
    var title: String
    var subtitle: String
    var beats: Int
    var stats: [Stat]
    var colors: [Color]
    var button: String
    /// Medicine's body map, with the organs just finished.
    var map: BodyMap?
    var organs: Set<BodySystem> = []
}

/// What finishing one thing changed.
struct RewardOutcome {
    var pulse: (done: Int, total: Int)
    var dayDone = false
    var level: RewardLevel?
    var finishedID = ""
    var chapterName = ""
    var systemName = ""
    var subjectName = ""
    var system: (done: Int, total: Int) = (0, 0)
    var payoff: String?
    var color: Color
}

@Observable
@MainActor
package final class RewardCenter {
    package static let shared = RewardCenter()

    package enum Sample { case task, timer, chapter, day }

    package var settings = RewardSettings.load() {
        didSet { if settings != oldValue { settings.save() } }
    }
    private(set) var tick: RewardTick?
    private(set) var banner: RewardBanner?
    private(set) var card: RewardTimerCard?
    private(set) var finale: RewardFinale?

    /// Where the banner is, so touches around it reach the app underneath.
    @ObservationIgnored var bannerFrame: CGRect = .zero

    /// A timer being finished: its parts are collected into one card instead of
    /// being rewarded one by one.
    private struct Draft {
        var reward: PendingReward
        var prompt: FocusNextUpPrompt?
        var outcome: RewardOutcome?
        var finale: RewardFinale?
    }

    @ObservationIgnored private var draft: Draft?
    @ObservationIgnored private var queuedFinale: RewardFinale?
    @ObservationIgnored private var afterFinale: (() -> Void)?
    @ObservationIgnored private var sampleStep = 0
    @ObservationIgnored private let feedback = RewardFeedback()

    private init() {}

    package var supportsVibration: Bool { feedback.supportsVibration }
    package static let sampleKey = "sample"

    private var plan: PlanModel { PlanModel.shared }
    private var inBackground: Bool { UIApplication.shared.applicationState == .background }

    // MARK: - Something was finished

    /// `before` is the progress just before `item` was ticked.
    func completed(_ item: PendingReward, before: PlanProgress) {
        guard settings.isOn else { return }
        guard !inBackground else {
            // A timer being finished waits as a whole, in `endTimer`.
            if draft == nil { PendingRewards.append(item) }
            return
        }
        guard claim(item.key) else { return }
        let outcome = evaluate(item, before: before)
        let finale = makeFinale(outcome)
        if draft != nil {
            if draft?.outcome?.level == nil { draft?.outcome = outcome }
            if let finale { draft?.finale = finale }
            return
        }
        tick = RewardTick(key: item.key)
        feedback.play(.tick(outcome.pulse.done - 1), settings: settings)
        // The row's own pop comes first.
        if let finale {
            show(finale, after: .milliseconds(850))
        } else if let banner = makeBanner(outcome) {
            show(banner, after: .milliseconds(450))
        }
    }

    private func claim(_ key: String) -> Bool {
        var ledger = RewardLedger.load()
        guard ledger.claim(key, on: plan.wrapUpDay) else { return false }
        ledger.save()
        return true
    }

    private func evaluate(_ item: PendingReward, before: PlanProgress) -> RewardOutcome {
        let pulse = plan.rewardPulse
        var outcome = RewardOutcome(pulse: pulse, color: plan.rewardColor(for: item))
        // One task isn't a day's work.
        outcome.dayDone = pulse.total > 1 && pulse.done == pulse.total && claim(RewardKey.day)

        let state = plan.state
        if let id = item.chapterID, let location = state.syllabus.location(of: id) {
            outcome.chapterName = location.chapter.name
            outcome.systemName = location.system.name
            outcome.subjectName = location.subject.name
            outcome.system = RewardMath.systemTally(location.system, in: location.subject, progress: state.progress)
            outcome.payoff = RewardMath.payoff(subjectID: location.subject.id, before: before, state: state)
            if state.settings.celebrations,
               let level = RewardMath.finished(chapterID: id, before: before, after: state.progress, in: state.syllabus) {
                let finishedID = switch level {
                case .chapter: id
                case .system: location.system.id
                case .subject: location.subject.id
                }
                if claim(RewardKey.finished(level, finishedID)) {
                    outcome.level = level
                    outcome.finishedID = finishedID
                }
            }
        } else if let id = item.moduleID, let location = state.syllabus.qbankLocation(of: id) {
            outcome.subjectName = location.subject.name
            outcome.payoff = RewardMath.payoff(subjectID: location.subject.id, before: before, state: state)
            if state.settings.celebrations,
               RewardMath.isSubjectDone(location.subject, progress: state.progress),
               !RewardMath.isSubjectDone(location.subject, progress: before),
               claim(RewardKey.finished(.subject, location.subject.id)) {
                outcome.level = .subject
                outcome.finishedID = location.subject.id
            }
        }
        return outcome
    }

    private func makeBanner(_ outcome: RewardOutcome) -> RewardBanner? {
        switch outcome.level {
        case .chapter:
            return RewardBanner(
                title: "Chapter done",
                subtitle: outcome.chapterName,
                note: [outcome.system.total > 1 ? "\(outcome.systemName) \(outcome.system.done) of \(outcome.system.total)" : nil, outcome.payoff]
                    .compactMap { $0 }.joined(separator: " · "),
                done: outcome.system.done,
                total: outcome.system.total,
                color: outcome.color
            )
        case .system:
            return RewardBanner(title: "System complete", subtitle: outcome.systemName, note: outcome.payoff, done: outcome.system.done, total: outcome.system.total, color: outcome.color, isBig: true)
        case .subject:
            return RewardBanner(title: "Subject complete", subtitle: outcome.subjectName, color: outcome.color, isBig: true)
        case nil:
            guard outcome.dayDone else { return nil }
            return RewardBanner(title: "Day complete", subtitle: "Everything you planned is done", done: outcome.pulse.done, total: outcome.pulse.total, color: outcome.color, isBig: true)
        }
    }

    private func makeFinale(_ outcome: RewardOutcome) -> RewardFinale? {
        guard settings.showsFinale else { return nil }
        if outcome.dayDone {
            let also: String? = switch outcome.level {
            case .subject: "\(outcome.subjectName) is finished too."
            case .system: "\(outcome.systemName) is finished too."
            default: nil
            }
            return dayFinale(extra: also)
        }
        let map = BodyMap(state: plan.state).flatMap { $0.subjectName == outcome.subjectName ? $0 : nil }
        switch outcome.level {
        case .system:
            let organ = map?.organ(ofSystem: outcome.finishedID)
            return RewardFinale(
                title: "\(outcome.systemName) complete",
                subtitle: "Every chapter in the system is done.",
                beats: min(14, outcome.system.total),
                stats: [RewardFinale.Stat(value: "\(outcome.system.total)", label: "chapters")],
                colors: [organ?.color ?? outcome.color, FocusStyle.ecgRed],
                button: "Keep going",
                map: organ == nil ? nil : map,
                organs: organ.map { [$0] } ?? []
            )
        case .subject:
            let chapters = plan.state.syllabus.subjects.first { $0.id == outcome.finishedID }?.chapters.count ?? 0
            return RewardFinale(
                title: "\(outcome.subjectName) complete",
                subtitle: "The whole subject is done.",
                beats: 14,
                stats: [
                    RewardFinale.Stat(value: "\(chapters)", label: "chapters"),
                    RewardFinale.Stat(value: plan.overallFraction.percentText, label: "of the syllabus"),
                ],
                colors: [outcome.color, FocusStyle.ecgRed],
                button: "Keep going",
                map: map,
                organs: map.map { Set($0.entries.keys) } ?? []
            )
        default:
            return nil
        }
    }

    private func dayFinale(extra: String?) -> RewardFinale {
        let tasks = plan.rewardPulse.done
        let chapters = plan.rewardChaptersToday
        var stats = [RewardFinale.Stat(value: "\(tasks)", label: tasks == 1 ? "task" : "tasks")]
        if plan.todayStudySeconds >= 60 {
            stats.append(RewardFinale.Stat(value: FocusFormat.duration(plan.todayStudySeconds), label: "studied"))
        }
        if chapters > 0 {
            stats.append(RewardFinale.Stat(value: "\(chapters)", label: chapters == 1 ? "chapter done" : "chapters done"))
        }
        return RewardFinale(
            title: "Day complete",
            subtitle: extra ?? "Everything you planned is done.",
            beats: min(14, tasks),
            stats: stats,
            colors: plan.rewardDayColors,
            button: "Done for today"
        )
    }

    // MARK: - After a study timer

    /// Starts collecting a finished timer's rewards into one card. Does nothing when the card
    /// is switched off, so each part is rewarded as an ordinary tick.
    func beginTimer(_ focus: ActiveFocus, seconds: TimeInterval) {
        guard settings.showsTimerCard, draft == nil else { return }
        draft = Draft(reward: PendingReward(focus: focus, seconds: seconds))
    }

    /// Takes the "What's next?" choices for the card. False when no card is coming.
    func hold(_ prompt: FocusNextUpPrompt) -> Bool {
        guard draft != nil, !inBackground else { return false }
        draft?.prompt = prompt
        return true
    }

    func endTimer() {
        guard let finished = draft else { return }
        draft = nil
        guard !inBackground else {
            PendingRewards.append(finished.reward)
            return
        }
        queuedFinale = finished.finale
        show(makeCard(finished.reward, outcome: finished.outcome, prompt: finished.prompt))
    }

    private func makeCard(_ reward: PendingReward, outcome: RewardOutcome?, prompt: FocusNextUpPrompt?) -> RewardTimerCard {
        let ring = plan.rewardRing(for: reward)
        let what: String = switch reward.kind {
        case .video: "Video watched"
        case .qbank: "QBank done"
        case .flashcards: "Flashcards revised"
        default: "Done"
        }
        var subtitle = what
        if let outcome {
            switch outcome.level {
            case .chapter where outcome.system.total > 1:
                subtitle = "Chapter done · \(outcome.systemName) \(outcome.system.done) of \(outcome.system.total)"
            case .chapter: subtitle = "Chapter done"
            case .system: subtitle = "\(outcome.systemName) complete"
            case .subject: subtitle = "\(outcome.subjectName) complete"
            case nil: break
            }
        }
        let studied = reward.sessionSeconds ?? 0
        return RewardTimerCard(
            title: reward.title,
            subtitle: subtitle,
            note: outcome?.payoff,
            color: plan.rewardColor(for: reward),
            ringDone: ring.done,
            ringTotal: ring.total,
            ringLabel: ring.label,
            ringMoved: outcome != nil,
            sessionSeconds: studied,
            minutesEarly: RewardMath.minutesEarly(planned: reward.plannedSeconds, studied: studied),
            todaySeconds: max(studied, plan.todayStudySeconds),
            next: plan.rewardNext(after: reward, prompt: prompt),
            prompt: prompt
        )
    }

    // MARK: - Finished while the app was closed

    /// Shows what was ticked on a widget, the Lock Screen or a notification. Call once the
    /// plan has loaded those ticks.
    package func presentPending() async {
        guard !inBackground, draft == nil else { return }
        guard !PendingRewards.load().isEmpty else { return }
        await plan.ensureStateLoaded()
        await plan.refreshTodayStudySeconds()
        let items = PendingRewards.take()
        guard settings.isOn, !items.isEmpty else { return }

        var before = plan.state.progress
        for item in items {
            if let id = item.chapterID, let kind = item.kind { before[id].set(kind, done: false) }
            if let id = item.moduleID { before[qbankModule: id] = QBankModuleProgress() }
        }
        let fresh = items.filter { claim($0.key) }
        let outcomes = fresh.map { evaluate($0, before: before) }
        // The day can only be finished by one of them, and the biggest chapter result wins.
        var best = outcomes.first { $0.level == .subject } ?? outcomes.first { $0.level == .system }
            ?? outcomes.first { $0.level == .chapter } ?? outcomes.last
        if outcomes.contains(where: \.dayDone) { best?.dayDone = true }
        let finale = best.flatMap { makeFinale($0) }

        if settings.showsTimerCard, let session = items.last(where: { $0.sessionSeconds != nil }) {
            let index = fresh.firstIndex(of: session)
            queuedFinale = finale
            // The "What's next?" sheet that was waiting moves behind the card.
            let prompt = FocusModel.shared.nextUpPrompt
            FocusModel.shared.nextUpPrompt = nil
            show(makeCard(session, outcome: index.map { outcomes[$0] }, prompt: prompt))
        } else if let finale {
            show(finale, after: .milliseconds(400))
        } else if let best {
            let banner = makeBanner(best) ?? RewardBanner(
                title: fresh.count == 1 ? "Task done" : "\(fresh.count) tasks done",
                subtitle: fresh.count == 1 ? fresh[0].title : "Ticked while Vitals was closed",
                note: best.payoff,
                done: best.pulse.done,
                total: best.pulse.total,
                color: best.color
            )
            show(banner, after: .milliseconds(400))
        }
    }

    // MARK: - Showing and dismissing

    private func show(_ new: RewardBanner, after delay: Duration = .zero) {
        Task {
            try? await Task.sleep(for: delay)
            guard card == nil, finale == nil, await openWindow() else { return }
            withAnimation(AmgiMotion.momentum) { banner = new }
            feedback.play(.chapter, settings: settings)
            UIAccessibility.post(notification: .announcement, argument: "\(new.title). \(new.subtitle)")
            try? await Task.sleep(for: .seconds(new.isBig ? 4 : 3))
            if banner?.id == new.id { dismissBanner() }
        }
    }

    private func show(_ new: RewardTimerCard) {
        Task {
            guard await openWindow() else {
                FocusModel.shared.nextUpPrompt = new.prompt
                queuedFinale = nil
                return
            }
            withAnimation(AmgiMotion.standard) {
                banner = nil
                card = new
            }
            feedback.play(.timer, settings: settings)
        }
    }

    private func show(_ new: RewardFinale, after delay: Duration = .zero) {
        Task {
            try? await Task.sleep(for: delay)
            guard await openWindow() else {
                runAfterFinale()
                return
            }
            withAnimation(AmgiMotion.standard) {
                banner = nil
                finale = new
            }
            feedback.play(.finale, settings: settings)
        }
    }

    /// Puts the window up empty first, so what appears in it animates in.
    private func openWindow() async -> Bool {
        guard RewardWindow.open() else { return false }
        try? await Task.sleep(for: .milliseconds(40))
        return true
    }

    /// True while something covers the whole screen and should take every touch.
    var isModal: Bool { card != nil || finale != nil }

    func dismissBanner() {
        withAnimation(AmgiMotion.standard) { banner = nil }
        closeWindowWhenEmpty()
    }

    /// Closes the card, shows a waiting finale, then does `action`.
    func dismissCard(then action: (() -> Void)? = nil) {
        withAnimation(AmgiMotion.standard) { card = nil }
        if let queued = queuedFinale {
            queuedFinale = nil
            afterFinale = action
            show(queued, after: .milliseconds(250))
        } else {
            closeWindowWhenEmpty()
            action?()
        }
    }

    func dismissFinale() {
        withAnimation(AmgiMotion.standard) { finale = nil }
        closeWindowWhenEmpty()
        runAfterFinale()
    }

    private func runAfterFinale() {
        let action = afterFinale
        afterFinale = nil
        action?()
    }

    private func closeWindowWhenEmpty() {
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            if banner == nil, card == nil, finale == nil { RewardWindow.close() }
        }
    }

    // MARK: - Card buttons

    func startNext(_ card: RewardTimerCard) {
        guard let next = card.next else { return dismissCard() }
        dismissCard {
            Task {
                switch next {
                case .task(let task):
                    await FocusModel.shared.start(task)
                case .chapterItem(let chapterID, let kind, _):
                    await FocusModel.shared.startChainedItem(
                        chapterID: chapterID,
                        kind: kind,
                        durationMinutes: PlanModel.shared.defaultDurationMinutes(for: chapterID, kind: kind)
                    )
                }
            }
        }
    }

    func takeBreak(_ card: RewardTimerCard) {
        dismissCard {
            Task {
                await FocusModel.shared.startBreak(
                    minutes: PlanModel.shared.state.settings.defaultBreakMinutes,
                    afterChapterID: card.prompt?.chapterID,
                    afterTitle: card.prompt?.completedTitle
                )
            }
        }
    }

    func moreOptions(_ card: RewardTimerCard) {
        dismissCard { FocusModel.shared.nextUpPrompt = card.prompt }
    }

    // MARK: - Try them

    /// Plays one reward with made-up numbers, from Settings. Nothing is saved.
    package func play(_ sample: Sample) {
        let color = FocusStyle.ecgRed
        switch sample {
        case .task:
            tick = RewardTick(key: Self.sampleKey)
            feedback.play(.tick(sampleStep), settings: settings)
            sampleStep = (sampleStep + 1) % 8
        case .timer:
            show(RewardTimerCard(
                title: "Thyroid disorders", subtitle: "Chapter done · Endocrine 5 of 8", note: "Medicine 64% → 65%",
                color: color, ringDone: 39, ringTotal: 60, ringLabel: "Medicine videos", ringMoved: true,
                sessionSeconds: 52 * 60, minutesEarly: 8, todaySeconds: 200 * 60, isSample: true
            ))
        case .chapter:
            show(RewardBanner(
                title: "Chapter done", subtitle: "Thyroid disorders", note: "Endocrine 5 of 8 · Medicine 64% → 65%",
                done: 5, total: 8, color: color
            ))
        case .day:
            show(RewardFinale(
                title: "Day complete", subtitle: "Everything you planned is done.", beats: 5,
                stats: [
                    RewardFinale.Stat(value: "5", label: "tasks"),
                    RewardFinale.Stat(value: "5h 10m", label: "studied"),
                    RewardFinale.Stat(value: "1", label: "chapter done"),
                ],
                colors: [color, FocusStyle.actionBlue, FocusStyle.breakTeal],
                button: "Done for today"
            ))
        }
    }
}

// MARK: - What the plan knows

extension PlanModel {
    /// Everything that counts for today: what's planned, plus anything else finished since the
    /// study day began, such as an overdue task.
    private var rewardTasks: [PlanTask] {
        let today = todayTasks.filter { !$0.isBreak }
        let seen = Set(today.map(\.id))
        let window = wrapUpWindow
        let extra = tasks.tasks.filter { task in
            guard !task.isBreak, !seen.contains(task.id),
                  let date = RewardMath.finishedAt(task, progress: state.progress)
            else { return false }
            return window.contains(date)
        }
        return today + extra
    }

    var rewardPulse: (done: Int, total: Int) {
        let list = rewardTasks
        return (list.filter { isDone($0) }.count, list.count)
    }

    var rewardDayColors: [Color] {
        var hexes: [String] = []
        for task in rewardTasks {
            if let hex = tag(for: task)?.colorHex, !hexes.contains(hex) { hexes.append(hex) }
        }
        return [FocusStyle.ecgRed] + hexes.compactMap { color(hex: $0) }
    }

    var rewardChaptersToday: Int {
        let window = wrapUpWindow
        return state.syllabus.subjects.reduce(0) { sum, subject in
            sum + subject.chapters.filter { chapter in
                let p = state.progress[chapter.id]
                let date = subject.usesIndependentQBank ? p.video : p.completedAt
                return date.map(window.contains) ?? false
            }.count
        }
    }

    func rewardColor(for item: PendingReward) -> Color {
        if let own = color(hex: item.colorHex) { return own }
        let name = item.subjectName
            ?? item.chapterID.flatMap { state.syllabus.location(of: $0)?.subject.name }
            ?? item.moduleID.flatMap { state.syllabus.qbankLocation(of: $0)?.subject.name }
        return name.flatMap { color(for: subjectTags.tag(forSubjectName: $0)) } ?? FocusStyle.ecgRed
    }

    /// The ring a finished session fills: its subject's videos or QBanks, or today's tasks.
    func rewardRing(for reward: PendingReward) -> (done: Int, total: Int, label: String) {
        if let id = reward.chapterID, let subject = state.syllabus.location(of: id)?.subject {
            let tally = PlanMath.tally(subject.chapters, progress: state.progress)
            if reward.kind == .video { return (tally.videos, tally.chapters, "\(subject.name) videos") }
            if reward.kind == .qbank {
                guard subject.usesIndependentQBank else { return (tally.qbanks, tally.chapters, "\(subject.name) QBanks") }
                let qbanks = PlanMath.qbankTally(for: subject, progress: state.progress)
                return (qbanks.modulesDone, qbanks.modulesTotal, "\(subject.name) QBanks")
            }
        }
        let pulse = rewardPulse
        return (pulse.done, pulse.total, "today's tasks")
    }

    /// The next planned task today, else the next step in the chapter.
    func rewardNext(after reward: PendingReward, prompt: FocusNextUpPrompt?) -> RewardTimerCard.Next? {
        let open = todayTasks.filter { !$0.isBreak && !isDone($0) && $0.id != reward.taskID }
        if let task = open.min(by: { ($0.startMinutes ?? Int.max) < ($1.startMinutes ?? Int.max) }) {
            return .task(task)
        }
        guard let prompt else { return nil }
        if let kind = prompt.remainingKinds.first {
            return .chapterItem(chapterID: prompt.chapterID, kind: kind, title: kind.title)
        }
        guard let id = prompt.nextChapterID else { return nil }
        return .chapterItem(chapterID: id, kind: .video, title: prompt.nextChapterName ?? "Next chapter")
    }

    /// True for the only task left today, when there was more than one.
    func isLastLeft(_ task: PlanTask) -> Bool {
        guard RewardCenter.shared.settings.isOn, !task.isBreak, !isDone(task), let day = task.day,
              day.timeIntervalSince(wrapUpDay) < 2 * 86_400
        else { return false }
        let list = rewardTasks
        guard list.count > 1 else { return false }
        let open = list.filter { !isDone($0) }
        return open.count == 1 && open[0].id == task.id
    }

    /// Builds the reward for a task or syllabus item ticked by hand.
    func rewardItem(chapterID: String, kind: PlanItemKind) -> PendingReward {
        let location = state.syllabus.location(of: chapterID)
        return PendingReward(
            title: PlanTask.chapterTitle(location?.chapter.name ?? "Chapter", kind: kind),
            chapterID: chapterID,
            kind: kind,
            subjectName: location?.subject.name
        )
    }
}
