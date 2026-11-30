//
//  InstanceGroupManager.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-20.
//

import Foundation
import SwiftUI
import Combine
import UniformTypeIdentifiers

@MainActor
class InstanceGroupManager: ObservableObject {
    @Published var groups: [InstanceGroup] = []
    @Published var isFetching: [UUID: Bool] = [:]
    @Published var isRestarting: [UUID: Bool] = [:]
    @Published var isCheckingHealth: [UUID: Bool] = [:]
    @Published var instanceOutputs: [UUID: CommandOutputViewModel] = [:]
    @Published var instanceHealthData: [UUID: [String: Any]] = [:]
    /// Why a check failed: console log findings plus live stats over SSH (session only).
    @Published var instanceDiagnostics: [UUID: HealthDiagnostics] = [:]
    @Published private(set) var isLoading = false

    private weak var alertQueue: AlertQueue?
    private weak var toastQueue: ToastQueue?

    // Store running tasks for cancellation
    private var fetchTasks: [UUID: Task<Void, Never>] = [:]
    private var restartTasks: [UUID: Task<Void, Never>] = [:]
    private var healthCheckTasks: [UUID: Task<Void, Never>] = [:]

    // Tunnel management
    private var tunnelRuntimes: [UUID: TunnelRuntime] = [:]
    private var tunnelCancellables: [UUID: AnyCancellable] = [:]

    init(alertQueue: AlertQueue? = nil, toastQueue: ToastQueue? = nil) {
        self.alertQueue = alertQueue
        self.toastQueue = toastQueue
        loadGroups()
        Task { await adoptRunningTunnels() }
    }

    func loadGroups() {
        groups = StorageManager.shared.load(forKey: "instanceGroups") ?? []
    }

    func saveGroups() {
        StorageManager.shared.save(groups, forKey: "instanceGroups")
    }

    func updateInstance(_ groupId: UUID, instanceId: UUID, ip: String?, fetchedDate: Date, error: String?) {
        if let groupIndex = groups.firstIndex(where: { $0.id == groupId }),
           let instanceIndex = groups[groupIndex].instances.firstIndex(where: { $0.id == instanceId }) {
            groups[groupIndex].instances[instanceIndex].lastKnownIP = ip
            groups[groupIndex].instances[instanceIndex].lastFetched = fetchedDate
            groups[groupIndex].instances[instanceIndex].fetchError = error
            saveGroups()

            // Update selected group reference if this group is selected
            if EC2ManagerState.shared.selectedGroup?.id == groupId {
                EC2ManagerState.shared.selectedGroup = groups[groupIndex]
            }
        }
    }

    func fetchInstanceIP(group: InstanceGroup, instance: EC2Instance) {
        // Cancel existing fetch task for this instance
        fetchTasks[instance.id]?.cancel()
        fetchTasks[instance.id] = Task {
            _ = await refreshPublicIP(group: group, instance: instance)
        }
    }

    /// Fetch the instance's current public IP, update the cached IP and output log, and return the result.
    /// Shared by the EC2 fetch button and the Route 53 module.
    func refreshPublicIP(group: InstanceGroup, instance: EC2Instance) async -> (ip: String?, error: String?) {
        // Clear previous error immediately
        if let groupIndex = groups.firstIndex(where: { $0.id == group.id }),
           let instanceIndex = groups[groupIndex].instances.firstIndex(where: { $0.id == instance.id }) {
            groups[groupIndex].instances[instanceIndex].fetchError = nil
        }

        isFetching[instance.id] = true
        defer {
            isFetching[instance.id] = false
            fetchTasks.removeValue(forKey: instance.id)
        }

        // Create or get output view model for this instance
        let outputViewModel = instanceOutputs[instance.id] ?? CommandOutputViewModel()
        if instanceOutputs[instance.id] == nil {
            instanceOutputs[instance.id] = outputViewModel
        }

        // Get AWS environment with credentials from vault session
        let environment = await ProcessEnvironment.shared.getEnvironment(withAWSProfile: group.awsProfile, region: group.region)
        let args = ["ec2", "describe-instances", "--instance-ids", instance.instanceId, "--region", group.region,
                    "--query", "Reservations[0].Instances[0].PublicIpAddress", "--output", "text"]
        let result = await ShellCommand.run("aws", args, env: environment)

        guard !Task.isCancelled else { return (nil, "Cancelled") }

        outputViewModel.setLogs(ShellCommand.log("aws", args, result))

        let ip: String?
        let error: String?
        if result.exitCode == 0 && !result.stdout.isEmpty && result.stdout != "None" {
            (ip, error) = (result.stdout, nil)
        } else if !result.stderr.isEmpty {
            (ip, error) = (nil, result.stderr)
        } else if result.exitCode == 0 {
            (ip, error) = (nil, "No public IP assigned")
        } else {
            (ip, error) = (nil, "Failed to fetch IP")
        }

        updateInstance(group.id, instanceId: instance.id, ip: ip, fetchedDate: Date(), error: error)
        return (ip, error)
    }

