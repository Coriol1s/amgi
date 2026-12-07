//
//  PaceCalculatorSheet.swift
//  PlanFeature
//
//  Interactive two-way Pace & Timeframe Calculator for remaining video hours,
//  optional QBank + Flashcards, and study days per week.
//

import AppCore
import AppShared
import SwiftUI
import Theme
import UI

struct PaceCalculatorSheet: View {
    let model: PlanModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var targetDate = Date()
    @State private var studyDaysPerWeek = 7
    @State private var includeQBank = true
    @State private var includeFlashcards = true
    @State private var qbankMinutes = 25
    @State private var flashcardsMinutes = 30
    @State private var sliderDailyHours = 6.0
    @State private var populated = false
    @State private var syncingFromSlider = false

    private var today: Date { Calendar.current.startOfDay(for: Date()) }

    private var maxTargetDate: Date {
        if let exam = model.state.settings.examDate, exam > today {
            return exam
        }
        return Calendar.current.date(byAdding: .year, value: 3, to: today) ?? today
    }

    private var projection: TimeframeProjection {
        PlanMath.timeframeProjection(
            state: model.state,
            targetDate: targetDate,
            studyDaysPerWeek: studyDaysPerWeek,
            includeQBank: includeQBank,
            includeFlashcards: includeFlashcards,
            qbankMinutesPerChapter: qbankMinutes,
            flashcardsMinutesPerDay: flashcardsMinutes,
            studiedTodaySeconds: model.todayStudySeconds
        )
    }

    private var workload: VideoWorkload { model.videoWorkload }

