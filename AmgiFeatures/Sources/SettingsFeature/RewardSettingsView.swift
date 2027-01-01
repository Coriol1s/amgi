//
//  RewardSettingsView.swift
//  SettingsFeature
//
//  How strongly finishing a task is celebrated, and a button to try each
//  kind. Saved on this device.
//

import AppCore
import PlanFeature
import SwiftUI
import Theme

struct RewardSettingsView: View {
    @Bindable private var center = RewardCenter.shared

    var body: some View {
        SettingsPage {
            strengthSection
            if center.settings.isOn {
                partsSection
                trySection
            }
        }
        .navigationTitle("Completion Rewards")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var strengthSection: some View {
        Group {
            Picker("Strength", selection: $center.settings.strength) {
                ForEach(RewardStrength.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.top, AmgiSpacing.lg)
            SettingsFootnote(strengthNote)
        }
    }

    private var strengthNote: String {
        switch center.settings.strength {
        case .off: "Ticks stay plain, with the standard tap."
        case .subtle: "A small pop, a light tap and a quiet note. No sparks or confetti."
        case .strong: center.supportsVibration
            ? "Sparks, a heartbeat you can feel and a note that climbs with each task of the day."
            : "Sparks, and a note that climbs with each task of the day."
        }
    }

    private var partsSection: some View {
        Group {
            SettingsSectionHeader(title: "What plays")
            SettingsGroup {
                SettingsToggleRow(title: "Sound", systemImage: "speaker.wave.2", tone: .accent, isOn: $center.settings.sound)
                SettingsSeparator()
                if center.supportsVibration {
                    SettingsToggleRow(title: "Vibration", systemImage: "iphone.radiowaves.left.and.right", tone: .review, isOn: $center.settings.vibration)
                    SettingsSeparator()
                }
                SettingsToggleRow(title: "Today's pulse", systemImage: "waveform.path.ecg", tone: .danger, isOn: $center.settings.pulse)
                SettingsSeparator()
                SettingsToggleRow(title: "Card after the timer", systemImage: "timer", tone: .learning, isOn: $center.settings.timerCard)
                SettingsSeparator()
                SettingsToggleRow(title: "Full-screen finale", systemImage: "trophy", tone: .mature, isOn: $center.settings.finale)
            }
            SettingsFootnote(center.supportsVibration
                ? "Sound follows the silent switch."
                : "Sound follows silent mode. This device can't vibrate, so sound and animation do the work.")
        }
    }

    private var trySection: some View {
        Group {
            SettingsSectionHeader(title: "Try them")
            SettingsGroup {
                HStack(spacing: 0) {
                    SettingsButtonRow(title: "One task", systemImage: "checkmark.circle", tone: .danger) { center.play(.task) }
                    RewardSampleTick()
                        .padding(.trailing, AmgiSpacing.md)
                }
                SettingsSeparator()
                SettingsButtonRow(title: "Timer finished", systemImage: "timer", tone: .learning) { center.play(.timer) }
                SettingsSeparator()
                SettingsButtonRow(title: "Chapter done", systemImage: "checkmark.seal", tone: .review) { center.play(.chapter) }
                SettingsSeparator()
                SettingsButtonRow(title: "Day complete", systemImage: "trophy", tone: .mature) { center.play(.day) }
            }
            SettingsFootnote("These use made-up numbers and change nothing in your plan.")
        }
    }
}
