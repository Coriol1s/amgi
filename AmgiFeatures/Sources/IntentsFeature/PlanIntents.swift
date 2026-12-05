//
//  PlanIntents.swift
//  IntentsFeature
//
//  Shortcuts actions for the Plan tab. They run headless inside the app's
//  process, so the close-Marrow automation, Siri and Back Tap can mark the
//  next chapter without opening Vitals.
//

public import AppCore
import AppShared
public import AppIntents
public import Foundation

/// "Mark video watched in Vitals" — ticks the next unwatched chapter.
public struct MarkVideoWatchedIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Mark Video Watched"
    public static let description = IntentDescription(
        "Marks the next unwatched chapter's video as watched. With Ask First on, it asks before marking — useful in an automation that runs when you close your video app.",
        categoryName: "Plan"
    )
    public static let openAppWhenRun = false

    @Parameter(title: "Ask First", default: true)
    public var askFirst: Bool

    public static var parameterSummary: some ParameterSummary {
        Summary("Mark the next video watched") {
            \.$askFirst
        }
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let state = try await PlanRepository.load()
        guard let next = PlanMath.next(in: state, preferring: .video) else {
            return .result(dialog: "Every video in your plan is already marked watched.")
        }
        if askFirst {
            try await requestConfirmation(result: .result(dialog: "Finished \(next.chapterName)?"))
        }
        _ = try await PlanRepository.setDone(.video, chapterID: next.chapterID, done: true)
        var updated = state
        updated.progress[next.chapterID].set(.video, done: true)
        PlanRepository.writeWidgetSnapshot(updated)
        let after = PlanMath.next(in: updated, preferring: .video)
        if let after {
            return .result(dialog: "Marked \(next.chapterName). Next up: \(after.chapterName).")
        }
        return .result(dialog: "Marked \(next.chapterName). That was the last video in your plan!")
    }
}

/// "Log QBank in Vitals" — records the QBank for the next chapter whose video
/// is watched but QBank isn't, with an optional score.
public struct LogQBankIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Log QBank"
    public static let description = IntentDescription(
        "Marks the QBank done for the next chapter you've watched but not yet practised, with an optional score.",
        categoryName: "Plan"
    )
    public static let openAppWhenRun = false

    @Parameter(title: "Correct")
    public var correct: Int?

    @Parameter(title: "Questions")
    public var total: Int?

    public static var parameterSummary: some ParameterSummary {
        Summary("Log QBank with \(\.$correct) out of \(\.$total)")
    }

    public static func validatedResult(correct: Int?, total: Int?) -> QBankResult? {
        guard let correct, let total, total > 0, correct >= 0, correct <= total else { return nil }
        return QBankResult(correct: correct, total: total)
    }

    public static func applyResult(to state: PlanState, chapterID: String, result: QBankResult?, at date: Date = Date()) -> PlanState {
        var updated = state
        updated.progress[chapterID].set(.qbank, done: true, at: date)
        updated.progress[chapterID].qbankResult = result
        return updated
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let state = try await PlanRepository.load()
        guard let next = PlanMath.next(in: state, preferring: .qbank) else {
            return .result(dialog: "No QBank is waiting: mark a video watched first.")
        }
        let result = Self.validatedResult(correct: correct, total: total)
        _ = try await PlanRepository.setDone(.qbank, chapterID: next.chapterID, done: true, result: result)
        let updated = Self.applyResult(to: state, chapterID: next.chapterID, result: result)
        PlanRepository.writeWidgetSnapshot(updated)
        if let result {
            return .result(dialog: "Logged \(next.chapterName): \(result.correct) of \(result.total).")
        }
        return .result(dialog: "Logged the QBank for \(next.chapterName).")
    }
}

/// "How many days until my exam in Vitals".
public struct ExamCountdownIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Days Until Exam"
    public static let description = IntentDescription("Reports how many days are left until your exam.", categoryName: "Plan")
    public static let openAppWhenRun = false

    public func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let state = try await PlanRepository.load()
        guard let days = PlanMath.daysUntilExam(state.settings) else {
            return .result(value: 0, dialog: "Set your exam date in the Plan tab first.")
        }
        return .result(value: days, dialog: "\(days) days until \(state.settings.examName).")
    }
}

/// "Marrow Closed" — for a "When Marrow is closed" automation. If a video
/// or QBank timer is running on this device, it posts the "Closed Marrow?"
/// notification (Mark Watched / Log Score / Keep Running); otherwise it does
/// nothing, so leaving Marrow without a timer running stays quiet.
public struct MarrowClosedIntent: AppIntent {
    public init() {}

    public static let title: LocalizedStringResource = "Marrow Closed"
    public static let description = IntentDescription(
        "Use in an automation that runs when you close Marrow. If a Vitals video or QBank timer is running, Vitals asks whether you finished, so the timer never keeps running by mistake.",
        categoryName: "Plan"
    )
    public static let openAppWhenRun = false

    public func perform() async throws -> some IntentResult {
        await FocusMarrowCheck.run()
        return .result()
    }
}
