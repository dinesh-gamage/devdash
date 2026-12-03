//
//  RepositoryManager.swift
//  DevDash
//
//  Git repositories on this Mac and the ones to clone (copy of the repomanager app).
//  Stored in UserDefaults "repositories". Scan roots in "repositories.roots".
//  Sidebar groups in "repositories.groups": each group lists its repos in the user's order.
//  A repo is "cloned" when its folder has .git. That is checked, not stored.
//  All git calls use argument arrays (ShellCommand), never a shell string.
//

import Foundation
import AppKit
import Combine

struct RepoInstructions: Codable, Hashable {
    var clone = ""
    var setup = ""
    var run = ""
    /// Library script (Scripts tab) used instead of the setup / run text. Runs in the repository folder.
    var setupScript: String?
    var runScript: String?
}

struct Repository: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var origin: String
    var path: String?
    var instructions = RepoInstructions()
    /// Plain variables for setup / run.
    var env: [String: String] = [:]
    /// Secret variables read from Credentials when they are used. Only references are stored.
    var secretEnv: SecretEnv = [:]
    /// Branch names (or `prefix/*`) that can't be deleted here, on top of the global list.
    var protectedBranches: [String] = []
    /// A .code-workspace file VS Code opens for this repo, instead of the folder.
    var workspace: String?
    var lastScanned: Date?

    var isCloned: Bool {
        guard let path, !path.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git"))
    }

    /// Clone command, or `git clone <origin>` when none is set.
    var cloneCommand: String { instructions.clone.isEmpty ? "git clone \(origin)" : instructions.clone }

    /// Origin without scheme, user, ".git" and case, so ssh and https forms of one repo match.
    var originKey: String { Self.originKey(origin) }

    static func originKey(_ o: String) -> String {
        var s = o.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["https://", "http://", "ssh://", "git://"] where s.hasPrefix(p) { s.removeFirst(p.count) }
        if let at = s.firstIndex(of: "@"), !s[..<at].contains("/") { s = String(s[s.index(after: at)...]) }
        s = s.replacingOccurrences(of: ":", with: "/")
        if s.hasSuffix(".git") { s.removeLast(4) }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    enum CodingKeys: String, CodingKey { case id, name, origin, path, instructions, env, secretEnv, protectedBranches, workspace, lastScanned }

    init(name: String, origin: String, path: String? = nil, instructions: RepoInstructions = RepoInstructions()) {
        self.name = name
        self.origin = origin
        self.path = path
        self.instructions = instructions
    }

    /// Lenient: also reads repomanager's mongoexport ({_id: {$oid}}, missing fields).
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        origin = (try? c.decode(String.self, forKey: .origin)) ?? ""
        path = try? c.decode(String.self, forKey: .path)
        if path?.isEmpty == true { path = nil }
        instructions = (try? c.decode(RepoInstructions.self, forKey: .instructions)) ?? RepoInstructions()
        lastScanned = try? c.decode(Date.self, forKey: .lastScanned)
        env = (try? c.decode([String: String].self, forKey: .env)) ?? [:]
        secretEnv = (try? c.decode(SecretEnv.self, forKey: .secretEnv)) ?? [:]
        protectedBranches = (try? c.decode([String].self, forKey: .protectedBranches)) ?? []
        workspace = try? c.decode(String.self, forKey: .workspace)
        if name.isEmpty { name = path.map { ($0 as NSString).lastPathComponent } ?? Self.originKey(origin).components(separatedBy: "/").last ?? "repo" }
    }
}

/// A sidebar group. A repository is in at most one group. Array order = sidebar order.
struct RepoGroup: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var collapsed = false
    /// Members in the user's order.
    var repoIDs: [UUID] = []

    init(name: String) { self.name = name }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "Group"
        collapsed = (try? c.decode(Bool.self, forKey: .collapsed)) ?? false
        repoIDs = (try? c.decode([UUID].self, forKey: .repoIDs)) ?? []
    }
    private enum CodingKeys: String, CodingKey { case id, name, collapsed, repoIDs }
}

/// Export file since groups were added. Older files are a plain array of repositories.
private struct RepoExport: Codable {
    var repositories: [Repository]
    var groups: [RepoGroup]?
}

extension RepoInstructions {
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        clone = (try? c.decode(String.self, forKey: .clone)) ?? ""
        setup = (try? c.decode(String.self, forKey: .setup)) ?? ""
        run = (try? c.decode(String.self, forKey: .run)) ?? ""
        setupScript = try? c.decode(String.self, forKey: .setupScript)
        runScript = try? c.decode(String.self, forKey: .runScript)
    }
    private enum CodingKeys: String, CodingKey { case clone, setup, run, setupScript, runScript }
}

