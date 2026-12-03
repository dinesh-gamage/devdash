//
//  GitService.swift
//  DevDash
//
//  Read and change a local git repository: branches, commit graph, remotes, status, storage.
//  Every call is `git -C <path> <args>` with an argument array (no shell). Network calls (fetch, push --delete)
//  only run from a button the user presses.
//

import Foundation
import SwiftUI

struct GitBranch: Identifiable, Hashable {
    var id: String { ref }
    let ref: String            // refs/heads/x, refs/remotes/origin/x
    let name: String           // x, origin/x
    let remote: String?        // origin, for remote branches
    let shortName: String      // x, without the remote
    let upstream: String?
    let ahead: Int
    let behind: Int
    /// The upstream branch was deleted on the remote.
    let gone: Bool
    let date: Date
    let subject: String
    let isCurrent: Bool
    let hash: String
    var isMerged = false
    var isRemote: Bool { remote != nil }
}

struct GitCommit: Identifiable, Hashable {
    var id: String { hash }
    let hash: String
    let parents: [String]
    let author: String
    let date: Date
    let subject: String
    let refs: [String]
}

struct GitRemote: Identifiable, Hashable {
    var id: String { name }
    let name: String
    var fetchURL: String
    var pushURL: String

    /// https page for common hosts (github, gitlab, bitbucket, azure), nil otherwise.
    var webURL: URL? {
        var s = fetchURL
        if s.hasPrefix("git@"), let colon = s.firstIndex(of: ":") {
            s = "https://" + s[s.index(s.startIndex, offsetBy: 4)..<colon] + "/" + s[s.index(after: colon)...]
        } else if s.hasPrefix("ssh://") {
            s = "https://" + s.dropFirst(6).replacingOccurrences(of: "git@", with: "")
        }
        if s.hasSuffix(".git") { s.removeLast(4) }
        guard s.hasPrefix("https://") || s.hasPrefix("http://") else { return nil }
        if let at = s.range(of: "@"), let scheme = s.range(of: "://"), at.lowerBound > scheme.upperBound,
           !s[scheme.upperBound..<at.lowerBound].contains("/") {
            s.removeSubrange(scheme.upperBound..<at.upperBound)   // drop user@ from https URLs
        }
        return URL(string: s)
    }
}

struct GitStatus: Equatable {
    var branch = ""
    var detached = false
    var upstream: String?
    var ahead = 0
    var behind = 0
    var changed = 0
    var untracked = 0
    var stashes = 0
}

/// One changed file in the working tree.
struct GitChange: Identifiable, Hashable {
    var id: String { path }
    let path: String
    let oldPath: String?
    /// Two-letter porcelain code: index then worktree, "??" for untracked.
    let code: String
    var isUntracked: Bool { code == "??" }
    var label: String {
        if isUntracked { return "New" }
        let c = code.replacingOccurrences(of: " ", with: "")
        if c.contains("D") { return "Deleted" }
        if c.contains("R") { return "Renamed" }
        if c.contains("A") { return "Added" }
        if c.contains("U") { return "Conflict" }
        return "Modified"
    }
}

struct StorageReport {
    struct Item: Identifiable, Hashable {
        var id: String { path + hash }
        let path: String
        let bytes: Int64
        var hash = ""
        /// For history items: the file is no longer in the current code.
        var removed = false
    }

    enum Kind: String, CaseIterable, Identifiable {
        case code, history, loose, lfs, gitOther, dependencies, build, ignored, untracked
        var id: String { rawValue }
        var title: String {
            switch self {
            case .code: "Your code"
            case .history: "Git history"
            case .loose: "Git leftovers"
            case .lfs: "Git LFS files"
            case .gitOther: "Git internals"
            case .dependencies: "Installed dependencies"
            case .build: "Build output"
            case .ignored: "Other ignored files"
            case .untracked: "New files, not committed"
            }
        }
        var hint: String {
            switch self {
            case .code: "Committed files in the folder now."
            case .history: "Every commit on every branch and tag, packed. Shrinks only when branches or tags are removed and then compacted."
            case .loose: "Loose objects, old reflog and deleted branch data. Compact removes them."
            case .lfs: "Large files stored by Git LFS."
            case .gitOther: "Index, logs and hooks."
            case .dependencies: "node_modules, packages, virtual envs. An install restores them."
            case .build: "bin, obj, dist, build and caches. A build makes them again."
            case .ignored: "Ignored by .gitignore, such as local settings and .env files. Review before deleting."
            case .untracked: "Not committed yet and not ignored."
            }
        }
        var color: Color {
            switch self {
            case .code: .blue
            case .history: .purple
            case .loose: .pink
            case .lfs: .indigo
            case .gitOther: .gray
            case .dependencies: .orange
            case .build: .yellow
            case .ignored: .teal
            case .untracked: .green
            }
        }
    }

