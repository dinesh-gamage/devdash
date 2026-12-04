//
//  StatsPanelView.swift
//  DevDash
//
//  Cards in the menu bar stats panel. The view is rebuilt on every open and dropped on close (StatsPanel).
//

import SwiftUI
import Charts
import Combine

struct StatsPanelView: View {
    let onClose: () -> Void
    /// Shared process reader: it runs only while a process list is on screen (here or in the module).
    @ObservedObject private var procs = MonitorModel.shared
    @State private var breakdown: VolumeInfo?
    /// CPU or Memory drill-down: the top processes for that reading.
    @State private var drill: ProcessSortOption?
    @AppStorage("menuBar.panelTab") private var tab: Tab = .readings
    private let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    enum Tab: String, CaseIterable { case readings = "Readings", controls = "Controls" }

    var body: some View {
        Group {
            if let v = breakdown {
                DiskBreakdownView(volume: v) { breakdown = nil }
            } else if let d = drill {
                processDrill(d)
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Picker(selection: $tab) {
                            ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        } label: { EmptyView() }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        Spacer()
                        Button(action: onClose) {
                            Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .tip("Close")
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
                    .padding(.bottom, 6)
                    switch tab {
                    case .readings: cards
                    case .controls: ServiceControlsView()
                    }
                }
            }
        }
        .controlSize(.regular)
    }

    private var cards: some View {
        ScrollView {
            ReadingsCards(onDrill: { drill = $0 }, onVolume: { breakdown = $0 })
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 14)
        }
    }

    private func processDrill(_ sort: ProcessSortOption) -> some View {
        let isCPU = sort == .cpu
        let list = procs.top(by: isCPU ? \.cpu : \.memMB, 10)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button { drill = nil } label: {
                    Image(systemName: "chevron.left").font(.callout.weight(.semibold)).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .tip("Back to readings")
                Image(systemName: isCPU ? "cpu" : "memorychip").font(.callout).foregroundStyle(.secondary)
                Text(isCPU ? "Top processes by CPU" : "Top processes by memory").font(.callout.weight(.semibold))
                Spacer()
            }
            ScrollView {
                processRows(list, amount: isCPU ? \.cpu : \.memMB) { isCPU ? percent($0.cpu) : mb($0.memMB) }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            }
            HStack {
                Text("Updates every 3 seconds while open.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Clean Up…") {
                    MonitorModel.shared.section = .memory; MonitorModel.shared.overlay = .cleanup
                    StatusItemController.shared.openResourceMonitor()
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .onAppear { procs.start() }
        .onDisappear { procs.stop() }
    }

    /// Top processes: name left (cut in the middle), value right, a thin bar against the largest.
    private func processRows(_ list: [ProcRow], amount: KeyPath<ProcRow, Double>,
                             value: @escaping (ProcRow) -> String) -> some View {
        let largest = Swift.max(0.001, list.map { $0[keyPath: amount] }.max() ?? 1)
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(list) { p in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(p.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(value(p)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                    PanelBar(fraction: p[keyPath: amount] / largest, color: .blue.opacity(0.6))
                }
                .tip("PID \(String(p.id))")
            }
        }
    }

    private func percent(_ v: Double) -> String { String(format: "%.0f%%", v) }
    private func mb(_ v: Double) -> String { v >= 1024 ? String(format: "%.1f GB", v / 1024) : String(format: "%.0f MB", v) }
}

/// A card in the menu bar panel (InfoBox look): icon and title left, the key number right, content below.
struct PanelCard<Content: View>: View {
    let title: String
    let icon: String
    let value: String
    var valueColor: Color = .primary
    let content: Content

    init(_ title: String, icon: String, value: String, valueColor: Color = .primary, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.value = value
        self.valueColor = valueColor
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.callout).foregroundStyle(.secondary).frame(width: 18)
                Text(title).font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                Text(value).font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(valueColor).lineLimit(1)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// A thin rounded bar filled from the left.
struct PanelBar: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: g.size.width * CGFloat(min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
    }
}


