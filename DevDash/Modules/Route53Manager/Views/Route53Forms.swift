//
//  Route53Forms.swift
//  DevDash
//
//  Add/edit forms for hosted zones and records, plus the manual "Set IP" sheet.
//

import SwiftUI

// MARK: - Hosted Zone Form

struct HostedZoneFormView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var state = Route53ManagerState.shared
    @ObservedObject var awsVaultState = AWSVaultManagerState.shared

    let zone: HostedZone?   // nil = add

    @State private var name: String
    @State private var zoneId: String
    @State private var awsProfile: String

    init(zone: HostedZone?) {
        self.zone = zone
        _name = State(initialValue: zone?.name ?? "")
        _zoneId = State(initialValue: zone?.zoneId ?? "")
        _awsProfile = State(initialValue: zone?.awsProfile ?? "")
    }

    private var normalizedZoneId: String { DNSName.normalizeZoneId(zoneId) }
    private var zoneIdValid: Bool { DNSName.isValidZoneId(normalizedZoneId) }
    private var canSave: Bool { !DNSName.normalize(name).isEmpty && zoneIdValid && !awsProfile.isEmpty }

    var body: some View {
        let profiles = awsVaultState.manager.getProfileNames()
        return SheetForm(zone == nil ? "Add Hosted Zone" : "Edit Hosted Zone",
                         subtitle: "DevDash only reads and updates the records you add. Other records in this zone are never touched.",
                         width: 620) {
            FormField(label: "Domain") {
                InputField("lucyday.io", text: $name)
            }
            FormField(label: "Hosted zone ID", hint: "Copy it from the Route 53 console.") {
                VStack(alignment: .leading, spacing: 4) {
                    InputField("Z0123456789ABC", text: $zoneId, mono: true)
                    if !zoneId.isEmpty && !zoneIdValid {
                        Text("Zone IDs start with Z.").font(.caption).foregroundColor(.orange)
                    }
                }
            }
            FormField(label: "AWS profile") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Picker(selection: $awsProfile) {
                            Text("Select a profile").tag("")
                            ForEach(profiles, id: \.self) { Text($0).tag($0) }
                        } label: { EmptyView() }
                        .labelsHidden().fixedSize()
                        Spacer(minLength: 0)
                    }
                    if profiles.isEmpty {
                        Text("No profiles found. Add profiles in AWS Vault Manager.")
                            .font(.caption).foregroundColor(.orange)
                    }
                }
            }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(zone == nil ? "Add Zone" : "Save") { save() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
    }

    private func save() {
        let cleanName = DNSName.normalize(name)
        if var existing = zone {
            existing.name = cleanName
            existing.zoneId = normalizedZoneId
            existing.awsProfile = awsProfile
            state.manager.updateZone(existing)
            if state.selectedZone?.id == existing.id { state.selectedZone = existing }
        } else {
            let newZone = HostedZone(name: cleanName, zoneId: normalizedZoneId, awsProfile: awsProfile)
            state.manager.addZone(newZone)
            state.selectedZone = newZone
        }
        dismiss()
    }
}

// MARK: - DNS Record Form

struct DNSRecordFormView: View {
    @Environment(\.dismiss) var dismiss
    @ObservedObject var state = Route53ManagerState.shared
    @ObservedObject var ec2State = EC2ManagerState.shared

    let zone: HostedZone
    let record: DNSRecord?   // nil = add

    @State private var name: String
    @State private var link: InstanceLink?

    init(zone: HostedZone, record: DNSRecord?) {
        self.zone = zone
        self.record = record
        _name = State(initialValue: record?.name ?? "")
        _link = State(initialValue: record?.link)
    }

    private var cleanName: String { DNSName.normalize(name) }
    private var belongsToZone: Bool { DNSName.record(cleanName, belongsTo: zone.name) }
    private var isDuplicate: Bool {
        zone.records.contains { $0.id != record?.id && DNSName.normalize($0.name) == cleanName }
    }

    private var linkSummary: String {
        guard let link else { return "None" }
        for g in ec2State.manager.groups where g.id == link.groupId {
            if let i = g.instances.first(where: { $0.id == link.instanceId }) { return i.name }
        }
        return "Missing instance"
    }

    var body: some View {
        SheetForm(record == nil ? "Add Record" : "Edit Record",
                  subtitle: "An A record in \(zone.name). DevDash only ever changes its IP.",
                  width: 640) {
            FormField(label: "Record name") {
                VStack(alignment: .leading, spacing: 4) {
                    InputField("*.v5.\(zone.name)", text: $name, mono: true)
                    if !cleanName.isEmpty && !belongsToZone {
                        Text("The name must end with .\(zone.name)").font(.caption).foregroundColor(.orange)
                    } else if isDuplicate {
                        Text("This record is already in the list.").font(.caption).foregroundColor(.orange)
                    }
                }
            }

            FoldBox("Link to EC2 Instance", summary: linkSummary, icon: "link", startOpen: link != nil) {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Picker(selection: $link) {
                            Text("None (set IP by hand)").tag(InstanceLink?.none)
                            ForEach(ec2State.manager.groups) { group in
                                Section(group.name) {
                                    ForEach(group.instances) { instance in
                                        Text("\(instance.name) (\(instance.instanceId))")
                                            .tag(InstanceLink?.some(InstanceLink(groupId: group.id, instanceId: instance.id)))
                                    }
                                }
                            }
                        } label: { EmptyView() }
                        .labelsHidden().fixedSize()
                        Spacer(minLength: 0)
                    }
                    Text("When linked, one click fetches the instance's current public IP and updates this record.")
                        .font(.caption).foregroundColor(.secondary)
                }
                .padding(14)
            }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(record == nil ? "Add Record" : "Save") { save() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!belongsToZone || isDuplicate)
        }
    }

    private func save() {
        if var existing = record {
            if DNSName.normalize(existing.name) != cleanName {
                // Different record now. The cached value belongs to the old name.
                existing.lastKnownIP = nil
                existing.lastChecked = nil
                existing.error = nil
            }
            existing.name = cleanName
            existing.link = link
            state.manager.updateRecord(existing, in: zone.id)
        } else {
            state.manager.addRecord(DNSRecord(name: cleanName, link: link), to: zone.id)
        }
        dismiss()
    }
}

// MARK: - Set IP Sheet

struct SetIPView: View {
    @Environment(\.dismiss) var dismiss
    let record: DNSRecord
    let onSubmit: (String) -> Void

    @State private var ip = ""

    private var canSubmit: Bool { !ip.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        SheetForm("Set IP", subtitle: record.name, width: 600) {
            FormField(label: "New IPv4 address",
                      hint: "DevDash reads the live record first and asks you to confirm before changing it.") {
                InputField("203.0.113.10", text: $ip, mono: true)
                    .onSubmit { if canSubmit { submit() } }
            }
            if let current = record.lastKnownIP {
                InfoBox { infoLine("Last seen in Route 53", current, mono: true) }
            }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Continue", action: submit)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
        }
    }

    private func submit() {
        let value = ip
        dismiss()
        onSubmit(value)
    }
}
