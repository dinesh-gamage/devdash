//
//  GitService.swift
//  DevDash
//
//  Read and change a local git repository: branches, commit graph, remotes, status, storage.
//  Every call is `git -C <path> <args>` with an argument array (no shell). Network calls (fetch, push --delete)
//  only run from a button the user presses.
//

import Foundation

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

struct StorageReport {
    struct Item: Identifiable, Hashable { var id: String { path + hash }; let path: String; let bytes: Int64; let hash: String }
    var folderBytes: Int64 = 0
    var gitBytes: Int64 = 0
    var nodeModulesBytes: Int64?
    var packBytes: Int64 = 0
    var looseObjects = 0
    var historyLargest: [Item] = []
    var folderLargest: [Item] = []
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

    static func fetchAll(_ path: String) async throws -> String {
        let r = await git(path, ["fetch", "--all", "--prune", "--tags"])
        guard r.exitCode == 0 else { throw NSError(domain: "git", code: 1, userInfo: [NSLocalizedDescriptionKey: r.stderr]) }
        return r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)   // git fetch reports on stderr
    }

    /// Drops reflog entries and unreachable objects, then repacks. Returns bytes freed in .git.
    static func cleanUp(_ path: String) async -> Int64 {
        let before = await duBytes((path as NSString).appendingPathComponent(".git"))
        await git(path, ["reflog", "expire", "--expire=now", "--all"])
        await git(path, ["gc", "--prune=now"])
        let after = await duBytes((path as NSString).appendingPathComponent(".git"))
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

    static func storage(_ path: String) async -> StorageReport {
        var rep = StorageReport()
        rep.folderBytes = await duBytes(path)
        rep.gitBytes = await duBytes((path as NSString).appendingPathComponent(".git"))
        let nm = (path as NSString).appendingPathComponent("node_modules")
        if FileManager.default.fileExists(atPath: nm) { rep.nodeModulesBytes = await duBytes(nm) }
        for line in await git(path, ["count-objects", "-v"]).stdout.split(separator: "\n") {
            let kv = line.components(separatedBy: ": ")
            guard kv.count == 2 else { continue }
            if kv[0] == "size-pack", let k = Int64(kv[1]) { rep.packBytes = k * 1024 }
            if kv[0] == "count", let n = Int(kv[1]) { rep.looseObjects = n }
        }
        // Largest files ever committed (any branch), one entry per path.
        let objects = await git(path, ["rev-list", "--objects", "--all"]).stdout
        let sized = await git(path, ["cat-file", "--batch-check=%(objecttype) %(objectname) %(objectsize) %(rest)"], input: Data(objects.utf8)).stdout
        rep.historyLargest = await Task.detached {
            var best: [String: StorageReport.Item] = [:]
            for line in sized.split(separator: "\n") {
                let p = line.split(separator: " ", maxSplits: 3).map(String.init)
                guard p.count == 4, p[0] == "blob", let n = Int64(p[2]), n > 0 else { continue }
                if (best[p[3]]?.bytes ?? 0) < n { best[p[3]] = .init(path: p[3], bytes: n, hash: String(p[1].prefix(9))) }
            }
            return Array(best.values.sorted { $0.bytes > $1.bytes }.prefix(30))
        }.value
        // Largest files in the folder now, outside .git and node_modules.
        rep.folderLargest = await Task.detached {
            var items: [StorageReport.Item] = []
            let root = URL(fileURLWithPath: path)
            let keys: [URLResourceKey] = [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey]
            guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
            for case let url as URL in en {
                let name = url.lastPathComponent
                if name == ".git" || name == "node_modules" { en.skipDescendants(); continue }
                guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isDirectory != true else { continue }
                let n = Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
                if n > 512 * 1024 { items.append(.init(path: String(url.path.dropFirst(root.path.count + 1)), bytes: n, hash: "")) }
            }
            return Array(items.sorted { $0.bytes > $1.bytes }.prefix(30))
        }.value
        return rep
    }
}

extension Int64 {
    var bytesText: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
