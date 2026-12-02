//
//  AmgiShortcuts.swift
//  AmgiApp
//
//  Created by Vladimir Gusev on 19.09.2026.
//

import AppIntents
import IntentsFeature

struct AmgiShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StudyDeckIntent(),
            phrases: [
                "Study in \(.applicationName)",
                "Review cards in \(.applicationName)",
                "Start a review in \(.applicationName)",
            ],
            shortTitle: "Study Deck",
            systemImageName: "graduationcap"
        )
        AppShortcut(
            intent: SyncCollectionIntent(),
            phrases: [
                "Sync \(.applicationName)",
                "Sync my \(.applicationName) collection",
            ],
            shortTitle: "Sync Collection",
            systemImageName: "arrow.triangle.2.circlepath"
        )
        AppShortcut(
            intent: DueCountIntent(),
            phrases: [
                "What's due in \(.applicationName)",
                "How many cards are due in \(.applicationName)",
            ],
            shortTitle: "Cards Due",
            systemImageName: "tray.full"
        )
        AppShortcut(
            intent: MarkVideoWatchedIntent(),
            phrases: [
                "Mark video watched in \(.applicationName)",
                "I finished a video in \(.applicationName)",
            ],
            shortTitle: "Mark Video Watched",
            systemImageName: "checkmark.circle"
        )
        AppShortcut(
            intent: LogQBankIntent(),
            phrases: [
                "Log QBank in \(.applicationName)",
                "I finished a QBank in \(.applicationName)",
            ],
            shortTitle: "Log QBank",
            systemImageName: "list.bullet.clipboard"
        )
        AppShortcut(
            intent: ExamCountdownIntent(),
            phrases: [
                "How many days until my exam in \(.applicationName)",
                "Exam countdown in \(.applicationName)",
            ],
            shortTitle: "Days Until Exam",
            systemImageName: "calendar"
        )
    }
}