    var body: some View {
        ScrollView {
            VStack(spacing: AmgiSpacing.lg) {
                summaryCard
                dailyHoursCard
                timeframeCard
                workloadOptionsCard
                saveButton
            }
            .padding(AmgiSpacing.lg)
        }
        .background(palette.background)
        .navigationTitle("Pace & Timeframe")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }
            }
        }
        .onAppear(perform: loadFromSettings)
    }

    // MARK: - Cards

    private var summaryCard: some View {
        let proj = projection
        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
                        Text("DAILY PACE REQUIRED")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                        Text(hoursMinutesText(proj.requiredDailyMinutes))
                            .amgiFont(size: 36, weight: .bold, tracking: -1, relativeTo: .largeTitle)
                            .monospacedDigit()
                            .foregroundStyle(palette.accent)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: AmgiSpacing.xxs) {
                        Text("Study days left")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                        Text("\(proj.studyDaysLeft)")
                            .amgiFont(.cardTitle, .monospacedDigits)
                            .foregroundStyle(palette.textPrimary)
                    }
                }

                if proj.doneTodayMinutes > 0 {
                    HStack {
                        Text("Done today: \(hoursMinutesText(proj.doneTodayMinutes))")
                            .foregroundStyle(palette.positive)
                        Spacer()
                        Text("Left today: \(hoursMinutesText(proj.leftTodayMinutes))")
                            .foregroundStyle(palette.textPrimary)
                    }
                    .amgiFont(.captionBold, .monospacedDigits)
                }

                Divider()

                HStack(spacing: AmgiSpacing.md) {
                    breakdownItem(
                        title: "Videos left",
                        value: hoursMinutesText(proj.remainingVideoMinutes),
                        detail: "\(workload.remainingChapters) ch"
                    )
                    if includeQBank {
                        breakdownItem(
                            title: "QBanks left",
                            value: hoursMinutesText(proj.remainingQBankMinutes),
                            detail: "\(proj.remainingQBankChapters) ch"
                        )
                    }
                    if includeFlashcards {
                        breakdownItem(
                            title: "Cards daily",
                            value: hoursMinutesText(proj.flashcardsDailyMinutes),
                            detail: "daily budget"
                        )
                    }
                }
            }
        }
    }

    private func breakdownItem(title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .amgiFont(.micro)
                .foregroundStyle(palette.textSecondary)
            Text(value)
                .amgiFont(.bodyEmphasis, .monospacedDigits)
                .foregroundStyle(palette.textPrimary)
            Text(detail)
                .amgiFont(.micro, .monospacedDigits)
                .foregroundStyle(palette.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dailyHoursCard: some View {
        AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                HStack {
                    Text("Daily study target")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Text(hoursMinutesText(Int((sliderDailyHours * 60).rounded())))
                        .amgiFont(.bodyEmphasis, .monospacedDigits)
                        .foregroundStyle(palette.accent)
                }

                Slider(value: $sliderDailyHours, in: 1.0...12.0, step: 0.25)
                    .tint(palette.accent)
                    .onChange(of: sliderDailyHours) { _, newHours in
                        guard populated else { return }
                        syncingFromSlider = true
                        let projected = PlanMath.projectedFinishDate(
                            state: model.state,
                            dailyMinutes: Int((newHours * 60).rounded()),
                            studyDaysPerWeek: studyDaysPerWeek,
                            includeQBank: includeQBank,
                            includeFlashcards: includeFlashcards,
                            qbankMinutesPerChapter: qbankMinutes,
                            flashcardsMinutesPerDay: flashcardsMinutes
                        )
                        targetDate = max(today, projected)
                        Task { @MainActor in
                            syncingFromSlider = false
                        }
                    }

                HStack {
                    Text("Projected finish: \(targetDate.formatted(date: .abbreviated, time: .omitted))")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    if let exam = model.state.settings.examDate {
                        let bufferDays = PlanMath.days(from: targetDate, to: exam)
                        Text(bufferDays >= 0 ? "\(bufferDays)d before exam" : "\(-bufferDays)d past exam")
                            .amgiFont(.captionBold, .monospacedDigits)
                            .foregroundStyle(bufferDays >= 14 ? palette.positive : palette.warning)
                    }
                }
            }
        }
    }

    private var timeframeCard: some View {
        AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                Text("Finish syllabus by")
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)

                if let exam = model.state.settings.examDate {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AmgiSpacing.xs) {
                            presetChip("1 mo before", monthsBefore: 1, exam: exam)
                            presetChip("2 mo before", monthsBefore: 2, exam: exam)
                            presetChip("3 mo before", monthsBefore: 3, exam: exam)
                        }
                    }
                }

                DatePicker(
                    "Target finish date",
                    selection: $targetDate,
                    in: today...max(today, Calendar.current.date(byAdding: .year, value: 4, to: today) ?? today),
                    displayedComponents: .date
                )
                .amgiFont(.body)
                .foregroundStyle(palette.textPrimary)
                .onChange(of: targetDate) { _, _ in
                    if !syncingFromSlider { syncSliderFromProjection() }
                }

                Divider()

                HStack {
                    Text("Study days per week")
                        .amgiFont(.body)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Stepper("\(studyDaysPerWeek) days", value: $studyDaysPerWeek, in: 1...7)
                        .amgiFont(.bodyEmphasis, .monospacedDigits)
                        .onChange(of: studyDaysPerWeek) { _, _ in
                            syncSliderFromProjection()
                        }
                }
            }
        }
    }

    private func presetChip(_ label: String, monthsBefore: Int, exam: Date) -> some View {
        let candidate = max(today, Calendar.current.date(byAdding: .month, value: -monthsBefore, to: exam) ?? today)
        let active = Calendar.current.isDate(candidate, inSameDayAs: targetDate)
        return Button {
            targetDate = candidate
            syncSliderFromProjection()
        } label: {
            Text(label)
                .amgiFont(.captionBold)
                .foregroundStyle(active ? palette.background : palette.textPrimary)
                .padding(.horizontal, AmgiSpacing.md)
                .padding(.vertical, AmgiSpacing.xs)
                .background(Capsule().fill(active ? palette.accent : palette.surfaceElevated))
        }
        .buttonStyle(.plain)
    }

    private var workloadOptionsCard: some View {
        AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                Text("Include in estimate")
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)

                Toggle("Remaining QBank questions", isOn: $includeQBank)
                    .amgiFont(.body)
                    .onChange(of: includeQBank) { _, _ in syncSliderFromProjection() }

                if includeQBank {
                    Stepper(
                        "Per chapter QBank: \(qbankMinutes) min",
                        value: $qbankMinutes,
                        in: 5...120,
                        step: 5
                    )
                    .amgiFont(.caption, .monospacedDigits)
                    .foregroundStyle(palette.textSecondary)
                    .onChange(of: qbankMinutes) { _, _ in syncSliderFromProjection() }
                }

                Divider()

                Toggle("Daily Flashcard budget", isOn: $includeFlashcards)
                    .amgiFont(.body)
                    .onChange(of: includeFlashcards) { _, _ in syncSliderFromProjection() }

                if includeFlashcards {
                    Stepper(
                        "Daily cards budget: \(flashcardsMinutes) min",
                        value: $flashcardsMinutes,
                        in: 0...240,
                        step: 5
                    )
                    .amgiFont(.caption, .monospacedDigits)
                    .foregroundStyle(palette.textSecondary)
                    .onChange(of: flashcardsMinutes) { _, _ in syncSliderFromProjection() }
                }

                Divider()

                Text(videoEstimateNote)
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            }
        }
    }

    private var videoEstimateNote: String {
        let speedText = model.state.settings.videoPlaybackSpeed.formatted(.number.precision(.fractionLength(0...2)))
        if workload.knownCount == 0 {
            return "Using default avg chapter length adjusted for \(speedText)× speed & +\(model.state.settings.videoNotesBufferPercent)% notes buffer. Import Marrow lengths from Plan › ⋯ for exact hours."
        }
        return "\(workload.knownCount) chapters use imported Marrow lengths and \(workload.estimatedCount) use your syllabus average, adjusted for \(speedText)× speed & +\(model.state.settings.videoNotesBufferPercent)% buffer."
    }

    private var saveButton: some View {
        Button {
            var updated = model.state.settings
            updated.syllabusTargetDate = targetDate
            updated.studyDaysPerWeek = studyDaysPerWeek
            updated.calculatorIncludeQBank = includeQBank
            updated.calculatorIncludeFlashcards = includeFlashcards
            updated.calculatorQBankMinutesPerChapter = qbankMinutes
            updated.calculatorFlashcardsMinutesPerDay = flashcardsMinutes
            let roundedGoal = ((Int((sliderDailyHours * 60).rounded()) + 15) / 30) * 30
            updated.dailyStudyMinutes = max(30, min(960, roundedGoal))
            Task { await model.saveSettings(updated) }
            dismiss()
        } label: {
            Text("Use as Daily Goal & Save")
                .amgiFont(.bodyEmphasis)
                .foregroundStyle(palette.background)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Capsule().fill(palette.accent))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private func loadFromSettings() {
        let s = model.state.settings
        studyDaysPerWeek = s.studyDaysPerWeek
        includeQBank = s.calculatorIncludeQBank
        includeFlashcards = s.calculatorIncludeFlashcards
        qbankMinutes = s.calculatorQBankMinutesPerChapter
        flashcardsMinutes = s.calculatorFlashcardsMinutesPerDay
        if let explicit = s.effectiveTargetDate {
            targetDate = max(today, explicit)
        } else {
            targetDate = Calendar.current.date(byAdding: .month, value: 3, to: today) ?? today
        }
        syncSliderFromProjection()
        populated = true
    }

    private func syncSliderFromProjection() {
        let mins = projection.requiredDailyMinutes
        let quarterHours = (Double(mins) / 15.0).rounded() / 4.0
        sliderDailyHours = min(12.0, max(1.0, quarterHours))
    }

    private func hoursMinutesText(_ minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        if h == 0 { return "\(m)m" }
        if m == 0 { return "\(h)h" }
        return "\(h)h \(m)m"
    }
}
