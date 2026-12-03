//
//  RemoveRowButton.swift
//  DevDash
//
//  Quiet remove button for the end of an editable row: grey trash icon in a soft square, red on hover.
//

import SwiftUI

struct RemoveRowButton: View {
    var help = "Remove"
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "trash")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(hover ? .red : .secondary)
                .frame(width: 34, height: 34)
                .background((hover ? Color.red : Color.primary).opacity(hover ? 0.14 : 0.06), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hover = $0 }
        .help(help)
    }
}
