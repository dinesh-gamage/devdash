//
//  ContainerFormContent.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-25.
//
//  Body of the Add and Edit Container sheets. Required fields up top.
//  Optional groups are folded and open only when they already have values.
//

import SwiftUI

struct ContainerFormContent: View {
    @Binding var engine: ContainerEngine
    @Binding var name: String
    @Binding var image: String
    @Binding var ports: [PortMapping]
    @Binding var volumes: [VolumeMount]
    @Binding var envVars: [EnvVar]
    @Binding var network: String
    @Binding var command: String
    @Binding var restartPolicy: String
    @Binding var cpuLimit: String
    @Binding var memoryLimit: String
    @Binding var additionalParams: [AdditionalParam]
    @Binding var maxLogLines: String

    private var advancedFilled: Bool {
        !command.isEmpty || !network.isEmpty || restartPolicy != "no" || !cpuLimit.isEmpty
            || !memoryLimit.isEmpty || (!maxLogLines.isEmpty && maxLogLines != "1000")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            FormField(label: "Engine") {
                HStack {
                    Picker(selection: $engine) {
                        ForEach(ContainerEngine.allCases) { Text($0.hostName).tag($0) }
                    } label: { EmptyView() }
                    .pickerStyle(.segmented)
                    .labelsHidden().fixedSize()
                    Spacer(minLength: 0)
                }
            }
            FormField(label: "Container name") {
                TextField("my-container", text: $name).textFieldStyle(.app)
            }
            FormField(label: "Image") {
                TextField("nginx:latest", text: $image).textFieldStyle(.app)
            }

            portsBox
            volumesBox
            envBox
            advancedBox
            paramsBox
        }
    }

    // MARK: Ports

    private var portsBox: some View {
        FoldBox("Port mappings", count: ports.count, icon: "network", startOpen: !ports.isEmpty) {
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                ForEach($ports) { $port in
                    HStack(spacing: 8) {
                        TextField("Host", text: $port.hostPort).textFieldStyle(.app).frame(width: 110)
                        Text(":").foregroundColor(.secondary)
                        TextField("Container", text: $port.containerPort).textFieldStyle(.app).frame(width: 110)
                        Picker(selection: $port.protocol) {
                            Text("tcp").tag("tcp")
                            Text("udp").tag("udp")
                        } label: { EmptyView() }
                        .labelsHidden().fixedSize()
                        Spacer(minLength: 0)
                        RemoveRowButton { ports.removeAll { $0.id == port.id } }
                    }
                }
                addButton("Add Port") { ports.append(PortMapping(hostPort: "", containerPort: "")) }
            }
            .padding(14)
        }
    }

    // MARK: Volumes

    private var volumesBox: some View {
        FoldBox("Volume mounts", count: volumes.count, icon: "externaldrive", startOpen: !volumes.isEmpty) {
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                ForEach($volumes) { $volume in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            TextField("Host path", text: $volume.hostPath).textFieldStyle(.app)
                            Text(":").foregroundColor(.secondary)
                            TextField("Container path", text: $volume.containerPath).textFieldStyle(.app)
                            RemoveRowButton { volumes.removeAll { $0.id == volume.id } }
                        }
                        HStack(spacing: 8) {
                            CheckBox(on: volume.readOnly, size: 18)
                            Text("Read only").font(.callout)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .pointerStyle(.link)
                        .onTapGesture { volume.readOnly.toggle() }
                    }
                }
                addButton("Add Volume") { volumes.append(VolumeMount(hostPath: "", containerPath: "")) }
            }
            .padding(14)
        }
    }

    // MARK: Environment

    private var envBox: some View {
        FoldBox("Environment variables", count: envVars.count, icon: "list.bullet.rectangle", startOpen: !envVars.isEmpty) {
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                ForEach($envVars) { $envVar in
                    HStack(spacing: 8) {
                        TextField("KEY", text: $envVar.key).textFieldStyle(.app).frame(width: 180)
                        TextField("value", text: $envVar.value).textFieldStyle(.app)
                        RemoveRowButton { envVars.removeAll { $0.id == envVar.id } }
                    }
                }
                addButton("Add Variable") { envVars.append(EnvVar(key: "", value: "")) }
            }
            .padding(14)
        }
    }

    // MARK: Advanced

    private var advancedBox: some View {
        FoldBox("Advanced", icon: "slider.horizontal.3", startOpen: advancedFilled) {
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                FormField(label: "Command override", hint: "Replaces the image's default command.") {
                    TextField("/bin/sh -c 'echo hello'", text: $command).textFieldStyle(.app)
                }
                FormField(label: "Network", hint: "For example bridge or host. Leave empty for the default.") {
                    TextField("bridge", text: $network).textFieldStyle(.app)
                }
                // Apple's container CLI has no restart policy
                if engine == .docker {
                    FormField(label: "Restart policy") {
                        HStack {
                            Picker(selection: $restartPolicy) {
                                Text("No").tag("no")
                                Text("Always").tag("always")
                                Text("On Failure").tag("on-failure")
                                Text("Unless Stopped").tag("unless-stopped")
                            } label: { EmptyView() }
                            .pickerStyle(.segmented)
                            .labelsHidden().fixedSize()
                            Spacer(minLength: 0)
                        }
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    FormField(label: "CPU limit", hint: "For example 1.5") {
                        TextField("1.0", text: $cpuLimit).textFieldStyle(.app)
                    }
                    FormField(label: "Memory limit", hint: engine == .docker ? "For example 512m or 1g" : "For example 512M or 4G") {
                        TextField("512m", text: $memoryLimit).textFieldStyle(.app)
                    }
                    FormField(label: "Max log lines", hint: "Default 1000") {
                        TextField("1000", text: $maxLogLines).textFieldStyle(.app)
                    }
                }
            }
            .padding(14)
        }
    }

    // MARK: Extra flags

    private var paramsBox: some View {
        FoldBox("Extra \(engine.cli) create flags", count: additionalParams.count, icon: "flag",
                startOpen: !additionalParams.isEmpty) {
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("For example --privileged or --cap-add SYS_ADMIN.")
                    .font(.callout).foregroundColor(.secondary)
                ForEach($additionalParams) { $param in
                    HStack(spacing: 8) {
                        TextField("--flag", text: $param.flag).textFieldStyle(.app).frame(width: 180)
                        TextField("value (optional)", text: $param.value).textFieldStyle(.app)
                        RemoveRowButton { additionalParams.removeAll { $0.id == param.id } }
                    }
                }
                addButton("Add Flag") { additionalParams.append(AdditionalParam(flag: "", value: "")) }
            }
            .padding(14)
        }
    }

    private func addButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: "plus") }
            .buttonStyle(.bordered)
            .controlSize(.regular)
    }
}
