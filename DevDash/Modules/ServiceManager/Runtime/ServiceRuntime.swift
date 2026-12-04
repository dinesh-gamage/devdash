//
//  ServiceRuntime.swift
//  DevDash
//
//  Created by Dinesh Gamage on 2026-02-20.
//

import Foundation
import SwiftUI
import Combine

@MainActor
class ServiceRuntime: ObservableObject, Identifiable, Hashable, OutputViewDataSource {

    private(set) var config: ServiceConfig

    @Published var logs: String = ""
    @Published var isRunning: Bool = false {
        didSet { if isRunning != oldValue { updateLogTail() } }
    }
    @Published var isExternallyManaged: Bool = false
    @Published var hasPortConflict: Bool = false
    @Published var conflictingPID: Int? = nil
    @Published var errors: [LogEntry] = []
    @Published var warnings: [LogEntry] = []
    @Published var processingAction: ServiceAction? = nil
    @Published var pendingPrompt: String?     // Output that looks like a question waiting for input

    private var process: Process?
    /// The process DevDash started is still alive.
    var hasLiveProcess: Bool { process?.isRunning == true }
    /// Set when the started process ended and the check afterwards found the service stopped. Stacks use it
    /// to stop waiting for a member that failed. Cleared on each start.
    private(set) var startFailed = false
    private var pipe: Pipe?
    private var inputPipe: Pipe?              // stdin of the started process
    private var promptTask: Task<Void, Never>?
    private var tailProcess: Process?         // `tail -F` of config.logFile while running

    // Ring buffer for logs: fixed-size array of lines
    private var logLines: [String] = []
    private let maxBufferLines: Int

    // Log batching: buffer incoming data, flush on timer
    private var logBuffer = ""
    private var flushTimer: DispatchSourceTimer?

    // Store prerequisite task for cancellation
    private var prerequisiteTask: Task<Void, Never>?

    // Track if logs need rebuilding (optimization to avoid rebuilding on every flush)
    private var logsNeedRebuild = false

    // Flag set when "EADDRINUSE" is seen in a chunk (avoids full log scan at termination)
    private var seenEADDRINUSE = false

    // Cap on errors/warnings arrays to prevent unbounded memory growth
    private static let maxEntries = 500
    private static let trimToEntries = 400

    /// Pinning changes no command, so the running process is kept. The manager saves and refreshes the list.
    func setPinned(_ pinned: Bool) { config.pinned = pinned ? true : nil }

    // Identifiable conformance
    var id: UUID { config.id }

    init(config: ServiceConfig) {
        self.config = config
        self.maxBufferLines = config.maxLogLines ?? 1000
    }

