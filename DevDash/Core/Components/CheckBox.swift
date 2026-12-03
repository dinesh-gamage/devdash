//
//  CheckBox.swift
//  DevDash
//
//  A clean round-cornered check box. Draw only: the row around it handles the click.
//

import SwiftUI

struct CheckBox: View {
    let on: Bool
    var size: CGFloat = 20

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(on ? Color.accentColor : Color.clear)
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .strokeBorder(on ? Color.accentColor : Color.secondary.opacity(0.6), lineWidth: 1.5)
            if on {
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.55, weight: .bold))
                    .foregroundColor(.white)
            }
        }
        .frame(width: size, height: size)
        .animation(.easeInOut(duration: 0.12), value: on)
    }
}
