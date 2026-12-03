//
//  SheetForm.swift
//  DevDash
//
//  The layout for every form sheet: fixed title bar, roomy body, fixed footer with the buttons on the right.
//  Pass `scrolls: true` for long forms.
//

import SwiftUI

struct SheetForm<Content: View, Footer: View>: View {
    let title: String
    var subtitle: String?
    var width: CGFloat = 600
    var scrolls = false
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    init(_ title: String, subtitle: String? = nil, width: CGFloat = 600, scrolls: Bool = false,
         @ViewBuilder content: @escaping () -> Content, @ViewBuilder footer: @escaping () -> Footer) {
        self.title = title; self.subtitle = subtitle; self.width = width; self.scrolls = scrolls
        self.content = content; self.footer = footer
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title3.weight(.semibold))
                if let subtitle {
                    Text(subtitle).font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28).padding(.vertical, 16)
            Divider()
            if scrolls { ScrollView { inner } } else { inner }
            Divider()
            HStack(spacing: 10) { footer() }
                .padding(.horizontal, 28).padding(.vertical, 14)
        }
        .frame(width: width)
        .controlSize(.extraLarge)
    }

    private var inner: some View {
        VStack(alignment: .leading, spacing: 18) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 28).padding(.vertical, 22)
    }
}