@MainActor
final class RepositoryManager: ObservableObject {
    @Published private(set) var repos: [Repository] = []
    /// Sidebar groups in the user's order.
    @Published private(set) var groups: [RepoGroup] = []
    @Published var roots: [String] {
        didSet { UserDefaults.standard.set(roots, forKey: Self.rootsKey) }
    }
    @Published private(set) var isScanning = false
    /// Branches no repository may delete here. `name` or `prefix/*`.
    @Published var protectedPatterns: [String] {
        didSet { UserDefaults.standard.set(protectedPatterns, forKey: Self.protectedKey) }
    }
    private static let protectedKey = "repositories.protectedBranches"

    /// Service (in Service Manager) that brings up the VPN, and the git hosts behind it.
    @Published var vpnServiceID: UUID? {
        didSet { UserDefaults.standard.set(vpnServiceID?.uuidString, forKey: Self.vpnServiceKey) }
    }
    @Published var vpnHosts: [String] {
        didSet { UserDefaults.standard.set(vpnHosts, forKey: Self.vpnHostsKey) }
    }
    private static let vpnServiceKey = "repositories.vpnService"
    private static let vpnHostsKey = "repositories.vpnHosts"

    private static let key = "repositories"
    private static let rootsKey = "repositories.roots"
    private static let groupsKey = "repositories.groups"
    private static let maxDepth = 20

    init() {
        let home = NSHomeDirectory()
        roots = UserDefaults.standard.stringArray(forKey: Self.rootsKey)
            ?? ["\(home)/eutech", "\(home)/personal"].filter { FileManager.default.fileExists(atPath: $0) }
        repos = StorageManager.shared.load(forKey: Self.key) ?? []
        groups = StorageManager.shared.load(forKey: Self.groupsKey) ?? []
        protectedPatterns = UserDefaults.standard.stringArray(forKey: Self.protectedKey)
            ?? ["main", "master", "develop", "dev", "release/*"]
        vpnHosts = UserDefaults.standard.stringArray(forKey: Self.vpnHostsKey) ?? ["source.iviva.com"]
        vpnServiceID = UserDefaults.standard.string(forKey: Self.vpnServiceKey).flatMap(UUID.init)
        cleanGroups()
    }

    // MARK: Protected branches

    static func matches(_ name: String, _ pattern: String) -> Bool {
        pattern.hasSuffix("*") ? name.hasPrefix(String(pattern.dropLast())) : name == pattern
    }

    /// `shortName` is the branch without its remote (main, not origin/main).
    func isProtected(_ shortName: String, in r: Repository) -> Bool {
        (protectedPatterns + r.protectedBranches).contains { Self.matches(shortName, $0) }
    }

    /// Only the repository's own list changes here. Global patterns are edited in their sheet.
    func setProtected(_ shortName: String, _ on: Bool, in r: Repository) {
        guard var copy = repo(r.id) else { return }
        if on { if !copy.protectedBranches.contains(shortName) { copy.protectedBranches.append(shortName) } }
        else { copy.protectedBranches.removeAll { $0 == shortName } }
        upsert(copy)
    }

    private func save() {
        repos.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        _ = StorageManager.shared.save(repos, forKey: Self.key)
    }

    func repo(_ id: UUID) -> Repository? { repos.first { $0.id == id } }

    func upsert(_ r: Repository) {
        if let i = repos.firstIndex(where: { $0.id == r.id }) { repos[i] = r } else { repos.append(r) }
        save()
    }

    func delete(_ id: UUID) {
        repos.removeAll { $0.id == id }
        save()
        if groups.contains(where: { $0.repoIDs.contains(id) }) {
            for i in groups.indices { groups[i].repoIDs.removeAll { $0 == id } }
            saveGroups()
        }
    }

    // MARK: Groups

    private func saveGroups() {
        _ = StorageManager.shared.save(groups, forKey: Self.groupsKey)
    }

    /// Drops ids of removed repos and keeps each repo in one group only (the first).
    private func cleanGroups() {
        let known = Set(repos.map(\.id))
        var seen = Set<UUID>()
        var changed = false
        for i in groups.indices {
            let kept = groups[i].repoIDs.filter { known.contains($0) && seen.insert($0).inserted }
            if kept != groups[i].repoIDs { groups[i].repoIDs = kept; changed = true }
        }
        if changed { saveGroups() }
    }

