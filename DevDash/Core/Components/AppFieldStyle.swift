//
//  AppFieldStyle.swift
//  DevDash
//
//  The one text field look for the app: roomy, clearly an input (border, darker fill), accent border
//  while typing. Use `.textFieldStyle(.app)` instead of `.roundedBorder`.
//

import SwiftUI

struct AppFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        AppFieldBox { configuration }
    }
}

extension TextFieldStyle where Self == AppFieldStyle {
    static var app: AppFieldStyle { AppFieldStyle() }
}

private struct AppFieldBox<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @FocusState private var focused: Bool

    var body: some View {
        content()
            .textFieldStyle(.plain)
            .focused($focused)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(minHeight: 38)
            .background(Color(NSColor.textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(focused ? Color.accentColor : Color.primary.opacity(0.18), lineWidth: focused ? 1.5 : 1))
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
    }
}