    struct Part: Identifiable {
        var id: Kind { kind }
        let kind: Kind
        var bytes: Int64
        var items: [Item] = []
    }

    var folderBytes: Int64 = 0
    var gitBytes: Int64 = 0
    /// Where history is stored. Outside the folder for a worktree (shared with its other worktrees).
    var gitDir = ""
    var gitDirInside = true
    var worktrees = 1
    /// Folder plus history stored elsewhere.
    var totalBytes: Int64 { gitDirInside ? folderBytes : folderBytes + gitBytes }
    var parts: [Part] = []
    var looseObjects = 0
    var historyLargest: [Item] = []
    var folderLargest: [Item] = []
    var localBranches = 0
    var tags = 0
    var remoteBranches = 0

    func part(_ k: Kind) -> Part? { parts.first { $0.kind == k } }
}

@MainActor
enum GitService {
    private static var env: [String: String]?

    private static func environment() async -> [String: String] {
        if let env { return env }
        var e = await Task.detached { ProcessEnvironment.shared.getEnvironment() }.value
        e["GIT_TERMINAL_PROMPT"] = "0"   // never wait for a password on a hidden prompt
        env = e
        return e
    }

    @discardableResult
    static func git(_ path: String, _ args: [String], input: Data? = nil) async -> ShellCommand.Result {
        await ShellCommand.run("git", ["-C", path] + args, env: await environment(), input: input)
    }

    /// stdout on success, else throws stderr.
    static func check(_ path: String, _ args: [String]) async throws -> String {
        let r = await git(path, args)
        guard r.exitCode == 0 else {
            throw NSError(domain: "git", code: Int(r.exitCode), userInfo: [NSLocalizedDescriptionKey:
                (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)])
        }
        return r.stdout
    }

    // MARK: Branches

