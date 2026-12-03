//
//  InstanceGroupJSONEditorView.swift
//  DevDash
//
//  All instance groups as JSON. Save replaces them all, with a typed confirm when groups would be deleted.
//

import SwiftUI
import Combine

struct InstanceGroupJSONEditorView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var manager: InstanceGroupManager

    @State private var jsonText: String = ""
    @State private var errorMessage: String?
    @State private var isValidJSON: Bool = true
    @State private var confirmRemove = false

    private var parsed: [InstanceGroup]? {
        jsonText.data(using: .utf8).flatMap { try? JSONDecoder().decode([InstanceGroup].self, from: $0) }
    }
    /// Groups that Save would delete because they are no longer in the text.
    private var removed: [String] {
        guard let groups = parsed else { return [] }
        let keep = Set(groups.map(\.id))
        return manager.groups.filter { !keep.contains($0.id) }.map(\.name).sorted()
    }

    var body: some View {
        SheetForm("Instance Groups as JSON", subtitle: "Every group with its instances and tunnels. Edit with care: Save replaces them all.", width: 760) {
            PlainTextEditor(text: $jsonText)
                .frame(minHeight: 440, maxHeight: .infinity)
                .padding(6)
                .background(Color(NSColor.textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(isValidJSON ? Color.primary.opacity(0.18) : Color.red.opacity(0.7), lineWidth: isValidJSON ? 1 : 1.5))
                .onChange(of: jsonText) { _, _ in validateJSON() }
            if let error = errorMessage { Notice(error, color: .red) }
            else if !removed.isEmpty { Notice("Save deletes \(removed.count) group\(removed.count == 1 ? "" : "s"): \(removed.joined(separator: ", ")).") }
        } footer: {
            if isValidJSON, let n = parsed?.count {
                Label("Valid · \(n) group\(n == 1 ? "" : "s")", systemImage: "checkmark.circle.fill").foregroundColor(.green).font(.callout)
            } else {
                Label("Not valid", systemImage: "xmark.octagon.fill").foregroundColor(.red).font(.callout)
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") { if removed.isEmpty { saveJSON() } else { confirmRemove = true } }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isValidJSON)
        }
        .frame(minHeight: 600)
        .confirmAlert("Delete \(removed.count) group\(removed.count == 1 ? "" : "s")?", isPresented: $confirmRemove,
                      message: "\(removed.joined(separator: ", ")) \(removed.count == 1 ? "is" : "are") not in the JSON any more. Save removes \(removed.count == 1 ? "it" : "them") and \(removed.count == 1 ? "its" : "their") instances from DevDash.",
                      word: "delete", action: "Save") { saveJSON() }
        .onAppear { loadJSON() }
    }

    func loadJSON() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

        if let jsonData = try? encoder.encode(manager.groups),
           let jsonString = String(data: jsonData, encoding: .utf8) {
            jsonText = jsonString
        }
    }

    func validateJSON() {
        guard let jsonData = jsonText.data(using: .utf8) else {
            errorMessage = "Invalid text encoding"
            isValidJSON = false
            return
        }

        do {
            let _ = try JSONDecoder().decode([InstanceGroup].self, from: jsonData)
            errorMessage = nil
            isValidJSON = true
        } catch {
            errorMessage = "Invalid JSON: \(error.localizedDescription)"
            isValidJSON = false
        }
    }

    func saveJSON() {
        guard let jsonData = jsonText.data(using: .utf8),
              let groups = try? JSONDecoder().decode([InstanceGroup].self, from: jsonData) else {
            return
        }

        // Replace all groups with new ones
        manager.groups = groups
        manager.saveGroups()
        manager.objectWillChange.send()

        dismiss()
    }
}