    func group(_ id: UUID) -> RepoGroup? { groups.first { $0.id == id } }

    /// The group a repository is in, or nil when ungrouped.
    func groupID(of repoID: UUID) -> UUID? { groups.first { $0.repoIDs.contains(repoID) }?.id }

    @discardableResult
    func addGroup(_ name: String) -> UUID {
        let g = RepoGroup(name: name.trimmingCharacters(in: .whitespaces))
        groups.append(g)
        saveGroups()
        return g.id
    }

    func renameGroup(_ id: UUID, to name: String) {
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[i].name = name.trimmingCharacters(in: .whitespaces)
        saveGroups()
    }

    /// Removes the group. Its repositories become ungrouped.
    func deleteGroup(_ id: UUID) {
        groups.removeAll { $0.id == id }
        saveGroups()
    }

    func setCollapsed(_ id: UUID, _ collapsed: Bool) {
        guard let i = groups.firstIndex(where: { $0.id == id }), groups[i].collapsed != collapsed else { return }
        groups[i].collapsed = collapsed
        saveGroups()
    }

    /// Moves a repository into a group (at the end), or out of all groups when `groupID` is nil.
    func setGroup(_ repoID: UUID, _ groupID: UUID?) {
        guard self.groupID(of: repoID) != groupID else { return }
        for i in groups.indices { groups[i].repoIDs.removeAll { $0 == repoID } }
        if let groupID, let i = groups.firstIndex(where: { $0.id == groupID }) { groups[i].repoIDs.append(repoID) }
        saveGroups()
    }

    /// Replaces the group order and members in one save (after a drag in the sidebar).
    func applyGroups(_ new: [RepoGroup]) {
        guard new != groups else { return }
        groups = new
        cleanGroups()
        saveGroups()
    }

    // MARK: Scan

    struct ScanResult { let found: Int; let added: Int; let updated: Int }

    /// Finds git folders under the roots and adds or updates them by origin. Notes are kept.
    func scan() async -> ScanResult {
        isScanning = true
        defer { isScanning = false }
        let roots = self.roots
        let found = await Task.detached(priority: .userInitiated) { Self.findRepos(roots) }.value
        let env = await Task.detached { ProcessEnvironment.shared.getEnvironment() }.value
        var added = 0, updated = 0
        let now = Date()
        for path in found {
            let r = await ShellCommand.run("git", ["-C", path, "config", "--get", "remote.origin.url"], env: env)
            let origin = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (path as NSString).lastPathComponent
            let match = repos.firstIndex { !origin.isEmpty && $0.originKey == Repository.originKey(origin) }
                ?? repos.firstIndex { $0.path == path }
            if let i = match {
                repos[i].path = path
                if !origin.isEmpty { repos[i].origin = origin }
                repos[i].lastScanned = now
                updated += 1
            } else {
                var new = Repository(name: name, origin: origin, path: path)
                new.lastScanned = now
                repos.append(new)
                added += 1
            }
        }
        save()
        return ScanResult(found: found.count, added: added, updated: updated)
    }