    deinit {
        // Clean up resources - must happen synchronously in deinit
        prerequisiteTask?.cancel()
        flushTimer?.cancel()
        flushTimer = nil
        pipe?.fileHandleForReading.readabilityHandler = nil
        process?.terminate()
        promptTask?.cancel()
        (tailProcess?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        tailProcess?.terminate()
    }

    /// The config to run with: secret variables from Credentials merged into the environment.
    /// Built on the main actor at each action, never saved.
    private var runConfig: ServiceConfig {
        // A service that runs a library script also gets that script's secret variables.
        var secretEnv = config.script.flatMap { ScriptLibrary.shared.script(at: $0.path) }
            .map { ScriptLibrary.shared.meta(for: $0).secretEnv } ?? [:]
        secretEnv.merge(config.secretEnv ?? [:]) { _, own in own }
        guard !secretEnv.isEmpty else { return config }
        let (values, missing) = SecretResolver.environment(secretEnv)
        if !missing.isEmpty { logs += "[Secrets] Not found: \(missing.joined(separator: ", "))\n" }
        var c = config
        c.environment.merge(values) { _, secret in secret }
        return c
    }

    /// Service environment plus the password popup helpers
    nonisolated static func environment(_ config: ServiceConfig) -> [String: String] {
        var env = Askpass.environment(ProcessEnvironment.shared.getEnvironment(additionalVars: config.environment), service: config.name)
        env["DEVDASH_SCRIPTS"] = ScriptLibrary.folderURL.path
        return env
    }

    // Hashable conformance
    static func == (lhs: ServiceRuntime, rhs: ServiceRuntime) -> Bool {
        lhs.config.id == rhs.config.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(config.id)
    }

    // Parse log line for errors and warnings
    private var lineNumber = 0
    private var collectingStackTrace = false
    private var currentStackTrace: [String] = []

    private func parseLine(_ line: String) {
        lineNumber += 1
        let lowercased = line.lowercased()
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)

        // Stack trace line patterns (indented, starts with "at ", frame info, etc.)
        let isStackTraceLine = line.hasPrefix("    ") ||
                               line.hasPrefix("\t") ||
                               trimmed.hasPrefix("at ") ||
                               trimmed.contains("(") && trimmed.contains(")") && trimmed.contains(":") ||
                               trimmed.hasPrefix("File ") ||
                               trimmed.contains(LogParser.stackTraceLineRegex)

        // If we're collecting a stack trace
        if collectingStackTrace {
            if isStackTraceLine && !trimmed.isEmpty {
                currentStackTrace.append(trimmed)
                return
            } else {
                // Stack trace ended, attach to last error
                if !currentStackTrace.isEmpty, !errors.isEmpty {
                    errors[errors.count - 1].stackTrace = currentStackTrace
                }
                collectingStackTrace = false
                currentStackTrace = []
            }
        }

        // Check for errors
        for pattern in LogParser.errorPatterns {
            if lowercased.contains(pattern) {
                let entry = LogEntry(
                    message: trimmed,
                    lineNumber: lineNumber,
                    timestamp: Date(),
                    type: .error,
                    stackTrace: nil
                )
                errors.append(entry)
                if errors.count > Self.maxEntries {
                    // Use array slicing instead of removeFirst for better performance
                    errors = Array(errors.suffix(Self.trimToEntries))
                }
                collectingStackTrace = true
                currentStackTrace = []
                return
            }
        }

        // Check for warnings
        for pattern in LogParser.warningPatterns {
            if lowercased.contains(pattern) {
                let entry = LogEntry(
                    message: trimmed,
                    lineNumber: lineNumber,
                    timestamp: Date(),
                    type: .warning,
                    stackTrace: nil
                )
                warnings.append(entry)
                if warnings.count > Self.maxEntries {
                    // Use array slicing instead of removeFirst for better performance
                    warnings = Array(warnings.suffix(Self.trimToEntries))
                }
                return
            }
        }
    }

    // MARK: - Log flush (called on main queue by timer)

