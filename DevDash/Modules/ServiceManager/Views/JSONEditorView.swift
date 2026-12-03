//
//  JSONEditorView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-20.
//

import SwiftUI
import Combine

struct JSONEditorView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var manager: ServiceManager

    @State private var jsonText: String = ""
    @State private var errorMessage: String?
    @State private var isValidJSON: Bool = true

    @State private var confirmRemove = false

    private var parsed: [ServiceConfig]? {
        jsonText.data(using: .utf8).flatMap { try? JSONDecoder().decode([ServiceConfig].self, from: $0) }
    }
    /// Services that Save would delete because they are no longer in the text.
    private var removed: [String] {
        guard let configs = parsed else { return [] }
        let keep = Set(configs.map(\.id))
        return manager.services.filter { !keep.contains($0.id) }.map(\.config.name).sorted()
    }

    var body: some View {
        SheetForm("Services as JSON", subtitle: "Every service in one list. Edit with care: Save replaces them all.", width: 880) {
            PlainTextEditor(text: $jsonText)
                .frame(minHeight: 440, maxHeight: .infinity)
                .padding(6)
                .background(Color(NSColor.textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(isValidJSON ? Color.primary.opacity(0.18) : Color.red.opacity(0.7), lineWidth: isValidJSON ? 1 : 1.5))
                .onChange(of: jsonText) { _, _ in validateJSON() }
            if let error = errorMessage { Notice(error, color: .red) }
            else if !removed.isEmpty { Notice("Save deletes \(removed.count) service\(removed.count == 1 ? "" : "s"): \(removed.joined(separator: ", ")).") }
        } footer: {
            if isValidJSON, let n = parsed?.count {
                Label("Valid · \(n) service\(n == 1 ? "" : "s")", systemImage: "checkmark.circle.fill").foregroundColor(.green).font(.callout)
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
        .confirmAlert("Delete \(removed.count) service\(removed.count == 1 ? "" : "s")?", isPresented: $confirmRemove,
                      message: "\(removed.joined(separator: ", ")) \(removed.count == 1 ? "is" : "are") not in the JSON any more. Save removes \(removed.count == 1 ? "it" : "them") from DevDash.",
                      word: "delete", action: "Save") { saveJSON() }
        .onAppear { loadJSON() }
    }

    func loadJSON() {
        let configs = manager.services.map { $0.config }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

        if let jsonData = try? encoder.encode(configs),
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
            let _ = try JSONDecoder().decode([ServiceConfig].self, from: jsonData)
            errorMessage = nil
            isValidJSON = true
        } catch {
            errorMessage = "Invalid JSON: \(error.localizedDescription)"
            isValidJSON = false
        }
    }

    func saveJSON() {
        guard let jsonData = jsonText.data(using: .utf8),
              let configs = try? JSONDecoder().decode([ServiceConfig].self, from: jsonData) else {
            return
        }

        // Replace all services with new ones
        // This is a private workaround for JSON editor - normally wouldn't directly access internals
        // but JSONEditor needs to replace everything at once
        for config in configs {
            if manager.getRuntime(id: config.id) == nil {
                manager.addService(config)
            } else {
                if let existingRuntime = manager.getRuntime(id: config.id) {
                    manager.updateService(existingRuntime, with: config)
                }
            }
        }

        // Remove services that are no longer in the JSON
        let newIds = Set(configs.map { $0.id })
        let existingIds = Set(manager.services.map { $0.id })
        let idsToRemove = existingIds.subtracting(newIds)

        for idToRemove in idsToRemove {
            manager.deleteService(id: idToRemove)
        }

        dismiss()
    }
}
