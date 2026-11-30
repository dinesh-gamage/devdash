//
//  PanelInfo.swift
//  DevDash
//
//  Battery and volume readings for the stats panel. Read on demand, only while the panel is open.
//

import Foundation
import IOKit
import IOKit.ps
import SwiftUI

struct BatteryInfo: Equatable {
    var percent: Int
    var charging: Bool
    var onAC: Bool
    var minutesLeft: Int?        // to empty, or to full when charging. nil while macOS is still estimating.
    var healthPercent: Int?      // max capacity now vs design capacity
    var cycles: Int?
    var watts: Double?           // negative while discharging
    var temperatureC: Double?

    /// nil on a Mac without a battery.
    static func read() -> BatteryInfo? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        guard let d = list.lazy
            .compactMap({ IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] })
            .first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType })
        else { return nil }

        let charging = d[kIOPSIsChargingKey] as? Bool ?? false
        let minutes = d[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? -1
        var b = BatteryInfo(percent: d[kIOPSCurrentCapacityKey] as? Int ?? 0, charging: charging,
                            onAC: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                            minutesLeft: minutes > 0 ? minutes : nil)

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        if service != 0, IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
           let p = props?.takeRetainedValue() as? [String: Any] {
            // Newer macOS keeps the capacity figures only inside "BatteryData".
            let data = p["BatteryData"] as? [String: Any] ?? [:]
            func int(_ k: String) -> Int? { ((p[k] ?? data[k]) as? NSNumber)?.intValue }
            b.cycles = int("CycleCount")
            if let max = int("AppleRawMaxCapacity"), let design = int("DesignCapacity"), design > 0 {
                b.healthPercent = Swift.min(100, max * 100 / design)
            }
            // Amperage is a signed mA value stored in an unsigned field.
            if let v = int("Voltage"), let a = (p["Amperage"] as? NSNumber)?.int64Value {
                b.watts = Double(v) * Double(Int16(truncatingIfNeeded: a)) / 1_000_000
            }
            if let t = int("Temperature") { b.temperatureC = Double(t) / 100 }
        }
        return b
    }
}

struct VolumeInfo: Identifiable, Equatable {
    var id: URL { url }
    let url: URL
    let name: String
    let totalBytes: Int64
    let freeBytes: Int64
    let isInternal: Bool
    var usedBytes: Int64 { max(0, totalBytes - freeBytes) }
    var fraction: Double { totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0 }
    var isBoot: Bool { url.path == "/" }

    static func all() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                      .volumeAvailableCapacityKey, .volumeIsInternalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: Set(keys)), let total = v.volumeTotalCapacity, total > 0 else { return nil }
            let free = v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0)
            return VolumeInfo(url: url, name: v.volumeName ?? url.lastPathComponent, totalBytes: Int64(total),
                              freeBytes: free, isInternal: v.volumeIsInternal ?? false)
        }
    }
}

/// A ring filled clockwise from the top, with anything in the middle.
struct Ring<Center: View>: View {
    let fraction: Double
    let color: Color
    var line: CGFloat = 6
    @ViewBuilder var center: () -> Center

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: line)
            Circle().trim(from: 0, to: min(1, max(0, fraction)))
                .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center()
        }
        .padding(line / 2)
    }
}

func bytesText(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
