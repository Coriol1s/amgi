//
//  SubjectRingsWidget.swift
//  AmgiWidget
//
//  The Subject Rings widget and its Edit Widget subject picker. The picker's
//  entity, query and intent are compiled into the widget extension itself
//  (not a framework) so the system can always find them when it opens the
//  list of subjects.
//

import AppIntents
import SwiftUI
import WidgetFeature
import WidgetKit

struct SubjectEntity: AppEntity {
    var id: String
    var name: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Subject"
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    static let defaultQuery = SubjectEntityQuery()
}

struct SubjectEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [SubjectEntity] {
        let all = SubjectRingsData.choices()
        return identifiers.compactMap { id in
            all.first { $0.id == id }.map { SubjectEntity(id: $0.id, name: $0.name) }
        }
    }

    func suggestedEntities() async throws -> [SubjectEntity] {
        SubjectRingsData.choices().map { SubjectEntity(id: $0.id, name: $0.name) }
    }

    func defaultResult() async -> SubjectEntity? {
        SubjectRingsData.choices().first.map { SubjectEntity(id: $0.id, name: $0.name) }
    }
}

struct SubjectRingsIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Subject"
    static let description = IntentDescription("Pick the subject whose rings to show.")

    @Parameter(title: "Subject")
    var subject: SubjectEntity?
}

struct SubjectRingsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> SubjectRingsEntry {
        SubjectRingsData.placeholder
    }

    func snapshot(for configuration: SubjectRingsIntent, in context: Context) async -> SubjectRingsEntry {
        context.isPreview ? SubjectRingsData.placeholder : SubjectRingsData.entry(subjectID: configuration.subject?.id)
    }

    func timeline(for configuration: SubjectRingsIntent, in context: Context) async -> Timeline<SubjectRingsEntry> {
        // Progress only changes when the app writes a new snapshot, which
        // reloads every widget; an hourly refresh is a fallback.
        Timeline(
            entries: [SubjectRingsData.entry(subjectID: configuration.subject?.id)],
            policy: .after(Date().addingTimeInterval(3600))
        )
    }
}

struct PlanSubjectRingsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: SubjectRingsData.kind, intent: SubjectRingsIntent.self, provider: SubjectRingsProvider()) { entry in
            SubjectRingsView(entry: entry)
        }
        .configurationDisplayName("Subject Rings")
        .description("Video, QBank and flashcard rings for one subject. Long-press to pick the subject.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