    /// Folders with .git under the roots. Skips dot folders, node_modules and symlinks, and doesn't look inside a repo.
    nonisolated static func findRepos(_ roots: [String]) -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        func walk(_ dir: URL, _ depth: Int) {
            guard depth <= maxDepth,
                  let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return }
            for url in items {
                let name = url.lastPathComponent
                if name.hasPrefix(".") || name == "node_modules" { continue }
                guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      v.isDirectory == true, v.isSymbolicLink != true else { continue }
                if fm.fileExists(atPath: url.appendingPathComponent(".git").path) {
                    out.append(url.path)
                } else {
                    walk(url, depth + 1)
                }
            }
        }
        for root in roots where !root.isEmpty { walk(URL(fileURLWithPath: (root as NSString).expandingTildeInPath), 0) }
        return out.sorted()
    }

    private func git(_ path: String, _ args: [String]) async -> ShellCommand.Result {
        await GitService.git(path, args)
    }

    // MARK: Environment

    /// Plain and secret variables, secrets read from Credentials now. Missing secrets are listed, not fatal.
    func environment(for r: Repository) -> (values: [String: String], missing: [String]) {
        let (secrets, missing) = SecretResolver.environment(r.secretEnv)
        return (r.env.merging(secrets) { _, s in s }, missing)
    }

    /// `KEY=value` lines. Values are single-quoted when they need it.
    static func dotenv(_ values: [String: String], mask: Set<String> = []) -> String {
        values.keys.sorted().map { k in
            let v = mask.contains(k) ? "••••••" : values[k]!
            let safe = v.range(of: #"^[A-Za-z0-9_./:@+-]*$"#, options: .regularExpression) != nil
            return "\(k)=" + (safe ? v : "'" + v.replacingOccurrences(of: "'", with: "'\\''") + "'")
        }.joined(separator: "\n") + (values.isEmpty ? "" : "\n")
    }

    /// A Terminal command that loads the variables first. They go through a 0600 temp file that is deleted
    /// right after it is read, so values are not in the command line or shell history.
    func terminalCommand(_ cmd: String, for r: Repository) throws -> String {
        let values = environment(for: r).values
        guard !values.isEmpty else { return cmd }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("devdash-env-\(UUID().uuidString).sh")
        let body = values.keys.sorted().map { "export \($0)=\(ShellCommand.quote(values[$0]!))" }.joined(separator: "\n") + "\n"
        FileManager.default.createFile(atPath: url.path, contents: Data(body.utf8), attributes: [.posixPermissions: 0o600])
        let f = ShellCommand.quote(url.path)
        return ". \(f); rm -f \(f); \(cmd)"
    }

    /// Is `.env` in this repo ignored by git? nil when not a git folder.
    func isEnvIgnored(_ r: Repository, file: String) async -> Bool? {
        guard let path = r.path, r.isCloned else { return nil }
        return await git(path, ["check-ignore", "-q", file]).exitCode == 0
    }

    // MARK: Folder

    /// Moves the local folder to the Trash. The record stays, so it can be cloned again.
    func trashFolder(of r: Repository) throws {
        guard let path = r.path else { return }
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        var copy = r
        copy.path = nil
        upsert(copy)
    }

    // MARK: Import / export

    func exportJSON() -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return (try? enc.encode(RepoExport(repositories: repos, groups: groups))) ?? Data()
    }

    /// DevDash export or repomanager's mongoexport (--jsonArray or one object per line). Upserts by origin, keeps notes that the file leaves empty.
    func importJSON(_ data: Data) throws -> (added: Int, updated: Int) {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        var items: [Repository]
        var fileGroups: [RepoGroup] = []
        if let arr = try? dec.decode([Repository].self, from: data) {
            items = arr
        } else if let file = try? dec.decode(RepoExport.self, from: data) {
            items = file.repositories
            fileGroups = file.groups ?? []
        } else {
            items = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { try? dec.decode(Repository.self, from: Data($0.utf8)) }
            if items.isEmpty { throw NSError(domain: "DevDash", code: 1, userInfo: [NSLocalizedDescriptionKey: "No repositories found in the file."]) }
        }
        var added = 0, updated = 0
        /// File id → local id, so the file's groups can find the repositories.
        var localID: [UUID: UUID] = [:]
        for item in items where !item.origin.isEmpty || item.path != nil {
            if let i = repos.firstIndex(where: { (!item.origin.isEmpty && $0.originKey == item.originKey) || (item.path != nil && $0.path == item.path) }) {
                localID[item.id] = repos[i].id
                var r = repos[i]
                if r.instructions.clone.isEmpty { r.instructions.clone = item.instructions.clone }
                if r.instructions.setup.isEmpty { r.instructions.setup = item.instructions.setup }
                if r.instructions.run.isEmpty { r.instructions.run = item.instructions.run }
                if r.instructions.setupScript == nil { r.instructions.setupScript = item.instructions.setupScript }
                if r.instructions.runScript == nil { r.instructions.runScript = item.instructions.runScript }
                if r.path == nil { r.path = item.path }
                repos[i] = r
                updated += 1
            } else {
                var r = item
                r.id = UUID()
                localID[item.id] = r.id
                repos.append(r)
                added += 1
            }
        }
        save()
        importGroups(fileGroups, localID: localID)
        return (added, updated)
    }

    /// Groups from a file join local groups of the same name (or are added). Repos already in a group stay put.
    private func importGroups(_ fileGroups: [RepoGroup], localID: [UUID: UUID]) {
        guard !fileGroups.isEmpty else { return }
        var grouped = Set(groups.flatMap(\.repoIDs))
        for fg in fileGroups {
            let name = fg.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            let i: Int
            if let found = groups.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                i = found
            } else {
                var g = RepoGroup(name: name)
                g.collapsed = fg.collapsed
                groups.append(g)
                i = groups.count - 1
            }
            for fid in fg.repoIDs {
                guard let id = localID[fid], grouped.insert(id).inserted else { continue }
                groups[i].repoIDs.append(id)
            }
        }
        cleanGroups()
        saveGroups()
    }
}