    private func startFlushTimer() {
        guard flushTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        // Flush every 250ms instead of 100ms to reduce UI update frequency
        // This significantly reduces CPU usage while keeping logs responsive
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            self?.flushLogBuffer()
        }
        timer.resume()
        flushTimer = timer
    }

    private func stopFlushTimer() {
        // The log tail still needs the timer
        guard tailProcess == nil else { flushLogBuffer(); return }
        flushTimer?.cancel()
        flushTimer = nil
        // Flush any remaining buffered data
        flushLogBuffer()
    }

    private func flushLogBuffer() {
        guard !logBuffer.isEmpty else {
            // If logs need rebuilding but buffer is empty, rebuild now
            if logsNeedRebuild {
                logs = logLines.joined(separator: "\n")
                logsNeedRebuild = false
            }
            return
        }

        let chunk = logBuffer
        logBuffer = ""

        // Check for EADDRINUSE in the chunk (cheap, only chunk-sized)
        if !seenEADDRINUSE && chunk.contains("EADDRINUSE") {
            seenEADDRINUSE = true
        }

        // Parse new lines and add to ring buffer
        let lines = chunk.components(separatedBy: .newlines)
        var hasNewLines = false

        for line in lines where !line.isEmpty {
            parseLine(line)

            // Add to ring buffer with proactive trimming
            logLines.append(line)
            hasNewLines = true

            if logLines.count > maxBufferLines {
                // Use array slicing instead of removeFirst for better performance
                logLines = Array(logLines.suffix(maxBufferLines))
            }
        }

        // Only rebuild logs string if we actually added lines
        if hasNewLines {
            logs = logLines.joined(separator: "\n")
            logsNeedRebuild = false
        }
    }

    // Start the service
    func start() {
        if isRunning { return }

        processingAction = .starting
        startServiceProcess()
    }

    // Internal start helper that doesn't set processingAction (for restart)
    private func startWithoutProcessingAction() async {
        await MainActor.run {
            if self.isRunning { return }
        }
        startServiceProcess()
    }

    // Core service start logic (shared by start() and restart())
    private func startServiceProcess() {
        startFailed = false
        logs = ""
        logLines = []
        errors = []
        warnings = []
        lineNumber = 0
        logBuffer = ""
        seenEADDRINUSE = false
        collectingStackTrace = false
        currentStackTrace = []

        let config = runConfig

        prerequisiteTask = Task {
            // Execute prerequisites off main
            let prereqs = config.prerequisites ?? []
            if !prereqs.isEmpty {
                // Check if cancelled before starting
                guard !Task.isCancelled else {
                    await MainActor.run { self.processingAction = nil }
                    return
                }
                await MainActor.run { self.logs += "[Prerequisites] Running \(prereqs.count) prerequisite command(s)\n" }

                for (index, prereq) in prereqs.enumerated() {
                    // Check if cancelled between prerequisites
                    guard !Task.isCancelled else {
                        await MainActor.run { self.processingAction = nil }
                        return
                    }

                    await MainActor.run { self.logs += "[Prerequisites] [\(index + 1)/\(prereqs.count)] Running: \(prereq.command)\n" }

                    let result = await Task.detached(priority: .userInitiated) { () -> (Int32, String) in
                        let task = Process()
                        task.executableURL = URL(fileURLWithPath: "/bin/zsh")
                        task.arguments = ["-c", prereq.command]
                        task.currentDirectoryURL = URL(fileURLWithPath: config.workingDirectory)
                        task.environment = Self.environment(config)
                        let pipe = Pipe()
                        task.standardOutput = pipe
                        task.standardError = pipe
                        do {
                            try task.run()
                            task.waitUntilExit()
                            let data = pipe.fileHandleForReading.readDataToEndOfFile()
                            let output = String(data: data, encoding: .utf8) ?? ""
                            return (task.terminationStatus, output)
                        } catch {
                            return (-1, error.localizedDescription)
                        }
                    }.value

                    let (exitCode, output) = result
                    if !output.isEmpty { await MainActor.run { self.logs += output } }

                    if exitCode != 0 {
                        if prereq.isRequired {
                            await MainActor.run {
                                self.logs += "[Prerequisites] ❌ Required prerequisite failed with exit code \(exitCode)\n"
                                self.logs += "[Prerequisites] Stopping service start due to required prerequisite failure\n"
                            }
                            return
                        } else {
                            await MainActor.run { self.logs += "[Prerequisites] ⚠️ Optional prerequisite failed with exit code \(exitCode), continuing...\n" }
                        }
                    } else {
                        await MainActor.run { self.logs += "[Prerequisites] ✓ Command completed successfully\n" }
                    }

                    if prereq.delay > 0 {
                        await MainActor.run { self.logs += "[Prerequisites] Waiting \(prereq.delay)s before continuing...\n" }
                        try? await Task.sleep(nanoseconds: UInt64(prereq.delay) * 1_000_000_000)

                        // Check if cancelled during delay
                        guard !Task.isCancelled else {
                            await MainActor.run { self.processingAction = nil }
                            return
                        }
                    }
                }
            }

            // Check if cancelled before port check
            guard !Task.isCancelled else {
                await MainActor.run { self.processingAction = nil }
                return
            }

            // Check port before starting
            if let port = config.port {
                let pid = await Task.detached(priority: .userInitiated) { () -> Int? in
                    let task = Process()
                    task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
                    task.arguments = ["-i", ":\(port)", "-t"]
                    let pipe = Pipe()
                    task.standardOutput = pipe
                    try? task.run()
                    task.waitUntilExit()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    let trimmed = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return trimmed.components(separatedBy: .newlines).first.flatMap { Int($0) }
                }.value

                await MainActor.run {
                    self.hasPortConflict = pid != nil
                    self.conflictingPID = pid
                    if pid != nil {
                        self.logs += "Port \(port) is already in use by process \(pid!). Click 'Kill & Restart' to stop it.\n"
                    }
                }
                if pid != nil { return }
            }

            await MainActor.run { self.logs += "[Starting] \(config.name)\n" }

            let process = Process()
            let pipe = Pipe()

            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-c", config.command]
            process.currentDirectoryURL = URL(fileURLWithPath: config.workingDirectory)
            process.environment = Self.environment(config)

            process.standardOutput = pipe
            process.standardError = pipe
            let input = Pipe()
            process.standardInput = input

            await MainActor.run {
                self.process = process
                self.pipe = pipe
                self.inputPipe = input
            }

            // Live log streaming using readabilityHandler
            // readabilityHandler is efficient - only called when data is actually ready
            let fileHandle = pipe.fileHandleForReading
            fileHandle.readabilityHandler = { [weak self] handle in
                guard let self else { return }

                // Read ALL available data in one go to minimize handler invocations
                // We use availableData here which is safe because:
                // 1. We're already inside readabilityHandler (data IS available)
                // 2. This won't spin-loop like the old code (handler only fires when data ready)
                // 3. Reading everything at once means fewer handler calls = lower CPU
                let data = handle.availableData

                guard data.count > 0, let output = String(data: data, encoding: .utf8) else {
                    return
                }

                Task { @MainActor [weak self] in
                    self?.logBuffer += output
                    self?.watchForPrompt(output)
                }
            }

            // Start the flush timer on main queue
            await MainActor.run { self.startFlushTimer() }

            // Termination handler
            process.terminationHandler = { [weak self] proc in
                Task { @MainActor [weak self] in
                    guard let self else { return }

                    // CRITICAL: Clean up pipe and handler FIRST to prevent leaks
                    self.pipe?.fileHandleForReading.readabilityHandler = nil
                    try? self.pipe?.fileHandleForReading.close()
                    self.pipe = nil
                    self.inputPipe = nil
                    self.promptTask?.cancel()
                    self.pendingPrompt = nil

                    self.stopFlushTimer()
                    self.logBuffer += "\n[Process terminated with code \(proc.terminationStatus)]\n"
                    self.flushLogBuffer()

                    if self.seenEADDRINUSE {
                        self.detectPortConflict()
                    }
                    // If a check command or port is configured, re-check true state
                    // (handles fire-and-forget launchers like `open -a Docker`)
                    // The process is gone either way. A check may still find the service running
                    // (scripts that start it in the background).
                    self.process = nil
                    if self.config.checkCommand != nil || self.config.port != nil {
                        Task {
                            await self.checkStatus()
                            if !self.isRunning { self.startFailed = true }
                        }
                    } else {
                        self.isRunning = false
                        self.startFailed = true
                    }
                    // Only clear processingAction if this is an unexpected termination
                    // If we're in a controlled stop/restart, verification will clear it
                    if self.processingAction != .stopping && self.processingAction != .restarting {
                        self.processingAction = nil
                    }
                }
            }

            do {
                try process.run()
                // Don't set isRunning immediately - let verification confirm it
                // Verification will also clear processingAction
                await verifyStarted()
            } catch {
                await MainActor.run {
                    self.logs += "Failed to start process: \(error.localizedDescription)\n"
                    self.processingAction = nil
                }
            }
        }
    }

    // Check if port is in use — runs async off main thread
    func checkPort(_ port: Int) {
        Task.detached(priority: .userInitiated) {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            task.arguments = ["-i", ":\(port)", "-t"]

            let pipe = Pipe()
            task.standardOutput = pipe

            do {
                try task.run()
                task.waitUntilExit()

                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if let output = String(data: data, encoding: .utf8) {
                    let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
                    await MainActor.run {
                        if !trimmed.isEmpty {
                            let pids = trimmed.components(separatedBy: .newlines)
                            if let firstPID = pids.first, let pid = Int(firstPID) {
                                self.hasPortConflict = true
                                self.conflictingPID = pid
                                self.logs += "[Port Check] Port \(port) is in use by PID \(pid)\n"
                            }
                        } else {
                            self.hasPortConflict = false
                            self.conflictingPID = nil
                            self.logs += "[Port Check] Port \(port) is free\n"
                        }
                    }
                }
            } catch {
                await MainActor.run {
                    self.logs += "[Port Check] Failed to check port \(port): \(error.localizedDescription)\n"
                }
            }
        }
    }

    // Detect port conflict from error logs
    func detectPortConflict() {
        guard let port = config.port else { return }
        checkPort(port)
    }

    // Check if service is running (via checkCommand or port fallback)
    // Async function that runs blocking work off main thread
    func checkStatus() async {
        let config = runConfig
        let ownedProcess = self.process

        if let checkCmd = config.checkCommand, !checkCmd.isEmpty {
            await Task.detached {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/bin/zsh")
                task.arguments = ["-c", checkCmd]
                task.currentDirectoryURL = URL(fileURLWithPath: config.workingDirectory)
                task.environment = Self.environment(config)
                do {
                    try task.run()
                    task.waitUntilExit()
                    let running = task.terminationStatus == 0
                    await MainActor.run {
                        let was = (self.isRunning, self.isExternallyManaged)
                        if running && ownedProcess == nil {
                            self.isExternallyManaged = true
                            self.isRunning = true
                        } else if running && ownedProcess != nil {
                            // We own the process and it's running
                            self.isExternallyManaged = false
                            self.isRunning = true
                        } else if !running {
                            self.isExternallyManaged = false
                            self.isRunning = ownedProcess?.isRunning ?? false
                        }
                        // Only note a change, so the regular re-check does not fill the output.
                        if was != (self.isRunning, self.isExternallyManaged) {
                            self.logs += "[Check] Service is \(running ? "running" : "not running")\(self.isExternallyManaged ? " (external)" : "")\n"
                        }
                    }
                } catch {
                    await MainActor.run {
                        self.logs += "[Check] Failed to run check command: \(error.localizedDescription)\n"
                    }
                }
            }.value
        } else if let port = config.port {
            await Task.detached {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
                task.arguments = ["-i", ":\(port)", "-t"]
                let pipe = Pipe()
                task.standardOutput = pipe
                do {
                    try task.run()
                    task.waitUntilExit()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    let trimmed = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let pid = trimmed.components(separatedBy: .newlines).first.flatMap { Int($0) }
                    await MainActor.run {
                        self.hasPortConflict = pid != nil
                        self.conflictingPID = pid
                        if pid != nil && ownedProcess == nil {
                            // Port is in use by external process
                            self.isExternallyManaged = true
                            self.isRunning = true
                        } else if pid != nil && ownedProcess != nil {
                            // We own the process and port is in use (success!)
                            self.isExternallyManaged = false
                            self.isRunning = true
                        } else if pid == nil && ownedProcess == nil {
                            // Port is free and we don't own the process - service is stopped
                            self.isExternallyManaged = false
                            self.isRunning = false
                        } else if pid == nil && ownedProcess != nil {
                            // We own a process but port is free - process may not have started yet
                            self.isExternallyManaged = false
                            self.isRunning = ownedProcess?.isRunning ?? false
                        }
                        self.logs += "[Check] Port \(port) is \(pid != nil ? "in use by PID \(pid!)" : "free")\n"
                    }
                } catch {
                    await MainActor.run {
                        self.logs += "[Check] Failed to check port \(port): \(error.localizedDescription)\n"
                    }
                }
            }.value
        } else {
            // Track by process: running while the process DevDash started is alive
            isExternallyManaged = false
            isRunning = ownedProcess?.isRunning ?? false
        }
    }

    // Kill conflicting process and restart
    func killAndRestart() {
        processingAction = .killingAndRestarting

        Task {
            // First try to use conflictingPID if available, otherwise find via port
            let targetPID: Int?
            if let conflicting = conflictingPID {
                targetPID = conflicting
            } else if let port = config.port {
                targetPID = await findPIDForPort(port)
            } else {
                targetPID = nil
            }

            guard let pid = targetPID else {
                logs += "[Kill & Start] No process found to kill\n"
                processingAction = nil
                return
            }

            // Kill the process using helper
            let success = await killProcess(pid)

            if success {
                hasPortConflict = false
                conflictingPID = nil
                isExternallyManaged = false
                logs += "[Kill & Start] Killed process \(pid)\n"

                // Wait for process to fully terminate
                try? await Task.sleep(nanoseconds: 500_000_000)

                // Start the service
                start()
                // processingAction will be cleared by start()
            } else {
                logs += "[Kill & Start] Failed to kill process \(pid)\n"
                processingAction = nil
            }
        }
    }

    // Stop the service
    func stop() {
        // Cancel any running prerequisite tasks
        prerequisiteTask?.cancel()
        prerequisiteTask = nil

        processingAction = .stopping

        Task {
            // Use the async version for actual stop logic
            await stopAsync()

            // Verify the service actually stopped
            await verifyStopped()
        }
    }

    // Restart the service
    func restart() {
        let config = runConfig
        if let restartCmd = config.restartCommand, !restartCmd.isEmpty {
            processingAction = .restarting
            Task {
                let output = await runShellCommand(restartCmd)
                if !output.isEmpty { logs += output }
                logs += "[Restart] Command completed\n"
                // Verify the service restarted successfully
                await verifyStarted()
            }
        } else {
            // No custom restart command - stop then start with proper sequencing
            processingAction = .restarting
            Task {
                // Stop the service and wait for completion
                await stopAsync()

                // Wait a bit for process to fully terminate
                try? await Task.sleep(nanoseconds: 500_000_000)

                // Start the service (without setting processingAction since we already have .restarting)
                await startWithoutProcessingAction()

                // Verify the service started successfully
                await verifyStarted()
            }
        }
    }

    // Async version of stop for proper sequencing
    private func stopAsync() async {
        await MainActor.run {
            // Don't set processingAction here - caller manages it
            self.stopFlushTimer()
            self.pipe?.fileHandleForReading.readabilityHandler = nil
        }

        let config = runConfig

        // Case 1: custom stop command
        if let stopCmd = config.stopCommand, !stopCmd.isEmpty {
            let output = await runShellCommand(stopCmd)
            await MainActor.run {
                if !output.isEmpty { self.logs += output }
                self.process = nil
                // Don't set isRunning here - let verification confirm
            }
            return
        }

        // Case 2: we own the process
        let ownedProcess = await MainActor.run { self.process }
        if let proc = ownedProcess {
            let pid = proc.processIdentifier
            proc.terminate()
            await MainActor.run {
                self.process = nil
                // Don't set isRunning here - let verification confirm
            }
            // Wait and force kill if needed
            try? await Task.sleep(nanoseconds: 500_000_000)
            let stillRunning = await Task.detached(priority: .userInitiated) { proc.isRunning }.value
            if stillRunning {
                _ = await killProcess(Int(pid))
            }
            return
        }

        // Case 3: externally managed — use port-based PID kill
        if let port = config.port {
            if let pid = await findPIDForPort(port) {
                let killed = await killProcess(pid)
                await MainActor.run {
                    self.logs += killed ? "[Stop] Killed external process \(pid) on port \(port)\n"
                                       : "[Stop] Failed to kill external process \(pid)\n"
                }
            } else {
                await MainActor.run {
                    self.logs += "[Stop] No process found on port \(port)\n"
                }
            }
            // Don't set isRunning here - let verification confirm
            await MainActor.run {
                self.hasPortConflict = false
                self.conflictingPID = nil
            }
            return
        }

        // Case 4: no way to stop
        await MainActor.run {
            self.logs += "[Stop] Cannot stop: no stop command or port configured\n"
        }
    }

    // MARK: - Private Helper Methods

    /// Find process ID listening on a specific port using lsof
    private func findPIDForPort(_ port: Int) async -> Int? {
        await Task.detached(priority: .userInitiated) { () -> Int? in
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            task.arguments = ["-i", ":\(port)", "-t"]
            let pipe = Pipe()
            task.standardOutput = pipe
            try? task.run()
            task.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let trimmed = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.components(separatedBy: .newlines).first.flatMap { Int($0) }
        }.value
    }

    /// Kill a process by PID using SIGKILL
    private func killProcess(_ pid: Int) async -> Bool {
        await Task.detached(priority: .userInitiated) { () -> Bool in
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/kill")
            task.arguments = ["-9", "\(pid)"]
            do {
                try task.run()
                task.waitUntilExit()
                return true
            } catch {
                return false
            }
        }.value
    }

    /// Run a shell command and return its output
    private func runShellCommand(_ command: String) async -> String {
        let config = runConfig
        return await Task.detached(priority: .userInitiated) { () -> String in
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/bin/zsh")
            task.arguments = ["-c", command]
            task.currentDirectoryURL = URL(fileURLWithPath: config.workingDirectory)
            task.environment = Self.environment(config)
            let pipe = Pipe()
            task.standardOutput = pipe
            task.standardError = pipe
            do {
                try task.run()
                task.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                return String(data: data, encoding: .utf8) ?? ""
            } catch {
                return "Failed: \(error.localizedDescription)\n"
            }
        }.value
    }

    // MARK: - Verification Methods

    /// Verify service started successfully (wait + check status)
    private func verifyStarted() async {
        // Wait for process to initialize
        try? await Task.sleep(nanoseconds: 500_000_000)

        // Check actual status
        await checkStatus()

        // Clear processing action after verification
        await MainActor.run {
            self.processingAction = nil
        }
    }

    /// Verify service stopped successfully
    private func verifyStopped() async {
        // Check actual status
        await checkStatus()

        // Clear processing action after verification
        await MainActor.run {
            self.processingAction = nil
        }
    }

    // MARK: - Input Prompts

    /// Output that ends without a newline, goes quiet, and reads like a question is likely a prompt waiting for input.
    private func watchForPrompt(_ chunk: String) {
        promptTask?.cancel()
        let last = chunk.components(separatedBy: .newlines).last?.trimmingCharacters(in: .whitespaces) ?? ""
        guard Self.looksLikePrompt(last) else { return }
        promptTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, self.process?.isRunning == true else { return }
            self.pendingPrompt = last
        }
    }

    /// A question has words and ends like one ("Password:", "Continue? (y/n)", "> "), or asks for a secret.
    /// Progress output does not count: dots, spinners, percentages, "waiting for SQL Server" then ". . .".
    nonisolated static func looksLikePrompt(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard t.contains(where: \.isLetter) else { return false }
        let low = t.lowercased()
        if ["password", "passphrase", "passcode", "pin for", "token:"].contains(where: low.contains) { return true }
        if low.range(of: #"\((y/n|yes/no|y/n/a)\)|\[(y/n|y/n/a|yes/no)\]"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        guard let end = t.last else { return false }
        return [":", "?", ">", "]", "#", "$"].contains(String(end)) && !t.hasSuffix("...")
    }

    /// Whether DevDash can send input (it started the process and it is still alive)
    var acceptsInput: Bool { inputPipe != nil && process?.isRunning == true }

    /// Send a line to the process stdin
    func sendInput(_ text: String) {
        pendingPrompt = nil
        guard acceptsInput, let handle = inputPipe?.fileHandleForWriting else { return }
        try? handle.write(contentsOf: Data((text + "\n").utf8))
    }

    // MARK: - Log File Tail

    /// Follow config.logFile while the service runs. `tail -F` waits for new lines, so no polling.
    private func updateLogTail() {
        if isRunning, tailProcess == nil, let file = config.logFile, !file.isEmpty {
            let tail = Process()
            let out = Pipe()
            tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
            tail.arguments = ["-n", "200", "-F", (file as NSString).expandingTildeInPath]
            tail.standardOutput = out
            tail.standardError = out
            out.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor [weak self] in self?.logBuffer += text }
            }
            do {
                try tail.run()
                tailProcess = tail
                startFlushTimer()
            } catch {
                out.fileHandleForReading.readabilityHandler = nil
                logs += "[Log] Can't follow \(file): \(error.localizedDescription)\n"
            }
        } else if !isRunning, let tail = tailProcess {
            (tail.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            tail.terminate()
            tailProcess = nil
            stopFlushTimer()
        }
    }

    // MARK: - Public Methods

    // Clear errors
    func clearErrors() {
        errors.removeAll()
    }

    // Clear warnings
    func clearWarnings() {
        warnings.removeAll()
    }
}
