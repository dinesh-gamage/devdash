//
//  AddServiceView.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-20.
//

import SwiftUI

struct AddServiceView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var manager: ServiceManager
    @State private var draft = ServiceDraft()

    var body: some View {
        SheetForm("Add Service", subtitle: "A command or script DevDash starts, stops and watches.", width: 760, scrolls: true) {
            ServiceFormContent(draft: $draft)
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Add") {
                manager.addService(draft.config())
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!draft.isValid)
        }
        .frame(minHeight: 520, idealHeight: 720)
    }
}
