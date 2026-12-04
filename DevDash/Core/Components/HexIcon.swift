//
//  HexIcon.swift
//  DevDash
//
//  A module icon in a hexagon (pointy top), the shape of the home page hive. Used in the module list.
//

import SwiftUI

struct HexagonShape: Shape {
    func path(in rect: CGRect) -> Path {
        // Pointy-top hexagon that fits the rect's height; width is height × √3/2.
        let h = rect.height, w = min(rect.width, h * 0.866)
        let x0 = rect.midX - w / 2
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: x0 + w, y: rect.minY + h * 0.25))
        p.addLine(to: CGPoint(x: x0 + w, y: rect.minY + h * 0.75))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.addLine(to: CGPoint(x: x0, y: rect.minY + h * 0.75))
        p.addLine(to: CGPoint(x: x0, y: rect.minY + h * 0.25))
        p.closeSubpath()
        return p
    }
}

struct HexIcon: View {
    let systemName: String
    let color: Color
    var size: CGFloat = 36
    var highlighted = false

    var body: some View {
        ZStack {
            HexagonShape().fill(color.opacity(highlighted ? 0.22 : 0.12))
            HexagonShape().stroke(color.opacity(highlighted ? 0.55 : 0.3), lineWidth: 1)
            Image(systemName: systemName).font(.system(size: size * 0.42)).foregroundColor(color)
        }
        .frame(width: size, height: size)
    }
}
