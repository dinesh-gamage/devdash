//
//  ScriptLibrary.swift
//  DevDash
//
//  Shell scripts kept by DevDash: plain .sh files in ~/Library/Application Support/DevDash/Scripts (owner only),
//  plus scripts.json for each script's description, secret variables and where it was imported from.
//  Services, stacks and the devdash CLI run scripts from here, so there is one copy of each.
//

import Foundation
import Combine
import AppKit

struct ScriptMeta: Codable, Equatable {
    var description: String = ""
    var secretEnv: SecretEnv = [:]
    /// Original path when imported. Its folder stands in for `$(dirname "$0")`, and is the default working folder.
    var importedFrom: String?
}

struct LibraryScript: Identifiable, Hashable {
    let url: URL
    var id: String { name }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

/// A line that looks like it holds a secret written straight into the script.
struct SecretFinding: Identifiable, Hashable {
    var id: String { "\(line):\(value)" }
    let line: Int
    let text: String
    let value: String
    let suggestedName: String
}

@MainActor
final class ScriptLibrary: ObservableObject {
    static let shared = ScriptLibrary()

    @Published private(set) var all: [LibraryScript] = []
    @Published private(set) var meta: [String: ScriptMeta] = [:]

    /// Also given to every service and script run as `$DEVDASH_SCRIPTS`.
    nonisolated static let folderURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("DevDash/Scripts", isDirectory: true)
    let folder = ScriptLibrary.folderURL
    private var metaURL: URL { folder.appendingPathComponent("scripts.json") }

    private init() { reload() }

    func reload() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        all = urls.filter { $0.pathExtension == "sh" }.map(LibraryScript.init)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if let data = try? Data(contentsOf: metaURL), let m = try? JSONDecoder().decode([String: ScriptMeta].self, from: data) {
            meta = m
        }
    }

    func script(named name: String) -> LibraryScript? { all.first { $0.name == name } }
    func script(at path: String) -> LibraryScript? { all.first { $0.url.path == path } }
    func meta(for s: LibraryScript) -> ScriptMeta { meta[s.name] ?? ScriptMeta() }

    /// `bash -n` on the text: nil when it parses, else bash's error lines ("line 12: syntax error …").
    nonisolated static func syntaxErrors(in text: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-n"]
        let input = Pipe(), err = Pipe()
        p.standardInput = input
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return error.localizedDescription }
        input.fileHandleForWriting.write(Data(text.utf8))
        try? input.fileHandleForWriting.close()
        let out = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus != 0 else { return nil }
        let msg = String(decoding: out, as: UTF8.self)
            .replacingOccurrences(of: #"(?m)^\S*bash: "#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return msg.isEmpty ? "bash could not read the script." : msg
    }
    func text(of s: LibraryScript) -> String { (try? String(contentsOf: s.url, encoding: .utf8)) ?? "" }

    /// Working folder for a run: the folder it was imported from, else the home folder.
    func workingDirectory(for s: LibraryScript) -> String {
        meta(for: s).importedFrom.map { ($0 as NSString).deletingLastPathComponent } ?? NSHomeDirectory()
    }

    // MARK: Write

