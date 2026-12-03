//
//  ScriptRun.swift
//  DevDash
//
//  One run of a library script inside DevDash: bash, the service environment (askpass, $DEVDASH_SCRIPTS),
//  the script's secret variables from Credentials, live output and the exit code.
//  Used by the Scripts page and by the devdash CLI.
//

import Foundation
import Combine

@MainActor
final class ScriptRun: ObservableObject, Identifiable {
    let id = UUID()
    let script: LibraryScript
    let args: [String]
    let output = CommandOutputViewModel()
    @Published private(set) var isRunning = false
    @Published private(set) var exitCode: Int32?

    private var process: Process?
    /// Called with each chunk of output (the CLI streams it).
    var onOutput: ((String) -> Void)?
    var onExit: ((Int32) -> Void)?

    /// A test run of unsaved changes: this file and these settings instead of the saved ones.
    private let draft: (url: URL, meta: ScriptMeta)?

    init(script: LibraryScript, args: [String] = [], draft: (url: URL, meta: ScriptMeta)? = nil) {
        self.script = script
        self.args = args
        self.draft = draft
    }

    func start() {
        guard !isRunning else { return }
        let lib = ScriptLibrary.shared
        let meta = draft?.meta ?? lib.meta(for: script)
        let (secrets, missing) = SecretResolver.environment(meta.secretEnv)
        if !missing.isEmpty { emit("[Secrets] Not found: \(missing.joined(separator: ", "))\n") }

        var env = Askpass.environment(ProcessEnvironment.shared.getEnvironment(additionalVars: secrets), service: script.name)
        env["DEVDASH_SCRIPTS"] = ScriptLibrary.folderURL.path

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [(draft?.url ?? script.url).path] + args
        p.currentDirectoryURL = URL(fileURLWithPath: lib.workingDirectory(for: script))
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.emit(s) }
        }
        p.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            let rest = pipe.fileHandleForReading.readDataToEndOfFile()
            Task { @MainActor in
                guard let self else { return }
                if !rest.isEmpty, let s = String(data: rest, encoding: .utf8) { self.emit(s) }
                self.exitCode = proc.terminationStatus
                self.isRunning = false
                self.process = nil
                self.emit("\n[Exit \(proc.terminationStatus)]\n", uiOnly: true)
                self.onExit?(proc.terminationStatus)
            }
        }
        emit("$ \(script.name).sh \(args.joined(separator: " "))\(draft == nil ? "" : "   (test of unsaved changes)")\n", uiOnly: true)
        do {
            try p.run()
            process = p
            isRunning = true
            exitCode = nil
        } catch {
            emit("Failed to start: \(error.localizedDescription)\n")
            exitCode = -1
            onExit?(-1)
        }
    }

    /// SIGTERM, then SIGKILL after 2 s if it is still alive.
    func stop() {
        guard let p = process, p.isRunning else { return }
        p.terminate()
        let pid = p.processIdentifier
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak p] in
            if p?.isRunning == true { kill(pid, SIGKILL) }
        }
    }

    /// uiOnly: the command line and exit lines shown in DevDash, not sent to the CLI.
    private func emit(_ s: String, uiOnly: Bool = false) {
        output.appendLog(s)
        if !uiOnly { onOutput?(s) }
    }
}
