//
//  MonitorOverview.swift
//  DevDash
//
//  The Resource Monitor Overview: a honeycomb of gauges (each fills like a glass), one hexagon per CPU core,
//  and full-width charts of the last two minutes. Same readings as the menu bar panel (the shared monitor);
//  per-core load is read in the same beat, so nothing new runs on a timer.
//

import SwiftUI
import Charts

/// The home page's colours, so the monitor looks the same.
enum HiveStyle {
    static let background = Color(red: 0.078, green: 0.082, blue: 0.098)
    static let cellFill = Color(red: 0.11, green: 0.13, blue: 0.17)
    static let emptyEdge = Color.white.opacity(0.028)
    static let emptyFill = Color(red: 0.081, green: 0.085, blue: 0.101)
}

/// A mask that fades a honeycomb out toward its edges, so the cells seem to disappear.
struct EdgeFade: View {
    var horizontal: CGFloat = 0.08
    var vertical: CGFloat = 0.2
    var body: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: horizontal),
                               .init(color: .black, location: 1 - horizontal), .init(color: .clear, location: 1)],
                       startPoint: .leading, endPoint: .trailing)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: vertical),
                                         .init(color: .black, location: 1 - vertical), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
    }
}

// MARK: - Honeycomb layout

/// Pointy-top hexagons in offset rows: odd rows sit half a cell to the right and tuck into the row above.
struct HoneycombLayout: Layout {
    var cellHeight: CGFloat
    var gap: CGFloat = 8
    private var cellWidth: CGFloat { cellHeight * 0.866 }

    private func columns(_ width: CGFloat) -> Int {
        max(1, Int((width - (cellWidth + gap) / 2) / (cellWidth + gap)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 900
        let rows = Int(ceil(Double(subviews.count) / Double(columns(w))))
        return CGSize(width: w, height: rows == 0 ? 0 : cellHeight + CGFloat(rows - 1) * (cellHeight * 0.75 + gap))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let c = columns(bounds.width)
        let used = CGFloat(min(c, subviews.count)) * (cellWidth + gap) + (subviews.count > c ? (cellWidth + gap) / 2 : 0)
        let left = bounds.minX + max(0, (bounds.width - used) / 2)
        for (i, s) in subviews.enumerated() {
            let r = i / c, k = i % c
            let x = left + CGFloat(k) * (cellWidth + gap) + (r % 2 == 1 ? (cellWidth + gap) / 2 : 0)
            let y = bounds.minY + CGFloat(r) * (cellHeight * 0.75 + gap)
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: cellWidth, height: cellHeight))
        }
    }
}

/// A hexagon that fills from the bottom with `fraction`, with an icon, a big value and a label. For reading only.
struct HexGauge: View {
    let icon: String
    let title: String
    let value: String
    var detail: String? = nil
    var fraction: Double? = nil
    let color: Color

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            ZStack {
                // Home page style: a solid edge, a dark fill inside it.
                HexagonShape().fill(color.opacity(0.45))
                ZStack {
                    HexagonShape().fill(HiveStyle.cellFill)
                    if let f = fraction {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            LinearGradient(colors: [color.opacity(0.42), color.opacity(0.16)], startPoint: .bottom, endPoint: .top)
                                .frame(height: (h - 4) * min(1, max(0, f)))
                        }
                        .animation(.easeOut(duration: 0.6), value: f)
                    }
                }
                .clipShape(HexagonShape())
                .padding(2)
                VStack(spacing: h * 0.025) {
                    Image(systemName: icon).font(.system(size: h * 0.11)).foregroundColor(color)
                    Text(value).font(.system(size: h * 0.12, weight: .semibold, design: .rounded)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text(title).font(.system(size: h * 0.07, weight: .medium)).foregroundColor(.secondary).lineLimit(1)
                    if let detail {
                        Text(detail).font(.system(size: h * 0.06)).foregroundColor(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                .padding(.horizontal, h * 0.1)
            }
        }

    }
}

/// A full-width line chart of the shared history: seconds ago along the bottom, values on the right.
struct HistoryChart: View {
    let title: String
    let unit: String
    let maxY: Double?
    let series: [(String, Color, [Double])]
    var step: Double = 2
    /// nil: grow to fill the space given.
    var height: CGFloat? = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The key hides when the card is too narrow for it, so words never break.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text(title).font(.subheadline.weight(.semibold)).fixedSize()
                    Spacer(minLength: 8)
                    ForEach(series, id: \.0) { s in
                        HStack(spacing: 4) {
                            Circle().fill(s.1).frame(width: 7, height: 7)
                            Text("\(s.0) \(format(s.2.last ?? 0))").font(.caption.monospacedDigit()).foregroundColor(.secondary)
                        }
                        .fixedSize()
                    }
                }
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            Chart {
                ForEach(series, id: \.0) { s in
                    ForEach(Array(s.2.enumerated()), id: \.offset) { i, v in
                        let x = -Double(s.2.count - 1 - i) * step
                        if series.count == 1 {
                            AreaMark(x: .value("Seconds", x), y: .value(s.0, v))
                                .foregroundStyle(s.1.opacity(0.18).gradient)
                        }
                        LineMark(x: .value("Seconds", x), y: .value(s.0, v), series: .value("Series", s.0))
                            .foregroundStyle(s.1)
                            .lineStyle(StrokeStyle(lineWidth: 1.6))
                            .interpolationMethod(.monotone)
                    }
                }
            }
            .chartXScale(domain: -Double(max(SystemMetricsMonitor.historyLength, series.first?.2.count ?? 0) - 1) * step...0)
            .chartYScale(domain: 0...(maxY ?? max(0.1, series.flatMap(\.2).max() ?? 0.1) * 1.2))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine().foregroundStyle(.white.opacity(0.06))
                    AxisValueLabel { Text(v.as(Double.self).map { $0 == 0 ? "now" : "\(Int(-$0))s" } ?? "") }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine().foregroundStyle(.white.opacity(0.06))
                    AxisValueLabel { Text(v.as(Double.self).map(format) ?? "") }
                }
            }
            .frame(minHeight: height ?? 120, maxHeight: height ?? .infinity)
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    private func format(_ v: Double) -> String {
        switch unit {
        case "%": return String(format: "%.0f%%", v)
        case "GB": return String(format: "%.1f GB", v)
        default: return MonitorFormat.rate(v)
        }
    }
}