    func save(_ text: String, meta m: ScriptMeta, name: String) throws {
        try ensureFolder()
        let url = fileURL(for: name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        meta[clean(name)] = m
        try saveMeta()
        reload()
    }

    /// A new script from text (e.g. a repository's setup notes). Adds a shebang when missing.
    func create(name: String, text: String, description: String = "") throws -> LibraryScript {
        let n = uniqueName(name)
        let body = text.hasPrefix("#!") ? text : "#!/bin/bash\nset -u\n\n" + text + (text.hasSuffix("\n") ? "" : "\n")
        try save(body, meta: ScriptMeta(description: description), name: n)
        return script(named: n)!
    }

    func create(name: String) throws -> LibraryScript {
        let n = uniqueName(name)
        try save("#!/bin/bash\nset -u\n\n", meta: ScriptMeta(), name: n)
        return script(named: n)!
    }

    func rename(_ s: LibraryScript, to name: String) throws -> LibraryScript {
        let n = clean(name)
        guard n != s.name else { return s }
        guard script(named: n) == nil else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.moveItem(at: s.url, to: fileURL(for: n))
        meta[n] = meta.removeValue(forKey: s.name)
        try saveMeta()
        reload()
        return script(named: n)!
    }

    /// Moves the file to the Trash, so a delete can be undone in Finder.
    func delete(_ s: LibraryScript) throws {
        try FileManager.default.trashItem(at: s.url, resultingItemURL: nil)
        meta.removeValue(forKey: s.name)
        try saveMeta()
        reload()
    }

    func reveal(_ s: LibraryScript) { NSWorkspace.shared.activateFileViewerSelecting([s.url]) }

    // MARK: Import

    /// Copies scripts in. `prefix` is added to each name (e.g. "v5-"). Then, in every imported script:
    /// - `$(dirname "$0")` and `${BASH_SOURCE[0]}` forms become the original folder, so relative paths keep working;
    /// - `source`/`.` of a script that is now in the library point to `$DEVDASH_SCRIPTS/<name>.sh`.
    /// Returns the names created.
    @discardableResult
    func importScripts(_ urls: [URL], prefix: String = "") throws -> [String] {
        try ensureFolder()
        var created: [(name: String, original: URL)] = []
        for url in urls where url.pathExtension == "sh" || url.pathExtension.isEmpty {
            let text = try String(contentsOf: url, encoding: .utf8)
            let name = uniqueName(prefix + url.deletingPathExtension().lastPathComponent)
            let header = "# Imported into DevDash from \(url.path) on \(Self.day.string(from: Date()))\n"
            try save(Self.insertHeader(header, into: text), meta: ScriptMeta(importedFrom: url.path), name: name)
            created.append((name, url))
        }
        // Map original file names to library names, so `source …/svc-lib.sh` finds the library copy.
        var byFile: [String: String] = [:]
        for s in all { byFile[s.url.lastPathComponent] = s.url.lastPathComponent }
        for c in created { byFile[c.original.lastPathComponent] = "\(c.name).sh" }
        for c in created {
            guard let s = script(named: c.name) else { continue }
            let rewritten = Self.rewrite(text(of: s), originalFolder: c.original.deletingLastPathComponent().path, libraryFiles: byFile)
            try save(rewritten, meta: meta(for: s), name: s.name)
        }
        return created.map(\.name)
    }

    static func rewrite(_ text: String, originalFolder: String, libraryFiles: [String: String]) -> String {
        var t = text
        for pattern in [#"$(dirname "$0")"#, "$(dirname $0)", #"$(dirname "${BASH_SOURCE[0]}")"#, #"$(dirname "$BASH_SOURCE")"#] {
            t = t.replacingOccurrences(of: pattern, with: originalFolder)
        }
        // source/. "<anything>/<file>.sh" → source "$DEVDASH_SCRIPTS/<library file>"
        let regex = try! NSRegularExpression(pattern: #"(^|[;&|]\s*|\s)(source|\.)\s+"?([^"\s;]*/)?([\w.-]+\.sh)"?"#, options: [.anchorsMatchLines])
        let ns = t as NSString
        var out = "", last = 0
        for m in regex.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
            let file = ns.substring(with: m.range(at: 4))
            guard let lib = libraryFiles[file] else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += ns.substring(with: m.range(at: 1)) + ns.substring(with: m.range(at: 2)) + " \"$DEVDASH_SCRIPTS/\(lib)\""
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    private static func insertHeader(_ header: String, into text: String) -> String {
        guard text.hasPrefix("#!"), let nl = text.firstIndex(of: "\n") else { return header + text }
        return String(text[...nl]) + header + text[text.index(after: nl)...]
    }

    // MARK: Hard-coded secrets

    private static let secretPatterns: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: #"-P\s+'([^']+)'"#), "DB_PASSWORD"),
        (try! NSRegularExpression(pattern: #"-P\s+"([^"$]+)""#), "DB_PASSWORD"),
        // Connection strings first: "…;pwd=x;…" / "Password=x;" stop at ';'.
        (try! NSRegularExpression(pattern: #"(?:Password|pwd)=([^;"'\s]{4,})"#, options: .caseInsensitive), "DB_PASSWORD"),
        (try! NSRegularExpression(pattern: #"\b(\w*(?:PASSWORD|PASSWD|PWD|TOKEN|SECRET|API_KEY|APIKEY)\w*)=['"]?([^\s'";$]{6,})"#,
                                  options: .caseInsensitive), ""),
        (try! NSRegularExpression(pattern: #"\b(sk-[A-Za-z0-9_-]{20,})"#), "OPENAI_API_KEY"),
    ]

    /// Values that look like secrets written into the script, one per line and value.
    static func findSecrets(in text: String) -> [SecretFinding] {
        var found: [SecretFinding] = []
        for (i, line) in text.components(separatedBy: "\n").enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
            let ns = line as NSString
            for (regex, name) in secretPatterns {
                for m in regex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                    let named = m.numberOfRanges > 2
                    let value = ns.substring(with: m.range(at: named ? 2 : 1))
                    let suggested = named ? ns.substring(with: m.range(at: 1)).uppercased() : name
                    if !found.contains(where: { $0.line == i + 1 && $0.value == value }) {
                        found.append(SecretFinding(line: i + 1, text: line.trimmingCharacters(in: .whitespaces), value: value, suggestedName: suggested))
                    }
                }
            }
        }
        return found
    }

    // MARK: Helpers

    private static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()

    private func ensureFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func saveMeta() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(meta).write(to: metaURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metaURL.path)
    }

    private func clean(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: ".sh", with: "")
    }

    private func fileURL(for name: String) -> URL { folder.appendingPathComponent(clean(name)).appendingPathExtension("sh") }

    private func uniqueName(_ name: String) -> String {
        let base = clean(name)
        var n = base, i = 2
        while script(named: n) != nil { n = "\(base) \(i)"; i += 1 }
        return n
    }
}
