//
//  JarvisMusic.swift
//  DevDash
//
//  Jarvis controls Apple's Music app with AppleScript: play a playlist, song or artist from the library, pause,
//  resume, next, previous, shuffle, volume, and what's playing. macOS asks once to let DevDash control Music.
//  Track changes come from Music's own notification (com.apple.Music.playerInfo); the position is read once a
//  second only while the Now Playing window is open.
//

import AppKit
import Combine

@MainActor
final class JarvisMusic: ObservableObject {
    static let shared = JarvisMusic()

    struct Track: Equatable {
        var name = "", artist = "", album = ""
        var duration: Double = 0
        var position: Double = 0
        var playing = false
        var volume = 50
    }

    @Published private(set) var track: Track?
    @Published private(set) var artwork: NSImage?
    private var artworkKey = ""
    private var observer: (any NSObjectProtocol)?
    private var poll: Task<Void, Never>?
    private var watchers = 0
    /// Music's volume before Jarvis lowered it, and the lowered value.
    private var ducked: (before: Int, to: Int)?

    // MARK: AppleScript

    /// Runs a script against Music. Returns the result, or the error text.
    @discardableResult
    func run(_ body: String) -> (NSAppleEventDescriptor?, String?) {
        let source = "tell application \"Music\"\n\(body)\nend tell"
        var err: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&err)
        if let err {
            let msg = err[NSAppleScript.errorMessage] as? String ?? "Music did not respond."
            JarvisLog.write("music", "script error: \(msg)")
            return (nil, msg)
        }
        return (result, nil)
    }

    /// AppleScript string literal: quotes and backslashes escaped, so spoken text can't break out of it.
    nonisolated static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty }

    // MARK: Actions

    func playlists() -> [String] {
        let (r, _) = run("get name of every user playlist")
        guard let r else { return [] }
        return (0..<r.numberOfItems).compactMap { r.atIndex($0 + 1)?.stringValue }
    }

    /// Plays a playlist, song, artist or album from the library. Nothing given: resume.
    func play(playlist: String, song: String, artist: String) -> [String: Any] {
        if !playlist.isEmpty {
            let names = playlists()
            let hits = JarvisDevDash.match(playlist, in: names)
            guard hits.count == 1 else {
                return ["error": hits.isEmpty ? "No playlist called \(playlist). Playlists: \(names.prefix(15).joined(separator: ", "))."
                                              : "\(playlist) matches \(hits.map { names[$0] }.joined(separator: ", ")). Which one?"]
            }
            let name = names[hits[0]]
            if let e = run("play user playlist \(Self.quote(name))").1 { return ["error": e] }
            refreshSoon()
            duckSoon()
            return ["ok": true, "playing": "playlist \(name)"]
        }
        if !song.isEmpty || !artist.isEmpty {
            var cond: [String] = []
            if !song.isEmpty { cond.append("name contains \(Self.quote(song))") }
            if !artist.isEmpty { cond.append("artist contains \(Self.quote(artist))") }
            let script = """
            set found to (every track of library playlist 1 whose \(cond.joined(separator: " and ")))
            if (count of found) is 0 then return ""
            play item 1 of found
            return (name of item 1 of found) & " by " & (artist of item 1 of found)
            """
            let (r, e) = run(script)
            if let e { return ["error": e] }
            guard let what = r?.stringValue, !what.isEmpty else {
                return ["error": "Nothing in the Music library matches that. Only songs in the library can be played."]
            }
            refreshSoon()
            duckSoon()
            return ["ok": true, "playing": what]
        }
        if let e = run("play").1 { return ["error": e] }
        refreshSoon()
        return ["ok": true, "playing": "resumed"]
    }

    func control(_ action: String, value: Int?) -> [String: Any] {
        let script: String
        switch action.lowercased() {
        case "pause": script = "pause"
        case "resume", "play": script = "play"
        case "toggle": script = "playpause"
        case "next": script = "next track"
        case "previous", "back": script = "back track"
        case "stop": script = "stop"
        case "shuffle_on": script = "set shuffle enabled to true"
        case "shuffle_off": script = "set shuffle enabled to false"
        case "volume_up": script = "set sound volume to (sound volume + 15)"
        case "volume_down": script = "set sound volume to (sound volume - 15)"
        case "volume":
            guard let v = value else { return ["error": "Give a volume from 0 to 100."] }
            script = "set sound volume to \(min(100, max(0, v)))"
        default: return ["error": "Unknown action \(action)."]
        }
        if let e = run(script).1 { return ["error": e] }
        refreshSoon()
        return ["ok": true, "done": action]
    }

    // MARK: Jarvis first

    /// While a conversation is open, Music plays at 30% of its volume so Jarvis and the user are heard.
    func duck() {
        guard ducked == nil, isRunning else { return }
        let (r, _) = run("if player state is not playing then return -1\nreturn sound volume")
        guard let v = r.map({ Int($0.int32Value) }), v > 0 else { return }
        let to = max(5, v * 30 / 100)
        guard run("set sound volume to \(to)").1 == nil else { return }
        ducked = (v, to)
        JarvisLog.write("music", "lowered Music \(v) → \(to) for the conversation")
    }

    /// Puts Music's volume back, unless the user changed it meanwhile.
    func restore() {
        guard let d = ducked else { return }
        ducked = nil
        guard isRunning else { return }
        let now = Int(run("return sound volume").0?.int32Value ?? -1)
        guard now == d.to else { JarvisLog.write("music", "volume changed to \(now) during the conversation; left as is"); return }
        run("set sound volume to \(d.before)")
        JarvisLog.write("music", "restored Music volume to \(d.before)")
    }

    // MARK: Now playing

    /// Reads the current track (and the artwork when the track changed).
    func refresh() {
        guard isRunning else { track = nil; artwork = nil; return }
        let script = """
        if player state is stopped then return {"", "", "", 0, 0, false, sound volume}
        set t to current track
        return {name of t, artist of t, album of t, duration of t, player position, (player state is playing), sound volume}
        """
        guard let r = run(script).0, r.numberOfItems == 7 else { return }
        let name = r.atIndex(1)?.stringValue ?? ""
        guard !name.isEmpty else { track = nil; artwork = nil; return }
        let t = Track(name: name, artist: r.atIndex(2)?.stringValue ?? "", album: r.atIndex(3)?.stringValue ?? "",
                      duration: r.atIndex(4)?.doubleValue ?? 0, position: r.atIndex(5)?.doubleValue ?? 0,
                      playing: r.atIndex(6)?.booleanValue ?? false, volume: Int(r.atIndex(7)?.int32Value ?? 50))
        track = t
        let key = t.name + "|" + t.album
        if key != artworkKey {
            artworkKey = key
            let data = run("if (count of artworks of current track) is 0 then return missing value\nreturn data of artwork 1 of current track").0?.data
            artwork = data.flatMap { NSImage(data: $0) }
        }
    }

    /// Music started during a conversation: lower it too.
    private func duckSoon() {
        Task { try? await Task.sleep(for: .milliseconds(800)); if JarvisSession.shared.phase == .speaking { self.duck() } }
    }

    private func refreshSoon() {
        Task { try? await Task.sleep(for: .milliseconds(600)); self.refresh() }
    }

    /// Called by the Now Playing window while it is open.
    func startWatching() {
        watchers += 1
        refresh()
        if observer == nil {
            observer = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.Music.playerInfo"),
                                                                            object: nil, queue: .main) { _ in
                Task { @MainActor in JarvisMusic.shared.refresh() }
            }
        }
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, var t = self.track, t.playing else { continue }
                t.position = min(t.duration, t.position + 1)       // tick locally; the notification corrects it
                self.track = t
            }
        }
    }

    func stopWatching() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        poll?.cancel(); poll = nil
        if let o = observer { DistributedNotificationCenter.default().removeObserver(o); observer = nil }
    }
}