    func restartInstance(group: InstanceGroup, instance: EC2Instance) {
        // Cancel existing restart task for this instance
        restartTasks[instance.id]?.cancel()

        // Clear previous error immediately
        if let groupIndex = groups.firstIndex(where: { $0.id == group.id }),
           let instanceIndex = groups[groupIndex].instances.firstIndex(where: { $0.id == instance.id }) {
            groups[groupIndex].instances[instanceIndex].fetchError = nil
        }

        isRestarting[instance.id] = true

        // Create or get output view model for this instance
        let outputViewModel = instanceOutputs[instance.id] ?? CommandOutputViewModel()
        if instanceOutputs[instance.id] == nil {
            instanceOutputs[instance.id] = outputViewModel
        }

        let task = Task.detached(priority: .userInitiated) {
            let instanceId = instance.instanceId
            let region = group.region
            let profile = group.awsProfile

            // Get AWS environment with credentials from vault session
            let environment = await ProcessEnvironment.shared.getEnvironment(withAWSProfile: profile, region: region)

            var fullLog = "[Restart initiated for \(instance.name)]\n\n"

            // Step 1: Stop instance
            let stopCommand = "aws ec2 stop-instances --instance-ids \(instanceId) --region \(region)"
            fullLog += "[Command] \(stopCommand)\n"

            let stopProcess = Process()
            stopProcess.executableURL = URL(fileURLWithPath: "/bin/zsh")
            stopProcess.arguments = ["-c", stopCommand]
            stopProcess.environment = environment

            let stopOutput = Pipe()
            let stopError = Pipe()
            stopProcess.standardOutput = stopOutput
            stopProcess.standardError = stopError

            do {
                try stopProcess.run()
                stopProcess.waitUntilExit()

                let stopOutputData = stopOutput.fileHandleForReading.readDataToEndOfFile()
                let stopErrorData = stopError.fileHandleForReading.readDataToEndOfFile()
                let stopOut = String(data: stopOutputData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let stopErr = String(data: stopErrorData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                // Check if task was cancelled
                guard !Task.isCancelled else {
                    await MainActor.run {
                        self.isRestarting[instance.id] = false
                        self.restartTasks.removeValue(forKey: instance.id)
                    }
                    return
                }

                if stopProcess.terminationStatus != 0 {
                    fullLog += "[Stop Failed] Exit code: \(stopProcess.terminationStatus)\n"
                    if !stopErr.isEmpty { fullLog += "\(stopErr)\n" }
                    await MainActor.run {
                        outputViewModel.setLogs(fullLog)
                        self.updateInstance(group.id, instanceId: instance.id, ip: nil, fetchedDate: Date(), error: "Failed to stop instance")
                        self.isRestarting[instance.id] = false
                        self.restartTasks.removeValue(forKey: instance.id)
                    }
                    return
                }

                fullLog += "[Stop] Success\n"
                if !stopOut.isEmpty { fullLog += "\(stopOut)\n" }
                fullLog += "\n"

                // Step 2: Wait for instance to stop
                fullLog += "[Waiting] For instance to stop...\n"
                await MainActor.run { outputViewModel.setLogs(fullLog) }

                let waitStopCommand = "aws ec2 wait instance-stopped --instance-ids \(instanceId) --region \(region)"
                let waitStopProcess = Process()
                waitStopProcess.executableURL = URL(fileURLWithPath: "/bin/zsh")
                waitStopProcess.arguments = ["-c", waitStopCommand]
                waitStopProcess.environment = environment

                try waitStopProcess.run()
                waitStopProcess.waitUntilExit()

                fullLog += "[Stopped] Instance is now stopped\n\n"

                // Step 3: Start instance
                let startCommand = "aws ec2 start-instances --instance-ids \(instanceId) --region \(region)"
                fullLog += "[Command] \(startCommand)\n"
                await MainActor.run { outputViewModel.setLogs(fullLog) }

                let startProcess = Process()
                startProcess.executableURL = URL(fileURLWithPath: "/bin/zsh")
                startProcess.arguments = ["-c", startCommand]
                startProcess.environment = environment

                let startOutput = Pipe()
                let startError = Pipe()
                startProcess.standardOutput = startOutput
                startProcess.standardError = startError

                try startProcess.run()
                startProcess.waitUntilExit()

                let startOutputData = startOutput.fileHandleForReading.readDataToEndOfFile()
                let startErrorData = startError.fileHandleForReading.readDataToEndOfFile()
                let startOut = String(data: startOutputData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let startErr = String(data: startErrorData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                // Check if task was cancelled
                guard !Task.isCancelled else {
                    await MainActor.run {
                        self.isRestarting[instance.id] = false
                        self.restartTasks.removeValue(forKey: instance.id)
                    }
                    return
                }

                if startProcess.terminationStatus != 0 {
                    fullLog += "[Start Failed] Exit code: \(startProcess.terminationStatus)\n"
                    if !startErr.isEmpty { fullLog += "\(startErr)\n" }
                    await MainActor.run {
                        outputViewModel.setLogs(fullLog)
                        self.updateInstance(group.id, instanceId: instance.id, ip: nil, fetchedDate: Date(), error: "Failed to start instance")
                        self.isRestarting[instance.id] = false
                        self.restartTasks.removeValue(forKey: instance.id)
                    }
                    return
                }

                fullLog += "[Start] Success\n"
                if !startOut.isEmpty { fullLog += "\(startOut)\n" }
                fullLog += "\n"

                // Step 4: Wait for instance to be running
                fullLog += "[Waiting] For instance to be running...\n"
                await MainActor.run { outputViewModel.setLogs(fullLog) }

                let waitRunCommand = "aws ec2 wait instance-running --instance-ids \(instanceId) --region \(region)"
                let waitRunProcess = Process()
                waitRunProcess.executableURL = URL(fileURLWithPath: "/bin/zsh")
                waitRunProcess.arguments = ["-c", waitRunCommand]
                waitRunProcess.environment = environment

                try waitRunProcess.run()
                waitRunProcess.waitUntilExit()

                fullLog += "[Running] Instance is now running\n\n"

                // Step 5: Fetch new IP
                fullLog += "[Fetching] New IP address...\n"
                await MainActor.run { outputViewModel.setLogs(fullLog) }

                let ipCommand = "aws ec2 describe-instances --instance-ids \(instanceId) --region \(region) --query 'Reservations[0].Instances[0].PublicIpAddress' --output text"
                let ipProcess = Process()
                ipProcess.executableURL = URL(fileURLWithPath: "/bin/zsh")
                ipProcess.arguments = ["-c", ipCommand]
                ipProcess.environment = environment

                let ipOutput = Pipe()
                ipProcess.standardOutput = ipOutput

                try ipProcess.run()
                ipProcess.waitUntilExit()

                let ipData = ipOutput.fileHandleForReading.readDataToEndOfFile()
                let newIP = String(data: ipData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                fullLog += "[Success] Restart complete. New IP: \(newIP)\n"

                await MainActor.run {
                    outputViewModel.setLogs(fullLog)
                    self.updateInstance(group.id, instanceId: instance.id, ip: newIP, fetchedDate: Date(), error: nil)
                    self.isRestarting[instance.id] = false
                    self.restartTasks.removeValue(forKey: instance.id)
                    self.toastQueue?.enqueue(message: "'\(instance.name)' restarted successfully")
                }
            } catch {
                fullLog += "\n[Error] \(error.localizedDescription)\n"
                await MainActor.run {
                    outputViewModel.setLogs(fullLog)
                    self.updateInstance(group.id, instanceId: instance.id, ip: nil, fetchedDate: Date(), error: "Restart failed: \(error.localizedDescription)")
                    self.isRestarting[instance.id] = false
                    self.restartTasks.removeValue(forKey: instance.id)
                }
            }
        }

        // Store task for cancellation
        restartTasks[instance.id] = task
    }

    func checkInstanceHealth(group: InstanceGroup, instance: EC2Instance, completion: @escaping ([String: Any]?) -> Void) {
        // Cancel existing health check task for this instance
        healthCheckTasks[instance.id]?.cancel()

        isCheckingHealth[instance.id] = true

        // Create or get output view model for this instance
        let outputViewModel = instanceOutputs[instance.id] ?? CommandOutputViewModel()
        if instanceOutputs[instance.id] == nil {
            instanceOutputs[instance.id] = outputViewModel
        }

        let task = Task.detached(priority: .userInitiated) {
            // Get AWS environment with credentials from vault session
            let environment = await ProcessEnvironment.shared.getEnvironment(withAWSProfile: group.awsProfile, region: group.region)

            let command = "aws ec2 describe-instance-status --instance-ids \(instance.instanceId) --region \(group.region) --include-all-instances"

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-c", command]
            process.environment = environment

            let outputPipe = Pipe()
            let errorPipe = Pipe()
            process.standardOutput = outputPipe
            process.standardError = errorPipe

            do {
                try process.run()
                process.waitUntilExit()

                // Check if task was cancelled
                guard !Task.isCancelled else {
                    await MainActor.run {
                        self.isCheckingHealth[instance.id] = false
                        self.healthCheckTasks.removeValue(forKey: instance.id)
                        completion(nil)
                    }
                    return
                }

                let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
                let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()

                let output = String(data: outputData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let errorOutput = String(data: errorData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                let exitCode = process.terminationStatus

                // Build full output log
                var fullLog = "[Health Check] \(instance.name)\n"
                fullLog += "[Command] \(command)\n\n"
                fullLog += "[Exit Code] \(exitCode)\n\n"
                if !output.isEmpty {
                    fullLog += "[STDOUT]\n\(output)\n\n"
                }
                if !errorOutput.isEmpty {
                    fullLog += "[STDERR]\n\(errorOutput)\n"
                }

                let sshTarget = await MainActor.run { () -> (host: String, config: SSHConfig)? in
                    guard let ip = instance.lastKnownIP, let cfg = self.resolveSSHConfig(instance: instance, group: group) else { return nil }
                    return (ip, cfg)
                }
                let (diagnostics, diagLog) = await HealthDiagnostics.gather(instanceId: instance.instanceId, region: group.region,
                                                                            env: environment, ssh: sshTarget)
                fullLog += "\n" + diagLog

                // Parse JSON response
                var parsedData: [String: Any]? = nil
                if exitCode == 0 && !output.isEmpty {
                    if let jsonData = output.data(using: .utf8),
                       let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
                        parsedData = json
                    }
                }

                await MainActor.run {
                    outputViewModel.setLogs(fullLog)
                    self.isCheckingHealth[instance.id] = false
                    self.healthCheckTasks.removeValue(forKey: instance.id)

                    self.instanceDiagnostics[instance.id] = diagnostics
                    // Store health data temporarily (session only)
                    if let parsedData = parsedData {
                        self.instanceHealthData[instance.id] = parsedData
                    }

                    completion(parsedData)
                }
            } catch {
                let errorLog = "[Health Check] \(instance.name)\n[Command] \(command)\n\n[Error] \(error.localizedDescription)\n"
                await MainActor.run {
                    outputViewModel.setLogs(errorLog)
                    self.isCheckingHealth[instance.id] = false
                    self.healthCheckTasks.removeValue(forKey: instance.id)
                    completion(nil)
                }
            }
        }

        // Store task for cancellation
        healthCheckTasks[instance.id] = task
    }

    // MARK: - Group CRUD

    func addGroup(_ group: InstanceGroup) {
        groups.append(group)
        saveGroups()
        toastQueue?.enqueue(message: "'\(group.name)' added")
    }

    func updateGroup(groupId: UUID, newGroup: InstanceGroup) {
        if let index = groups.firstIndex(where: { $0.id == groupId }) {
            groups[index] = newGroup
            saveGroups()
            toastQueue?.enqueue(message: "'\(newGroup.name)' updated")

            // Update selected group reference if this was the selected one
            if EC2ManagerState.shared.selectedGroup?.id == groupId {
                EC2ManagerState.shared.selectedGroup = newGroup
            }
        }
    }

    func deleteGroup(at offsets: IndexSet) {
        groups.remove(atOffsets: offsets)
        saveGroups()
    }

    // MARK: - Instance CRUD

    func addInstance(groupId: UUID, instance: EC2Instance) {
        if let index = groups.firstIndex(where: { $0.id == groupId }) {
            groups[index].instances.append(instance)
            saveGroups()
        }
    }

    func updateInstanceData(groupId: UUID, instanceId: UUID, newInstance: EC2Instance) {
        if let groupIndex = groups.firstIndex(where: { $0.id == groupId }),
           let instanceIndex = groups[groupIndex].instances.firstIndex(where: { $0.id == instanceId }) {
            groups[groupIndex].instances[instanceIndex] = newInstance
            saveGroups()
        }
    }

    func deleteInstance(groupId: UUID, instanceId: UUID) {
        if let groupIndex = groups.firstIndex(where: { $0.id == groupId }),
           let instanceIndex = groups[groupIndex].instances.firstIndex(where: { $0.id == instanceId }) {
            groups[groupIndex].instances.remove(at: instanceIndex)
            saveGroups()
        }
    }

    // MARK: - Tunnel CRUD

    func addTunnel(groupId: UUID, tunnel: SSHTunnel) {
        if let index = groups.firstIndex(where: { $0.id == groupId }) {
            groups[index].tunnels.append(tunnel)
            saveGroups()
            toastQueue?.enqueue(message: "Tunnel '\(tunnel.name)' added")
        }
    }

    func updateTunnel(groupId: UUID, tunnelId: UUID, newTunnel: SSHTunnel) {
        if let groupIndex = groups.firstIndex(where: { $0.id == groupId }),
           let tunnelIndex = groups[groupIndex].tunnels.firstIndex(where: { $0.id == tunnelId }) {
            // Stop tunnel if it's running
            if let runtime = tunnelRuntimes[tunnelId], runtime.isConnected {
                runtime.stop()
            }
            groups[groupIndex].tunnels[tunnelIndex] = newTunnel
            saveGroups()
            toastQueue?.enqueue(message: "Tunnel '\(newTunnel.name)' updated")
        }
    }

    func deleteTunnel(groupId: UUID, tunnelId: UUID) {
        if let groupIndex = groups.firstIndex(where: { $0.id == groupId }),
           let tunnelIndex = groups[groupIndex].tunnels.firstIndex(where: { $0.id == tunnelId }) {
            let tunnelName = groups[groupIndex].tunnels[tunnelIndex].name
            // Stop tunnel if it's running
            stopTunnel(tunnelId: tunnelId)
            groups[groupIndex].tunnels.remove(at: tunnelIndex)
            saveGroups()
            toastQueue?.enqueue(message: "Tunnel '\(tunnelName)' deleted")
        }
    }

    // MARK: - Import/Export

    func exportGroups() {
        Task {
            do {
                // Require biometric auth before export
                try await BiometricAuthManager.shared.authenticate(reason: "Authenticate to export EC2 groups")

                ImportExportManager.shared.exportJSON(
                    groups,
                    defaultFileName: "ec2-groups.json",
                    title: "Export EC2 Groups"
                ) { [weak self] result in
                    switch result {
                    case .success:
                        self?.toastQueue?.enqueue(message: "Groups exported successfully")
                    case .failure(let error):
                        if case .userCancelled = error {
                            return
                        }
                        self?.alertQueue?.enqueue(title: "Export Failed", message: error.localizedDescription)
                    }
                }
            } catch {
                await MainActor.run {
                    self.alertQueue?.enqueue(title: "Authentication Required", message: "You must authenticate to export EC2 groups")
                }
            }
        }
    }

    func importGroups() {
        isLoading = true

        ImportExportManager.shared.importJSON(
            InstanceGroup.self,
            title: "Import EC2 Groups"
        ) { [weak self] result in
            guard let self = self else { return }

            switch result {
            case .success(let importedGroups):
                if let problem = importedGroups.lazy.compactMap(\.sshProblem).first {
                    self.isLoading = false
                    self.alertQueue?.enqueue(title: "Import Refused", message: "Unsafe SSH settings in the file. \(problem)")
                    return
                }
                var newCount = 0
                var updatedCount = 0

                // Import groups - replace if name exists, add if new
                for group in importedGroups {
                    let trimmedName = group.name.trimmingCharacters(in: .whitespaces)
                    if let index = self.groups.firstIndex(where: {
                        $0.name.trimmingCharacters(in: .whitespaces) == trimmedName
                    }) {
                        // Replace existing group
                        self.groups[index] = group
                        updatedCount += 1
                    } else {
                        // Add new group
                        self.groups.append(group)
                        newCount += 1
                    }
                }
                self.saveGroups()
                self.isLoading = false

                // Show success toast
                let message: String
                if newCount > 0 && updatedCount > 0 {
                    message = "Imported \(newCount) new, updated \(updatedCount) existing"
                } else if newCount > 0 {
                    message = "Imported \(newCount) new group\(newCount == 1 ? "" : "s")"
                } else if updatedCount > 0 {
                    message = "Updated \(updatedCount) group\(updatedCount == 1 ? "" : "s")"
                } else {
                    message = "No groups imported"
                }
                self.toastQueue?.enqueue(message: message)

            case .failure(let error):
                self.isLoading = false

                // Only show error alerts, not cancellation
                if case .userCancelled = error {
                    return
                }
                self.alertQueue?.enqueue(title: "Import Failed", message: error.localizedDescription)
            }
        }
    }

    // MARK: - Tunnel Management

    /// Get tunnel runtime for a specific tunnel ID
    func getTunnelRuntime(tunnelId: UUID) -> TunnelRuntime? {
        return tunnelRuntimes[tunnelId]
    }

    /// Resolve SSH config for an instance (instance config takes precedence over group)
    /// Every ssh use goes through here, so an unsafe config (e.g. from an imported file) is refused once, here.
    func resolveSSHConfig(instance: EC2Instance, group: InstanceGroup) -> SSHConfig? {
        guard let config = instance.sshConfig ?? group.sshConfig else { return nil }
        if let problem = config.problem {
            alertQueue?.enqueue(title: "Unsafe SSH Settings", message: problem + " Fix it in the SSH settings.")
            return nil
        }
        return config
    }

    /// Start an SSH tunnel for a group
    func startTunnel(tunnel: SSHTunnel, group: InstanceGroup) {
        // Resolve bastion instance
        guard let bastionInstance = group.instances.first(where: { $0.id == tunnel.bastionInstanceId }) else {
            alertQueue?.enqueue(title: "Bastion Not Found", message: "The bastion instance for this tunnel no longer exists in the group.")
            return
        }

        // Validate bastion IP exists
        guard let bastionIP = bastionInstance.lastKnownIP else {
            alertQueue?.enqueue(title: "No IP Available", message: "Fetch the bastion instance IP first before starting the tunnel.")
            return
        }

        // Resolve SSH config
        guard let sshConfig = resolveSSHConfig(instance: bastionInstance, group: group) else {
            alertQueue?.enqueue(title: "SSH Not Configured", message: "Configure SSH settings in the group or bastion instance first.")
            return
        }

        // Validate SSH key file exists
        let expandedKeyPath = NSString(string: sshConfig.keyPath).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: expandedKeyPath) else {
            alertQueue?.enqueue(title: "SSH Key Not Found", message: "Key file does not exist: \(expandedKeyPath)")
            return
        }

        // Check if tunnel is already running
        if let existingRuntime = tunnelRuntimes[tunnel.id], existingRuntime.isConnected {
            toastQueue?.enqueue(message: "Tunnel '\(tunnel.name)' is already running")
            return
        }

        Task {
            // Port taken: adopt our own ssh tunnel, refuse anything else
            if let holder = await Self.portListener(tunnel.localPort) {
                if Self.isTunnel(holder.command, port: tunnel.localPort) {
                    runtime(for: tunnel, bastionIP: bastionIP, sshConfig: sshConfig).adopt(pid: holder.pid)
                    toastQueue?.enqueue(message: "Tunnel '\(tunnel.name)' was already running. DevDash tracks it now.")
                } else {
                    alertQueue?.enqueue(title: "Port Conflict", message: "Port \(tunnel.localPort) is in use by pid \(holder.pid): \(holder.command)")
                }
                return
            }
            runtime(for: tunnel, bastionIP: bastionIP, sshConfig: sshConfig).start()
            toastQueue?.enqueue(message: "Tunnel '\(tunnel.name)' started")
        }
    }

    /// Fresh runtime for a tunnel, subscribed for UI updates
    private func runtime(for tunnel: SSHTunnel, bastionIP: String, sshConfig: SSHConfig) -> TunnelRuntime {
        let runtime = TunnelRuntime(tunnel: tunnel, bastionIP: bastionIP, sshConfig: sshConfig)
        tunnelRuntimes[tunnel.id] = runtime
        tunnelCancellables[tunnel.id] = runtime.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        return runtime
    }

    /// Find ssh tunnels still running from an earlier DevDash session and track them,
    /// so they show as connected and can be stopped.
    func adoptRunningTunnels() async {
        for group in groups {
            for tunnel in group.tunnels where tunnelRuntimes[tunnel.id]?.isConnected != true {
                guard let holder = await Self.portListener(tunnel.localPort),
                      Self.isTunnel(holder.command, port: tunnel.localPort) else { continue }
                let bastion = group.instances.first { $0.id == tunnel.bastionInstanceId }
                let ssh = bastion.flatMap { resolveSSHConfig(instance: $0, group: group) } ?? SSHConfig()
                runtime(for: tunnel, bastionIP: bastion?.lastKnownIP ?? "", sshConfig: ssh).adopt(pid: holder.pid)
            }
        }
    }

    /// Process listening on a local TCP port, with its command line
    nonisolated static func portListener(_ port: Int) async -> (pid: pid_t, command: String)? {
        let env = ProcessEnvironment.shared.getEnvironment()
        let lsof = await ShellCommand.run("lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"], env: env)
        guard let pid = lsof.stdout.split(whereSeparator: \.isNewline).first.flatMap({ pid_t($0) }) else { return nil }
        let ps = await ShellCommand.run("ps", ["-o", "command=", "-p", "\(pid)"], env: env)
        return (pid, ps.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// True for the ssh command DevDash builds for this tunnel (`ssh -L <port>:...`)
    nonisolated static func isTunnel(_ command: String, port: Int) -> Bool {
        command.contains("ssh") && command.contains("-L \(port):")
    }

    /// Stop an SSH tunnel
    func stopTunnel(tunnelId: UUID) {
        guard let runtime = tunnelRuntimes[tunnelId] else { return }

        runtime.stop()
        toastQueue?.enqueue(message: "Tunnel '\(runtime.tunnel.name)' stopped")
    }

    /// Stop all tunnels for a group
    func stopAllTunnelsForGroup(groupId: UUID) {
        // Find all tunnels for this group
        if let group = groups.first(where: { $0.id == groupId }) {
            for tunnel in group.tunnels {
                if let runtime = tunnelRuntimes[tunnel.id], runtime.isConnected {
                    runtime.stop()
                }
            }
        }
    }

    /// Open SSH terminal session for an instance
    func openSSHTerminal(instance: EC2Instance, group: InstanceGroup) {
        // Validate IP exists
        guard let bastionIP = instance.lastKnownIP else {
            alertQueue?.enqueue(title: "No IP Available", message: "Fetch the instance IP first.")
            return
        }

        // Resolve SSH config
        guard let sshConfig = resolveSSHConfig(instance: instance, group: group) else {
            alertQueue?.enqueue(title: "SSH Not Configured", message: "Configure SSH settings in the group or instance first.")
            return
        }

        // Validate key file
        let expandedKeyPath = NSString(string: sshConfig.keyPath).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: expandedKeyPath) else {
            alertQueue?.enqueue(title: "SSH Key Not Found", message: "Key file does not exist: \(expandedKeyPath)")
            return
        }

        // Open terminal
        do {
            try TerminalLauncher.openSSH(
                host: bastionIP,
                username: sshConfig.username,
                keyPath: sshConfig.keyPath,
                customOptions: sshConfig.customOptions
            )
        } catch {
            alertQueue?.enqueue(title: "Failed to Open Terminal", message: error.localizedDescription)
        }
    }
}
