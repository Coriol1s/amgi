//
//  SubjectTagsView.swift
//  PlanFeature
//
//  The subject tags and their colours: pick a colour per subject, add your
//  own tags, or go back to the defaults.
//

import AppCore
import SwiftUI
import Theme
import UI
import UIKit

struct SubjectTagsView: View {
    let model: PlanModel

    @Environment(\.palette) private var palette
    @State private var tags: [SubjectTag] = []
    @State private var newName = ""
    @State private var confirmReset = false

    var body: some View {
        List {
            Section {
                ForEach($tags) { $tag in
                    HStack(spacing: AmgiSpacing.md) {
                        ColorPicker(selection: Binding(
                            get: { Color(uiColor: UIColor(amgiHex: tag.colorHex) ?? .gray) },
                            set: { tag.colorHex = "#" + UIColor($0).amgiHexString() }
                        ), supportsOpacity: false) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tag.name).amgiFont(.body)
                                if !tag.aliases.isEmpty {
                                    Text(tag.aliases.prefix(4).joined(separator: ", "))
                                        .amgiFont(.micro)
                                        .foregroundStyle(palette.textTertiary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .frame(minHeight: 44)
                    .deleteDisabled(SubjectTagList.defaults.contains { $0.id == tag.id })
                }
                .onDelete { tags.remove(atOffsets: $0) }
                .onMove { tags.move(fromOffsets: $0, toOffset: $1) }
            } footer: {
                Text("Tasks take their subject's colour in the calendar. The small names under each subject are what quick add also understands, e.g. \"ortho\" or \"obgyn\".")
            }
            Section("Add a tag") {
                HStack {
                    TextField("Name, e.g. Revision", text: $newName)
                    Button("Add") {
                        let name = newName.trimmingCharacters(in: .whitespaces)
                        guard !name.isEmpty, !tags.contains(where: { $0.name.lowercased() == name.lowercased() }) else { return }
                        let hue = Double(tags.count % 12) / 12
                        let color = UIColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1)
                        tags.append(SubjectTag(id: "custom::\(UUID().uuidString)", name: name, colorHex: "#" + color.amgiHexString()))
                        newName = ""
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    .frame(minHeight: 44)
                }
            }
            Section {
                Button("Reset Colours to Defaults", role: .destructive) { confirmReset = true }
                    .frame(minHeight: 44)
            }
        }
        .navigationTitle("Subject Tags")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .onAppear { tags = model.subjectTags.tags }
        .onChange(of: tags) { _, new in
            guard new != model.subjectTags.tags else { return }
            Task { await model.saveSubjectTags(SubjectTagList(tags: new)) }
        }
        .confirmationDialog("Reset every subject's colour?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset Colours", role: .destructive) {
                tags = tags.map { tag in
                    var tag = tag
                    if let original = SubjectTagList.defaults.first(where: { $0.id == tag.id }) {
                        tag.colorHex = original.colorHex
                    }
                    return tag
                }
            }
        }
    }
}
