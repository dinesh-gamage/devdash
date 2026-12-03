//
//  EditServiceView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-20.
//

import SwiftUI

struct EditServiceView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var manager: ServiceManager
    let service: ServiceRuntime
    @State private var draft: ServiceDraft

    init(manager: ServiceManager, service: ServiceRuntime) {
        self.manager = manager
        self.service = service
        _draft = State(initialValue: ServiceDraft(service.config))
    }

    var body: some View {
        SheetForm("Edit Service", subtitle: "A command or script DevDash starts, stops and watches.", width: 760, scrolls: true) {
            ServiceFormContent(draft: $draft)
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Save") {
                manager.updateService(service, with: draft.config(id: service.config.id))
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!draft.isValid)
        }
        .frame(minHeight: 520, idealHeight: 720)
    }
}