    /// origin/HEAD's branch (e.g. origin/main), else main/master if present, else the current branch.
    static func defaultBranch(_ path: String) async -> String? {
        let head = await git(path, ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !head.isEmpty { return head }
        for b in ["main", "master"] where await git(path, ["rev-parse", "--verify", "--quiet", "refs/heads/" + b]).exitCode == 0 { return b }
        let cur = await git(path, ["branch", "--show-current"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return cur.isEmpty ? nil : cur
    }

    static func branches(_ path: String) async -> (branches: [GitBranch], base: String?) {
        let fmt = ["%(refname)", "%(refname:short)", "%(upstream:short)", "%(upstream:track,nobracket)",
                   "%(committerdate:unix)", "%(subject)", "%(HEAD)", "%(objectname:short)"].joined(separator: "%1f")
        let out = await git(path, ["for-each-ref", "--format=" + fmt, "refs/heads", "refs/remotes"]).stdout
        let base = await defaultBranch(path)
        var merged = Set<String>()
        if let base {
            merged = Set(await git(path, ["for-each-ref", "--merged", base, "--format=%(refname)", "refs/heads", "refs/remotes"])
                .stdout.split(separator: "\n").map(String.init))
        }
        var list: [GitBranch] = []
        for line in out.split(separator: "\n") {
            let f = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 8, !f[0].hasSuffix("/HEAD") else { continue }
            let isRemote = f[0].hasPrefix("refs/remotes/")
            var remote: String?, short = f[1]
            if isRemote, let slash = f[1].firstIndex(of: "/") {
                remote = String(f[1][..<slash])
                short = String(f[1][f[1].index(after: slash)...])
            }
            var ahead = 0, behind = 0
            for part in f[3].split(separator: ",") {
                let p = part.trimmingCharacters(in: .whitespaces).split(separator: " ")
                if p.count == 2, let n = Int(p[1]) { if p[0] == "ahead" { ahead = n } else if p[0] == "behind" { behind = n } }
            }
            var b = GitBranch(ref: f[0], name: f[1], remote: remote, shortName: short, upstream: f[2].isEmpty ? nil : f[2],
                              ahead: ahead, behind: behind, gone: f[3] == "gone",
                              date: Date(timeIntervalSince1970: Double(f[4]) ?? 0), subject: f[5],
                              isCurrent: f[6] == "*", hash: f[7])
            b.isMerged = merged.contains(f[0])
            list.append(b)
        }
        return (list, base)
    }

    static func deleteLocal(_ path: String, _ names: [String]) async -> [String] {
        var errors: [String] = []
        for n in names {
            do { _ = try await check(path, ["branch", "-D", "--", n]) } catch { errors.append("\(n): \(error.localizedDescription)") }
        }
        return errors
    }

    static func deleteRemote(_ path: String, _ branches: [GitBranch]) async -> [String] {
        if let e = await VPN.ensure(path: path, remotes: branches.compactMap(\.remote)) { return [e] }
        var errors: [String] = []
        for b in branches {
            guard let remote = b.remote else { continue }
            do { _ = try await check(path, ["push", remote, "--delete", b.shortName]) } catch { errors.append("\(b.name): \(error.localizedDescription)") }
        }
        return errors
    }

    /// Local branch: switch to it. Remote branch: create a local branch that tracks it (or switch if it exists).
    static func checkout(_ path: String, _ b: GitBranch) async throws {
        if b.isRemote {
            if await git(path, ["rev-parse", "--verify", "--quiet", "refs/heads/" + b.shortName]).exitCode == 0 {
                _ = try await check(path, ["switch", b.shortName])
            } else {
                _ = try await check(path, ["switch", "--track", b.name])
            }
        } else {
            _ = try await check(path, ["switch", b.shortName])
        }
    }

    /// Fetches the given remotes, pruning deleted branches. Returns errors per remote.
    static func fetch(_ path: String, remotes: [String]) async -> [String] {
        await fetchWithLog(path, remotes: remotes).errors
    }

    /// Fetches each remote and keeps what git printed, for the panel log.
    static func fetchWithLog(_ path: String, remotes: [String], log: ((String) -> Void)? = nil) async -> (output: String, errors: [String]) {
        var out = ""
        func add(_ s: String) { out += s; log?(out) }
        add("Checking VPN…\n")
        if let e = await VPN.ensure(path: path, remotes: remotes) { add(e + "\n"); return (out, [e]) }
        var errors: [String] = []
        for r in remotes {
            add("$ git fetch --prune --tags \(r)\n")
            let res = await git(path, ["fetch", "--prune", "--tags", r])
            let text = (res.stdout + res.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            add((text.isEmpty ? "Already up to date." : text) + "\n")
            if res.exitCode != 0 { errors.append("\(r): \(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines))") }
        }
        return (out, errors)
    }

    /// Pulls the current branch, fast-forward only (never makes a merge commit).
    static func pull(_ path: String) async throws -> String {
        if let e = await VPN.ensure(path: path, remotes: nil) { throw err(e) }
        let r = await git(path, ["pull", "--ff-only"])
        guard r.exitCode == 0 else { throw err(r.stderr.isEmpty ? r.stdout : r.stderr) }
        return (r.stdout + "\n" + r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Pushes the current branch. Without an upstream: to `remote` (default origin) and sets it.
    static func push(_ path: String, remote: String? = nil) async throws {
        if let e = await VPN.ensure(path: path, remotes: remote.map { [$0] }) { throw err(e) }
        let branch = await git(path, ["branch", "--show-current"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty else { throw err("Not on a branch (detached HEAD). Create a branch first.") }
        let hasUpstream = await git(path, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"]).exitCode == 0
        let args = hasUpstream && remote == nil ? ["push"] : ["push", "-u", remote ?? "origin", branch]
        let r = await git(path, args)
        guard r.exitCode == 0 else { throw err(r.stderr) }
    }

    /// Pushes one local branch to a remote and sets it as the branch's upstream.
    static func pushBranch(_ path: String, _ name: String, to remote: String) async throws -> String {
        if let e = await VPN.ensure(path: path, remotes: [remote]) { throw err(e) }
        let r = await git(path, ["push", "-u", remote, name])
        guard r.exitCode == 0 else { throw err(r.stderr) }
        return r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Commits the given files only (new and deleted files included).
    /// `oldPaths` are the old names of renamed files: committed (as removed), but not added.
    static func commit(_ path: String, message: String, files: [String], oldPaths: [String] = []) async throws {
        _ = try await check(path, ["add", "-A", "--"] + files)
        _ = try await check(path, ["commit", "-m", message, "--"] + files + oldPaths)
    }

    /// New branch from any branch or commit; optionally switch to it.
    static func createBranch(_ path: String, name: String, from start: String, checkout: Bool) async throws {
        if checkout { _ = try await check(path, ["switch", "--no-track", "-c", name, start]) }
        else { _ = try await check(path, ["branch", "--no-track", name, start]) }
    }

    static func err(_ text: String) -> NSError {
        NSError(domain: "git", code: 1, userInfo: [NSLocalizedDescriptionKey: text.trimmingCharacters(in: .whitespacesAndNewlines)])
    }

    /// Creates a local branch that follows a remote branch, without switching to it.
    static func createLocal(_ path: String, from b: GitBranch) async throws {
        _ = try await check(path, ["branch", "--track", b.shortName, b.name])
    }

    /// Checks out a remote branch's commit without making a local branch (detached HEAD).
    static func checkoutDetached(_ path: String, _ b: GitBranch) async throws {
        _ = try await check(path, ["switch", "--detach", b.name])
    }

    struct LastCommit { let hash: String; let subject: String; let author: String; let date: Date }

    static func lastCommit(_ path: String) async -> LastCommit? {
        let f = await git(path, ["log", "-1", "--format=%h%x1f%s%x1f%an%x1f%at"]).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\u{1f}")
        guard f.count == 4 else { return nil }
        return LastCommit(hash: f[0], subject: f[1], author: f[2], date: Date(timeIntervalSince1970: Double(f[3]) ?? 0))
    }


    /// The shared git folder (for a worktree, the main repository's), whether it sits inside `path`,
    /// and how many worktrees use it.
    static func gitDir(_ path: String) async -> (dir: String, inside: Bool, worktrees: Int) {
        var dir = await git(path, ["rev-parse", "--path-format=absolute", "--git-common-dir"]).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if dir.isEmpty { dir = (path as NSString).appendingPathComponent(".git") }
        dir = URL(fileURLWithPath: dir).standardizedFileURL.path
        let root = URL(fileURLWithPath: path).standardizedFileURL.path
        let wt = await git(path, ["worktree", "list", "--porcelain"]).stdout.split(separator: "\n").filter { $0.hasPrefix("worktree ") }.count
        return (dir, dir.hasPrefix(root + "/"), max(1, wt))
    }

    /// Drops reflog entries and unreachable objects, then repacks. Returns bytes freed in the git folder.
    static func cleanUp(_ path: String) async -> Int64 {
        let dir = await gitDir(path).dir
        let before = await duBytes(dir)
        await git(path, ["reflog", "expire", "--expire=now", "--all"])
        await git(path, ["gc", "--prune=now"])
        let after = await duBytes(dir)
        return max(0, before - after)
    }

    // MARK: Graph

    static func log(_ path: String, refs: [String], localOnly: Bool, limit: Int) async -> [GitCommit] {
        var args = ["log", "--topo-order", "-n", String(limit), "--format=%H%x1f%P%x1f%an%x1f%at%x1f%s%x1f%D%x1e"]
        if !refs.isEmpty { args += refs } else if localOnly { args += ["--branches", "--tags", "HEAD"] } else { args.append("--all") }
        args.append("--")
        let out = await git(path, args).stdout
        return await Task.detached {
            out.split(separator: "\u{1e}").compactMap { rec -> GitCommit? in
                let f = rec.trimmingCharacters(in: .newlines).split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
                guard f.count >= 6, !f[0].isEmpty else { return nil }
                return GitCommit(hash: f[0], parents: f[1].split(separator: " ").map(String.init), author: f[2],
                                 date: Date(timeIntervalSince1970: Double(f[3]) ?? 0), subject: f[4],
                                 refs: f[5].isEmpty ? [] : f[5].components(separatedBy: ", "))
            }
        }.value
    }

    struct CommitInfo {
        let hash: String
        let author: String
        let email: String
        let date: Date
        let committer: String
        let parents: [String]
        let message: String
        var files: [(code: String, path: String)] = []
        var localBranches: [String] = []
        var remoteBranches: [String] = []
        var tags: [String] = []
        var isPushed: Bool { !remoteBranches.isEmpty }
    }

    static func commitInfo(_ path: String, _ hash: String) async -> CommitInfo? {
        let f = await git(path, ["show", "-s", "--format=%H%x1f%an%x1f%ae%x1f%at%x1f%cn%x1f%P%x1f%B", hash]).stdout
            .components(separatedBy: "\u{1f}")
        guard f.count >= 7 else { return nil }
        var info = CommitInfo(hash: f[0].trimmingCharacters(in: .whitespacesAndNewlines), author: f[1], email: f[2],
                              date: Date(timeIntervalSince1970: Double(f[3]) ?? 0), committer: f[4],
                              parents: f[5].split(separator: " ").map(String.init),
                              message: f[6...].joined(separator: "\u{1f}").trimmingCharacters(in: .whitespacesAndNewlines))
        // Files against the first parent (merges too), or against nothing for the first commit.
        let diffArgs = info.parents.isEmpty ? ["diff-tree", "-r", "--name-status", "-M", "--root", hash]
                                            : ["diff-tree", "-r", "--name-status", "-M", info.parents[0], hash]
        info.files = await git(path, diffArgs).stdout.split(separator: "\n").compactMap { line in
            let p = line.split(separator: "\t").map(String.init)
            guard p.count >= 2 else { return nil }
            return (String(p[0].prefix(1)), p.last!)
        }
        let refs = await git(path, ["for-each-ref", "--contains", hash, "--format=%(refname)", "refs/heads", "refs/remotes", "refs/tags"]).stdout
            .split(separator: "\n").map(String.init)
        info.localBranches = refs.filter { $0.hasPrefix("refs/heads/") }.map { String($0.dropFirst(11)) }
        info.remoteBranches = refs.filter { $0.hasPrefix("refs/remotes/") && !$0.hasSuffix("/HEAD") }.map { String($0.dropFirst(13)) }
        info.tags = refs.filter { $0.hasPrefix("refs/tags/") }.map { String($0.dropFirst(10)) }
        return info
    }

    /// Diff of one file in a commit, against its first parent.
    static func commitFileDiff(_ path: String, _ hash: String, parent: String?, file: String) async -> String {
        let args = parent.map { ["diff", $0, hash, "--", file] } ?? ["show", "--format=", hash, "--", file]
        let text = await git(path, args).stdout
        return text.count > 300_000 ? String(text.prefix(300_000)) + "\n… cut" : text
    }

    static func show(_ path: String, _ hash: String) async -> String {
        await git(path, ["show", "--stat", "--format=%H%nAuthor: %an <%ae>%nDate:   %ad%n%n%B", hash]).stdout
    }

    // MARK: Remotes

    static func remotes(_ path: String) async -> [GitRemote] {
        var byName: [String: GitRemote] = [:]
        var order: [String] = []
        for line in await git(path, ["remote", "-v"]).stdout.split(separator: "\n") {
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard p.count >= 3 else { continue }
            if byName[p[0]] == nil { byName[p[0]] = GitRemote(name: p[0], fetchURL: "", pushURL: ""); order.append(p[0]) }
            if p[2] == "(fetch)" { byName[p[0]]!.fetchURL = p[1] } else { byName[p[0]]!.pushURL = p[1] }
        }
        return order.compactMap { byName[$0] }
    }

    // MARK: Status

    static func status(_ path: String) async -> GitStatus {
        var s = GitStatus()
        let out = await git(path, ["status", "--porcelain=v1", "-b"]).stdout
        for (i, line) in out.split(separator: "\n").enumerated() {
            if i == 0, line.hasPrefix("## ") {
                let head = line.dropFirst(3)
                if head.hasPrefix("HEAD (no branch)") { s.detached = true; continue }
                let parts = head.components(separatedBy: " [")
                let names = parts[0].components(separatedBy: "...")
                s.branch = names[0].replacingOccurrences(of: "No commits yet on ", with: "")
                s.upstream = names.count > 1 ? names[1] : nil
                if parts.count > 1 {
                    for t in parts[1].dropLast().components(separatedBy: ", ") {
                        let kv = t.split(separator: " ")
                        if kv.count == 2, let n = Int(kv[1]) { if kv[0] == "ahead" { s.ahead = n } else { s.behind = n } }
                    }
                }
            } else if line.hasPrefix("??") { s.untracked += 1 } else { s.changed += 1 }
        }
        s.stashes = await git(path, ["stash", "list"]).stdout.split(separator: "\n").count
        return s
    }

    // MARK: Storage

    static func duBytes(_ path: String) async -> Int64 {
        let r = await ShellCommand.run("/usr/bin/du", ["-sk", path], env: await environment())
        return (Int64(r.stdout.split(separator: "\t").first.map(String.init) ?? "") ?? 0) * 1024
    }

    static let dependencyFolders: Set<String> = ["node_modules", "bower_components", "packages", ".venv", "venv", "Pods", "vendor", ".gradle", ".yarn", ".pnpm-store"]
    static let buildFolders: Set<String> = ["bin", "obj", "dist", "build", "out", ".next", ".nuxt", "target", "coverage", ".cache",
                                            ".parcel-cache", ".turbo", "DerivedData", ".angular", ".svelte-kit", "TestResults"]

    /// du -sk for many paths in few calls. Returns bytes per path.
    static func duMany(_ paths: [String]) async -> [String: Int64] {
        var out: [String: Int64] = [:]
        let env = await environment()
        for chunk in stride(from: 0, to: paths.count, by: 200).map({ Array(paths[$0..<min($0 + 200, paths.count)]) }) {
            let r = await ShellCommand.run("/usr/bin/du", ["-sk"] + chunk, env: env)
            for line in r.stdout.split(separator: "\n") {
                let p = line.split(separator: "\t", maxSplits: 1)
                if p.count == 2, let k = Int64(p[0]) { out[String(p[1])] = k * 1024 }
            }
        }
        return out
    }

    private static func lines(_ s: String) -> [String] { s.split(separator: "\n").map(String.init).filter { !$0.isEmpty } }

    static func storage(_ path: String) async -> StorageReport {
        var rep = StorageReport()
        let g = await gitDir(path)
        let gitDir = g.dir
        rep.gitDir = g.dir
        rep.gitDirInside = g.inside
        rep.worktrees = g.worktrees
        func abs(_ rel: String) -> String { (path as NSString).appendingPathComponent(rel.hasSuffix("/") ? String(rel.dropLast()) : rel) }

        rep.folderBytes = await duBytes(path)
        rep.gitBytes = await duBytes(gitDir)
        var pack: Int64 = 0, loose: Int64 = 0
        for line in await git(path, ["count-objects", "-v"]).stdout.split(separator: "\n") {
            let kv = line.components(separatedBy: ": ")
            guard kv.count == 2, let n = Int64(kv[1]) else { continue }
            switch kv[0] {
            case "size-pack": pack = n * 1024
            case "size", "size-garbage": loose += n * 1024
            case "count": rep.looseObjects = Int(n)
            default: break
            }
        }
        let lfsDir = (gitDir as NSString).appendingPathComponent("lfs")
        let lfs = FileManager.default.fileExists(atPath: lfsDir) ? await duBytes(lfsDir) : 0

        // Ignored and untracked, as git sees them (folders collapsed).
        let ignored = lines(await git(path, ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory"]).stdout)
        let untracked = lines(await git(path, ["ls-files", "--others", "--exclude-standard", "--directory"]).stdout)
        let sizes = await duMany((ignored + untracked).map(abs))
        var deps: [StorageReport.Item] = [], build: [StorageReport.Item] = [], other: [StorageReport.Item] = []
        for rel in ignored {
            let item = StorageReport.Item(path: rel, bytes: sizes[abs(rel)] ?? 0)
            let name = (rel.hasSuffix("/") ? String(rel.dropLast()) : rel).components(separatedBy: "/").last ?? rel
            if rel.hasSuffix("/") && dependencyFolders.contains(name) { deps.append(item) }
            else if rel.hasSuffix("/") && buildFolders.contains(name) { build.append(item) }
            else { other.append(item) }
        }
        let new = untracked.map { StorageReport.Item(path: $0, bytes: sizes[abs($0)] ?? 0) }
        func total(_ l: [StorageReport.Item]) -> Int64 { l.reduce(0) { $0 + $1.bytes } }
        func sorted(_ l: [StorageReport.Item]) -> [StorageReport.Item] { l.sorted { $0.bytes > $1.bytes } }
        let outside = total(deps) + total(build) + total(other) + total(new)
        rep.parts = [
            .init(kind: .code, bytes: max(0, rep.folderBytes - (g.inside ? rep.gitBytes : 0) - outside)),
            .init(kind: .history, bytes: pack),
            .init(kind: .loose, bytes: loose),
            .init(kind: .lfs, bytes: lfs),
            .init(kind: .gitOther, bytes: max(0, rep.gitBytes - pack - loose - lfs)),
            .init(kind: .dependencies, bytes: total(deps), items: sorted(deps)),
            .init(kind: .build, bytes: total(build), items: sorted(build)),
            .init(kind: .ignored, bytes: total(other), items: sorted(other)),
            .init(kind: .untracked, bytes: total(new), items: sorted(new)),
        ].filter { $0.bytes > 0 }

        rep.localBranches = lines(await git(path, ["for-each-ref", "--format=%(refname)", "refs/heads"]).stdout).count
        rep.remoteBranches = lines(await git(path, ["for-each-ref", "--format=%(refname)", "refs/remotes"]).stdout).filter { !$0.hasSuffix("/HEAD") }.count
        rep.tags = lines(await git(path, ["tag", "-l"]).stdout).count

        // Largest files ever committed (any branch), one entry per path, marked when no longer in the code.
        let objects = await git(path, ["rev-list", "--objects", "--all"]).stdout
        let sized = await git(path, ["cat-file", "--batch-check=%(objecttype) %(objectname) %(objectsize) %(rest)"], input: Data(objects.utf8)).stdout
        let current = Set(lines(await git(path, ["ls-files"]).stdout))
        rep.historyLargest = await Task.detached {
            var best: [String: StorageReport.Item] = [:]
            for line in sized.split(separator: "\n") {
                let p = line.split(separator: " ", maxSplits: 3).map(String.init)
                guard p.count == 4, p[0] == "blob", let n = Int64(p[2]), n > 0 else { continue }
                if (best[p[3]]?.bytes ?? 0) < n {
                    best[p[3]] = .init(path: p[3], bytes: n, hash: String(p[1].prefix(9)), removed: !current.contains(p[3]))
                }
            }
            return Array(best.values.sorted { $0.bytes > $1.bytes }.prefix(25))
        }.value
        // Largest files in the folder now, outside .git and dependency folders.
        let skip = dependencyFolders
        rep.folderLargest = await Task.detached {
            var items: [StorageReport.Item] = []
            let root = URL(fileURLWithPath: path)
            let keys: [URLResourceKey] = [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey]
            guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
            for case let url as URL in en {
                let name = url.lastPathComponent
                if name == ".git" || skip.contains(name) { en.skipDescendants(); continue }
                guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isDirectory != true else { continue }
                let n = Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
                if n > 512 * 1024 { items.append(.init(path: String(url.path.dropFirst(root.path.count + 1)), bytes: n)) }
            }
            return Array(items.sorted { $0.bytes > $1.bytes }.prefix(25))
        }.value
        return rep
    }

    // MARK: Safety checks

    /// Commits on a local branch that are on no remote branch. 0 = everything is pushed somewhere.
    static func unpushedCount(_ path: String, branch: String) async -> Int {
        Int(await git(path, ["rev-list", "--count", "refs/heads/" + branch, "--not", "--remotes"]).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// Commits only reachable from this remote branch (in no other branch, local or remote, or tag).
    static func onlyHereCount(_ path: String, ref: String) async -> Int {
        Int(await git(path, ["rev-list", "--count", ref, "--not", "--exclude=" + ref, "--all"]).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    // MARK: Free up space

    /// Branches checked out in any worktree of this repository. Git refuses to delete them.
    static func checkedOutBranches(_ path: String) async -> Set<String> {
        Set(await git(path, ["worktree", "list", "--porcelain"]).stdout.split(separator: "\n")
            .filter { $0.hasPrefix("branch refs/heads/") }.map { String($0.dropFirst("branch refs/heads/".count)) })
    }

    static func tags(_ path: String) async -> [String] { lines(await git(path, ["tag", "-l"]).stdout) }

    static func deleteTags(_ path: String, _ names: [String]) async {
        for chunk in stride(from: 0, to: names.count, by: 200).map({ Array(names[$0..<min($0 + 200, names.count)]) }) {
            await git(path, ["tag", "-d"] + chunk)
        }
    }

    /// Remote-tracking branches that no local branch follows, except the default branch.
    static func unusedRemoteRefs(_ path: String) async -> [String] {
        let tracked = Set(lines(await git(path, ["for-each-ref", "--format=%(upstream)", "refs/heads"]).stdout))
        let head = await git(path, ["symbolic-ref", "refs/remotes/origin/HEAD"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return lines(await git(path, ["for-each-ref", "--format=%(refname)", "refs/remotes"]).stdout)
            .filter { !$0.hasSuffix("/HEAD") && !tracked.contains($0) && $0 != head }
    }

    static func deleteRefs(_ path: String, _ refs: [String]) async {
        let input = refs.map { "delete \($0)\n" }.joined()
        await git(path, ["update-ref", "--stdin"], input: Data(input.utf8))
    }

    // MARK: Changes

    static func changes(_ path: String) async -> [GitChange] {
        let out = await git(path, ["status", "--porcelain=v1", "-z", "--untracked-files=all"]).stdout
        var list: [GitChange] = []
        var parts = out.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        while let e = parts.popFirst(), e.count > 3 {
            let code = String(e.prefix(2))
            var old: String?
            if code.contains("R") || code.contains("C") { old = parts.popFirst() }
            list.append(GitChange(path: String(e.dropFirst(3)), oldPath: old, code: code))
        }
        return list
    }

    static func diff(_ path: String, _ c: GitChange) async -> String {
        let r: ShellCommand.Result
        if c.isUntracked {
            r = await git(path, ["diff", "--no-index", "--", "/dev/null", c.path])
        } else {
            let hasHead = await git(path, ["rev-parse", "--verify", "--quiet", "HEAD"]).exitCode == 0
            r = await git(path, ["diff"] + (hasHead ? ["HEAD"] : ["--cached"]) + ["--", c.path] + (c.oldPath.map { [$0] } ?? []))
        }
        let text = r.stdout
        return text.count > 400_000 ? String(text.prefix(400_000)) + "\n… cut, the diff is too long to show" : text
    }
}

extension Int64 {
    var bytesText: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

// MARK: - VPN

/// Some git hosts sit behind a VPN. Before a network git call, if a remote's host is one of them,
/// make sure the linked VPN service (Service Manager) runs: start it and wait while the user types the
/// VPN password in its own prompt.
@MainActor
enum VPN {
    static var manager: RepositoryManager { RepositoriesState.shared.manager }

    /// The linked service, else a service with "vpn" in its name.
    static var service: ServiceInfo? {
        let list = ServiceManagerState.shared.manager.servicesList
        if let id = manager.vpnServiceID { return list.first { $0.id == id } }
        return list.first { $0.name.localizedCaseInsensitiveContains("vpn") }
    }

    static func host(of url: String) -> String {
        Repository.originKey(url).components(separatedBy: "/").first ?? ""
    }

    static func needsVPN(_ url: String) -> Bool {
        let h = host(of: url)
        return !h.isEmpty && manager.vpnHosts.contains { h == $0.lowercased() || h.hasSuffix("." + $0.lowercased()) }
    }

    /// Hosts of the given remotes (all remotes when nil) that need the VPN.
    static func needed(path: String, remotes: [String]?) async -> Bool {
        let list = await GitService.remotes(path)
        return list.filter { remotes == nil || remotes!.contains($0.name) }.contains { needsVPN($0.fetchURL) || needsVPN($0.pushURL) }
    }

    static func isUp() async -> Bool? {
        guard let s = service, let rt = ServiceManagerState.shared.manager.getRuntime(id: s.id) else { return nil }
        await rt.checkStatus()
        return rt.isRunning
    }

    /// nil when fine to go on, else why not.
    static func ensure(path: String, remotes: [String]?) async -> String? {
        guard await needed(path: path, remotes: remotes) else { return nil }
        return await ensureUp()
    }

    static func ensure(url: String) async -> String? {
        needsVPN(url) ? await ensureUp() : nil
    }

    static func ensureUp() async -> String? {
        guard let s = service, let rt = ServiceManagerState.shared.manager.getRuntime(id: s.id) else {
            return "This remote needs the VPN, and no VPN service is linked. Link one in Repositories › VPN."
        }
        await rt.checkStatus()
        if rt.isRunning { return nil }
        RepositoriesState.shared.toastQueue.enqueue(message: "Starting \(s.name). Enter the VPN password if asked.")
        if rt.processingAction == nil { rt.start() }
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if rt.isRunning { try? await Task.sleep(nanoseconds: 2_000_000_000); return nil }   // give routes a moment
            if rt.processingAction == nil && !rt.hasLiveProcess && rt.startFailed { break }
        }
        return "\(s.name) did not start. Open it in Service Manager for its logs."
    }
}
