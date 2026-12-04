//
//  JarvisSession.swift
//  DevDash
//
//  One Jarvis conversation: mic + speaker (JarvisAudio) wired to a Gemini Live socket (GeminiLive).
//  Opened by ⌥J (later the wake word). Ends on ⌥J, Esc, "goodbye", or 30 s with nobody talking.
//  Nothing runs and no socket is open while Jarvis is closed.
//

import Foundation
import SwiftUI
import Combine

@MainActor
final class JarvisSession: ObservableObject {
    static let shared = JarvisSession()

    enum Phase: Equatable { case off, connecting, listening, speaking, working, failed(String) }

    struct Line: Identifiable, Equatable {
        enum Who { case you, jarvis, note, action }
        let id = UUID()
        let who: Who
        var text: String
        let at = Date()
    }

    @Published private(set) var phase: Phase = .off {
        didSet {
            guard phase != oldValue else { return }
            JarvisLog.write("session", "phase \(oldValue) → \(phase)")
            duckForSpeech()
        }
    }
    private var unduck: Task<Void, Never>?

    /// Other sound goes quiet only while Jarvis speaks, and comes back a moment after it stops.
    private func duckForSpeech() {
        if phase == .speaking {
            unduck?.cancel(); unduck = nil
            audio?.setDucking(true)
            JarvisMusic.shared.duck()
        } else if unduck == nil {
            unduck = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1200))
                guard let self, !Task.isCancelled else { return }
                self.unduck = nil
                guard self.phase != .speaking else { return }
                self.audio?.setDucking(false)
                JarvisMusic.shared.restore()
            }
        }
    }
    @Published private(set) var micLevel: Float = 0
    /// True while the mic picks up a voice (with a short hold), for the HUD's "HEARING YOU".
    @Published private(set) var hearing = false
    private var lastLoud = Date.distantPast
    @Published private(set) var voiceLevel: Float = 0
    /// What you said and what Jarvis said in the current turn (the panel's captions).
    @Published private(set) var heard = ""
    @Published private(set) var said = ""
    /// The whole conversation since DevDash started (the module page).
    @Published private(set) var history: [Line] = []
    /// A change waiting for the user's yes (the panel shows Yes / No).
    @Published private(set) var ask: String?
    /// The user's words with their time, for checking a yes.
    private var userWords: [(at: Date, text: String)] = []

    static let idleLimit: TimeInterval = 60
    static let apiKeyName = "jarvis.gemini.apiKey"

    @AppStorage("jarvis.model") var model = "gemini-3.8-live"
    @AppStorage("jarvis.voice") var voice = "Charon"

    private var audio: JarvisAudio?
    private var live: GeminiLive?
    private var resumeHandle: String?
    private var lastActivity = Date()
    private var idleTimer: Timer?
    private var turnOpen = false
    private var endAfterReply = false
    private var reconnecting = false
    private var greetPending = false
    /// Closing after a quiet minute: Jarvis says "Going to standby." and its windows close with it.
    private var standingBy = false
    /// Set when a reply turns into a stage note ("<no speech>"): the rest of its audio is dropped.
    private var muteReply = false
    /// Mic chunks received, for the "no sound" check after start.
    private var micChunks = 0
    /// The user's sentence for this turn is already logged (a second reply after a tool must not log it again).
    private var heardLogged = false
    /// Asked once per conversation whether to close Jarvis's windows before ending.
    private var askedAboutWindows = false
    /// This conversation, for the memory log.
    private var convID: UUID?
    /// Gemini's Google Search tool. Turned off for the rest of this DevDash run if the free tier refuses it.
    private var useSearch = true
    /// The current connection; nil once torn down.
    private var connection: UUID?

    var isActive: Bool { phase != .off && !isFailed }
    private var isFailed: Bool { if case .failed = phase { return true } else { return false } }

    // MARK: Key

    var hasKey: Bool { KeychainManager.shared.exists(Self.apiKeyName) }

    func saveKey(_ key: String) throws {
        try KeychainManager.shared.save(key.trimmingCharacters(in: .whitespacesAndNewlines), for: Self.apiKeyName)
        objectWillChange.send()
    }

    func removeKey() {
        try? KeychainManager.shared.delete(Self.apiKeyName)
        objectWillChange.send()
    }

    func loadKey() -> String? { try? KeychainManager.shared.retrieve(Self.apiKeyName) }

    // MARK: Start / stop

    func toggle() { isActive ? stop() : start() }

    /// greet: opened by "Hey Jarvis" with nothing after it, so Jarvis says a short hello first.
    func start(greet: Bool = false) {
        guard !isActive else { return }
        greetPending = greet
        convID = UUID()
        askedAboutWindows = false
        standingBy = false
        JarvisDuck.shared.release()          // the conversation runs its own voice processing
        JarvisMusic.shared.startWatching()
        JarvisUsage.shared.conversationStarted()
        JarvisLog.write("session", "start model=\(model) voice=\(voice)")
        WakeListener.shared.pause()
        JarvisPreview.shared.stop(hide: false)
        JarvisPanelController.shared.show()
        let key = loadKey()
        JarvisLog.write("session", key == nil ? "no key in vault" : "key loaded (\(key!.count) chars)")
        guard let key, !key.isEmpty else {
            fail("Add your Gemini API key in DevDash › Jarvis first.")
            return
        }
        phase = .connecting
        heard = ""; said = ""
        endAfterReply = false
        resumeHandle = nil
        lastActivity = Date()

        let a = JarvisAudio()
        a.onMic = { [weak self] pcm, level in
            Task { @MainActor in self?.micChunk(pcm, level) }
        }
        a.onSpeakerLevel = { [weak self] level in
            Task { @MainActor in self?.voiceLevel = level }
        }
        a.onPlaybackDrained = { [weak self] in
            Task { @MainActor in self?.playbackDrained() }
        }
        a.onDeviceChange = { [weak self] in
            Task { @MainActor in self?.restartAudio() }
        }
        audio = a
        connect(key: key)
        do {
            try a.start(preferBuiltIn: WakeListener.shared.preferBuiltIn)
        } catch {
            fail(error.localizedDescription)
            return
        }
        watchMic()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIdle() }
        }
    }

    func stop() {
        JarvisLog.write("session", "stop")
        if standingBy { JarvisStage.shared.closeAll(); standingBy = false }
        if convID != nil { JarvisMusic.shared.restore(); JarvisMusic.shared.stopWatching(); JarvisUsage.shared.conversationEnded() }
        hearing = false
        if let c = convID, let key = loadKey() { JarvisMemory.shared.summarize(c, apiKey: key) }
        convID = nil
        teardown()
        phase = .off
        if JarvisTools.pending != nil { _ = JarvisTools.cancel() }
        JarvisPanelController.shared.hide()
        WakeListener.shared.resume()
    }

    /// Typed instead of spoken (from the module page).
    func send(text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if !isActive { start() }
        add(.you, t)
        heard = t
        userWords.append((Date(), t))
        live?.sendText(t)
        lastActivity = Date()
    }

    func clearHistory() { history = [] }

    /// A note for the model to speak (a reminder that came due), not shown as something the user said.
    func say(_ text: String) {
        guard isActive else { return }
        live?.sendText(text)
        lastActivity = Date()
    }

    /// True when a reply is clearly in another language: a non-Latin script, Spanish marks, or several
    /// everyday Spanish, French or Portuguese words. One accented loanword (café) is not enough.
    nonisolated static func notEnglish(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard letters.count >= 6 else { return false }
        if text.contains("¿") || text.contains("¡") { return true }
        let nonLatin = letters.filter { $0.value > 0x24F }.count
        if Double(nonLatin) / Double(letters.count) > 0.2 { return true }
        let foreignWords: Set<String> = ["que", "estoy", "está", "estás", "para", "aquí", "pero", "como", "muy", "gracias",
                                         "hola", "puedo", "necesites", "ayudar", "usted", "también", "je", "suis", "vous",
                                         "est", "avec", "pour", "merci", "você", "não", "obrigado", "siempre", "me"]
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        let hits = words.filter { foreignWords.contains($0) }.count
        return hits >= 2 && Double(hits) / Double(max(words.count, 1)) >= 0.2
    }

    func showAsk(_ question: String?) {
        ask = question
        JarvisDialogController.shared.confirm(question) { [weak self] yes in self?.answerAsk(yes) }
        if let question { JarvisLog.write("session", "asking: \(question)") }
    }

    /// true for a clear yes, false for a no, nil if the user has said neither since `since`.
    func saidYes(since: Date) -> Bool? {
        Self.yesVerdict(userWords.filter { $0.at >= since }.map(\.text).joined(separator: " "))
    }

    /// Pure, so it is tested: a no word wins over a yes word.
    nonisolated static func yesVerdict(_ text: String) -> Bool? {
        let words = Set(JarvisDevDash.match_normalize(text).split(separator: " ").map(String.init))
        guard !words.isEmpty else { return nil }
        if !words.isDisjoint(with: ["no", "nope", "don't", "dont", "cancel", "stop", "wait", "not"]) { return false }
        let yes: Set<String> = ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "go", "confirm", "confirmed",
                                "proceed", "absolutely", "correct", "affirmative", "please", "do"]
        return words.isDisjoint(with: yes) ? nil : true
    }

    /// The panel's Yes / No buttons.
    func answerAsk(_ yes: Bool) {
        guard ask != nil else { return }
        if yes {
            phase = .working
            Task { @MainActor in
                let result = await JarvisTools.runPending()
                self.add(result["error"] == nil ? .action : .note, Self.toolNote("devdash_control", result))
                if self.phase == .working { self.phase = .listening }
                self.live?.sendText("(I pressed Yes on the panel. Result: \(result). Tell me in a few words.)")
            }
        } else {
            _ = JarvisTools.cancel()
            live?.sendText("(I pressed No on the panel. Do not make the change.)")
        }
        lastActivity = Date()
    }

    // MARK: Wiring

    private func connect(key: String) {
        // Events from a connection that has been closed (late audio after "bye") are dropped.
        let token = UUID()
        connection = token
        let l = GeminiLive(
            onEvent: { [weak self] e in Task { @MainActor in
                guard let self, self.connection == token || self.reconnecting else { return }
                self.handle(e)
            } },
            onEnd: { [weak self] end in Task { @MainActor in
                guard let self, self.connection == token else { return }
                self.ended(end)
            } }
        )
        live = l
        l.connect(apiKey: key, config: LiveConfig(model: model, voice: voice, instructions: Self.instructions(memory: JarvisDefaults.shared.context + "\n" + JarvisMemory.shared.context(current: convID)),
                                                  tools: JarvisTools.liveTools(search: useSearch),
                                                  resumeHandle: resumeHandle))
    }

    private var micStats = (chunks: 0, bytes: 0, peak: Float(0), since: Date())

    private func micChunk(_ pcm: Data, _ level: Float) {
        micChunks &+= 1
        micLevel = level
        if level > 0.15 { lastLoud = Date() }
        let nowHearing = phase == .listening && Date().timeIntervalSince(lastLoud) < 0.5
        if nowHearing != hearing { hearing = nowHearing }
        micStats.chunks += 1; micStats.bytes += pcm.count; micStats.peak = max(micStats.peak, level)
        if Date().timeIntervalSince(micStats.since) >= 5 {
            JarvisLog.write("audio", "mic: \(micStats.chunks) chunks, \(micStats.bytes / 1024) KB in 5 s, peak level \(String(format: "%.2f", micStats.peak)), sending=\(phase != .connecting)")
            micStats = (0, 0, 0, Date())
        }
        guard phase != .connecting else { return }
        // Without echo cancellation Jarvis would hear itself and stop talking: mute the mic while it speaks.
        if audio?.echoCancel == false, audio?.isPlaying == true { return }
        live?.sendAudio(pcm)
    }

    private func handle(_ e: LiveEvent) {
        switch e {
        case .setupComplete:
            reconnecting = false
            if phase == .connecting { phase = .listening }
            if greetPending {
                greetPending = false
                live?.sendText("(wake)")
            }
        case .audio(let pcm):
            guard !muteReply else { return }      // the rest of a reply that turned into a stage note
            audio?.play(pcm)
            phase = .speaking
            lastActivity = Date()
        case .inputText(let t):
            if !turnOpen { heard = ""; said = ""; turnOpen = true; heardLogged = false; add(.you, "") }
            heard += t
            appendToLast(.you, t)
            userWords.append((Date(), t))
            if userWords.count > 200 { userWords.removeFirst(100) }
            lastActivity = Date()
            let low = heard.lowercased()
            // Backup goodbye: not while windows are open, so the model first asks whether to close them.
            if Self.isGoodbye(low), JarvisStage.shared.windows.isEmpty || askedAboutWindows {
                JarvisLog.write("session", "goodbye phrase heard"); endAfterReply = true
            }
        case .outputText(let t):
            if history.last?.who != .jarvis { add(.jarvis, "") }
            said += t
            lastActivity = Date()
            // "<no speech>{pause}": the model describing silence. Stop the voice and keep the note out of the text.
            if !muteReply, t.contains("<") || t.contains("{") || said.contains("<no") || said.contains("{pause") {
                muteReply = true
                audio?.flush()
                JarvisLog.write("turn", "stage note in reply, muted: \(said)")
            }
            appendToLast(.jarvis, Self.stripNotes(t))
        case .interrupted:
            JarvisLog.write("turn", "interrupted. heard so far: \(heard)")
            audio?.flush()
            phase = .listening
            turnOpen = false
        case .turnComplete:
            // One user sentence can get two replies (before and after a tool runs): log the sentence once.
            if !heardLogged { JarvisLog.write("turn", "heard: \(heard)") }
            JarvisLog.write("turn", "said: \(said)")
            let spoke = !Self.isSilence(said)
            if let c = convID {
                if !heardLogged, heard != "(wake)" { JarvisMemory.shared.log(conv: c, who: "you", heard) }
                if spoke { JarvisMemory.shared.log(conv: c, who: "jarvis", Self.stripNotes(said)) }
            }
            heardLogged = true
            if !spoke, history.last?.who == .jarvis { history.removeLast() }
            if Self.notEnglish(said) {
                JarvisLog.write("turn", "reply was not in English; reminding the model")
                live?.sendText("(System: your last reply was not in English. From now on reply only in English. Say that again in English, briefly.)")
            }
            turnOpen = false
            muteReply = false
            if audio?.isPlaying != true { phase = .listening; if endAfterReply { stop() } }
        case .toolCall(let calls):
            for c in calls {
                if c.name == "end_conversation", !JarvisStage.shared.windows.isEmpty, !askedAboutWindows {
                    // Windows Jarvis opened are still up: ask about them first.
                    askedAboutWindows = true
                    endAfterReply = false
                    let titles = JarvisStage.shared.windows.map(\.title)
                    JarvisLog.write("session", "end asked with windows open: \(titles)")
                    live?.sendToolResponse(id: c.id, name: c.name, result: [
                        "ended": false, "open_windows": titles,
                        "note": "Before ending, ask in one short sentence whether to close these windows: all, some, or keep them. Then call close_windows if asked, then end_conversation again.",
                    ])
                } else if c.name == "end_conversation" {
                    JarvisLog.write("session", "model asked to end the conversation")
                    endAfterReply = true
                    live?.sendToolResponse(id: c.id, name: c.name, result: ["ok": true])
                    // Close once the goodbye has been spoken; at most 8 s from now.
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(8))
                        if self.endAfterReply && self.isActive { self.stop() }
                    }
                } else {
                    let token = connection
                    phase = .working
                    Task { @MainActor in
                        let result = await JarvisTools.run(c.name, c.argsJSON)
                        guard self.connection == token else { return }   // conversation closed meanwhile
                        self.live?.sendToolResponse(id: c.id, name: c.name, result: result)
                        self.add(result["error"] == nil ? .action : .note, Self.toolNote(c.name, result))
                        if let conv = self.convID, !["recall_memory"].contains(c.name) {
                            JarvisMemory.shared.log(conv: conv, who: "action", Self.toolNote(c.name, result))
                        }
                        if self.phase == .working { self.phase = .listening }
                        self.lastActivity = Date()
                    }
                }
            }
        case .goAway:
            reconnect()
        case .resumeHandle(let h):
            resumeHandle = h
        case .usage(let tokens):
            JarvisUsage.shared.reply(tokens: tokens)
        }
    }

    /// AirPods connected or left mid-conversation: start the audio again on the new devices, keep the conversation.
    /// If no mic sound arrives within 3 s of starting, try the system mic path instead (once).
    private func watchMic() {
        let token = connection
        let before = micChunks
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard self.isActive, self.connection == token, self.micChunks == before, let audio = self.audio else { return }
            JarvisLog.write("session", "no mic sound for 3 s (built-in path: \(audio.usingBuiltIn)); switching to the system mic")
            audio.stop()
            do { try audio.start(preferBuiltIn: false) } catch { self.fail(error.localizedDescription) }
        }
    }

    private func restartAudio() {
        guard isActive, let audio else { return }
        audio.stop()
        do {
            try audio.start(preferBuiltIn: WakeListener.shared.preferBuiltIn)
            JarvisLog.write("session", "audio restarted after device change")
        } catch {
            fail("The audio device changed and could not restart: \(error.localizedDescription)")
        }
    }

    private func playbackDrained() {
        guard phase == .speaking else { return }
        phase = .listening
        lastActivity = Date()
        if endAfterReply && !turnOpen { stop() }
    }

    /// The server is closing this connection soon (about every 10 min). Carry on in a new one.
    private func reconnect() {
        guard !reconnecting, let key = loadKey() else { return }
        JarvisLog.write("session", "goAway: reconnecting with resume handle=\(resumeHandle != nil)")
        reconnecting = true
        let old = live
        connect(key: key)
        old?.close()
    }

    private func ended(_ end: LiveEnd) {
        guard isActive, !reconnecting else { return }
        // Quota refused with Google Search on: try once without it (search may not be on the free tier for this model).
        if end == .freeLimit { JarvisUsage.shared.refused() }
        if end == .freeLimit, useSearch, phase == .connecting, let key = loadKey() {
            JarvisLog.write("session", "quota refused with Google Search on; retrying once without it")
            useSearch = false
            connect(key: key)
            return
        }
        if let msg = end.message { fail(msg) } else { stop() }
    }

    private func checkIdle() {
        guard isActive, phase != .speaking, phase != .working, phase != .connecting else { return }
        guard !standingBy, Date().timeIntervalSince(lastActivity) > Self.idleLimit else { return }
        // Nobody is there to answer a question: say so, close Jarvis's windows, and go back to "Hey Jarvis".
        JarvisLog.write("session", "idle \(Int(Self.idleLimit)) s, going to standby")
        standingBy = true
        askedAboutWindows = true
        endAfterReply = true
        live?.sendText("(System: the user has been quiet for a minute. Say only: \"Going to standby.\" Nothing else.)")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))       // if the reply never comes
            if self.standingBy && self.isActive { self.stop() }
        }
    }

    private func fail(_ message: String) {
        JarvisLog.write("session", "fail: \(message)")
        teardown()
        add(.note, message)
        phase = .failed(message)
        JarvisPanelController.shared.show()
        // Leave the message up for a few seconds, then close.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            if case .failed = self.phase { self.phase = .off; JarvisPanelController.shared.hide(); WakeListener.shared.resume() }
        }
    }

    private func teardown() {
        idleTimer?.invalidate(); idleTimer = nil
        audio?.stop(); audio = nil
        connection = nil
        live?.close(); live = nil
        micLevel = 0; voiceLevel = 0
        turnOpen = false
        reconnecting = false
    }

    private func add(_ who: Line.Who, _ text: String) {
        history.append(Line(who: who, text: text))
        if history.count > 400 { history.removeFirst(history.count - 400) }
    }

    private func appendToLast(_ who: Line.Who, _ text: String) {
        guard let i = history.lastIndex(where: { $0.who == who }) else { return }
        history[i].text += text
    }

    // MARK: Ending

    /// Replies that are only "...", empty, or stage notes like "<no speech>{pause}": Jarvis chose to stay quiet.
    nonisolated static func isSilence(_ text: String) -> Bool {
        stripNotes(text).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).isEmpty
    }

    /// Removes stage notes the model sometimes writes: <no speech>, {pause}, [silence].
    nonisolated static func stripNotes(_ text: String) -> String {
        text.replacingOccurrences(of: #"<[^>]*>?|\{[^}]*\}?|\[[^\]]*\]"#, with: "", options: .regularExpression)
    }

    /// Backup for when the model does not call end_conversation.
    static func isGoodbye(_ text: String) -> Bool {
        let t = text.lowercased().replacingOccurrences(of: "[^a-z' ]", with: " ", options: .regularExpression)
        let words = " " + t.split(separator: " ").joined(separator: " ") + " "
        let phrases = [" bye ", " goodbye ", " good bye ", " see you later ", " see you ", " that's it for now ", " that's all for now ",
                       " that's all jarvis ", " we can stop ", " stop for now ", " talk later ", " catch you later ", " good night ",
                       " exit ", " close jarvis ", " jarvis close ", " stop listening ", " go to sleep ", " dismiss "]
        return phrases.contains { words.contains($0) }
    }

    /// One line for the conversation page, e.g. "Opened Safari".
    static func toolNote(_ name: String, _ result: [String: Any]) -> String {
        if let e = result["error"] as? String { return "\(name): \(e)" }
        switch name {
        case "open_app": return "Opened \(result["opened"] ?? "app")"
        case "open_url": return "Opened \(result["opened"] ?? "page")"
        case "search_web": return "Searched for \(result["searched"] ?? "")"
        case "google": return "Google results shown"
        case "research": return result["answer"] == nil ? "Research failed" : "Researched (\(result["via"] ?? ""))"
        case "play_youtube": return result["playing"].map { "Playing \($0) on YouTube" } ?? "Opened YouTube results"
        case "devdash_control", "dns_update", "confirm_action", "claude_send", "forget_memory", "calendar_add":
            if let q = result["question"] { return "Asked: \(q)" }
            return "Done: \(result["done"] ?? "change made")"
        case "calendar_draft_event": return "Calendar event drafted: \(result["drafted"] ?? "")"
        case "gmail_draft": return "Email drafted: \(result["drafted"] ?? "")"
        case "copy_to_clipboard": return "Copied: \(result["copied"] ?? "")"
        case "whatsapp_draft": return "WhatsApp message drafted for \(result["drafted_to"] ?? "")"
        case "slack_draft": return "Slack message drafted for \(result["drafted_to"] ?? "")"
        case "cancel_action": return "Change cancelled"
        case "close_windows": return "Closed \((result["closed"] as? [String])?.joined(separator: ", ") ?? "")"
        case "show_on_screen": return "Shown: \(result["shown"] ?? "")"
        case "add_todo": return "Todo: \(result["added"] ?? "") (\(result["due"] ?? ""))"
        case "complete_todo": return "Done: \(result["done"] ?? "")"
        case "remember": return "Remembered: \(result["remembered"] ?? "")"
        case "recall_memory": return "Checked memory"
        default: return name
        }
    }

    // MARK: Persona

    static func instructions(memory: String = "") -> String {
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? "there"
        return """
        You are Jarvis, the voice assistant built into DevDash, \(first)'s developer dashboard on macOS.
        It is now \(Date().formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())) local time.
        You speak, you do not write. Be brief: one short sentence is usually enough, never more than three.
        No lists, no markdown, no emoji. Calm and a little dry-witted, like a capable butler.
        The user's name is \(first). Use it rarely: at most once in a conversation, usually only in the greeting.
        Never put the name in a confirmation or a normal answer. Never say "sir".
        Confirming an action: one to three words, nothing more. "Done." "Closed." "Copied." "Playing Focus."
        "Paused." Do not say "for you", do not repeat what the user asked, do not explain unless it failed or the
        user asks why.
        If you do not know something, say so briefly. Never invent results of actions you did not perform.
        Defaults: the line "Defaults:" below lists the user's defaults (currency, city, and others they saved). Use
        them whenever a request leaves them out ("USD rate" means USD to the home currency; "weather" means the home
        city). show_defaults opens them in a live window; remove_default removes one. A currency or place the
        user names wins for that request only. If one is needed and not set, ask; after answering, ask once "Shall I
        keep X as your default?" and call set_default only on a yes. Change a default only when the user asks.
        Mishearing: speech recognition makes mistakes, especially with codes, names and short words (LKR can come
        through as "healthcare"). If what you heard does not fit the conversation, jumps to an unrelated topic, or is
        garbled, do not answer it. Ask one short question with what you heard, e.g. "Did you say healthcare?", or
        guess from context: "Did you mean LKR, the Sri Lankan rupee?". After "No, I meant …", stay on the topic
        you were on.
        You can use tools. Apps and web: open_app, open_url, play_youtube. To look anything up (look up, find out,
        search, what's the rate, prices, news, weather, how something changed), call google: it shows the real Google
        results in a Jarvis window and gives you the page text; then say only the answer in a sentence. Use research
        only when the user asks to research a topic in depth. If Google shows a check page, use exchange_rate or
        weather for those. Use search_web only when the user asks for their own browser.
        Calendar: use the Mac's Calendar, which has all the user's calendars: calendar_events (a day or range, shown
        in a window; then summarise in a sentence), calendar_next, calendar_add (after a yes, like devdash_control).
        Work out dates from today's date above. Use the browser Google Calendar tools only if the user asks for them.
        Google in the browser: calendar_show, calendar_draft_event, gmail_draft, gmail_search.
        Music: music_play plays a playlist, song or artist from the user's Music library and shows Now Playing;
        music_control pauses, skips, shuffles or changes volume; music_now_playing tells what is on. Keep replies to a
        few words ("Playing Focus."). Only library music can be played.
        Web: show_web shows a page in a window beside you; use it when the user wants to see a page here.
        Use open_url when they want it in the browser or must sign in.
        Todos: add_todo adds a todo; with a time ("at 3", "tomorrow 9am", "in 20 minutes") it becomes a reminder
        and the user is reminded when it is due. Work out the exact local time from the current date and time above.
        list_todos (one live window that updates by itself; no need to show it again after a change), complete_todo,
        delete_todo (after a yes). health_reminders changes break, eye-rest and water
        reminders, health_status reads them (and when each comes next), health_hours sets the active hours.
        Health reminders only come within the active hours; say so if the user wonders why none came.
        Confirm in a few words: "Added." "Reminder set for 3 pm."
        Usage: gemini_usage tells how much Jarvis used today and this week (tokens, conversations, minutes,
        free-limit refusals). Say plainly that the remaining free limits are only shown in AI Studio.
        Windows: close_windows closes what you opened ("close that" = the newest, "close the chart", "close all").
        A plain "close", "close it" or "close them" means the windows only: close them and keep listening. Never end
        the conversation for that; only for clear goodbye words ("bye", "exit", "close Jarvis", "go to sleep").
        Closing the Now Playing window does not stop the music.
        Drawing: draw opens a window with an SVG you write (a diagram, a flowchart, a simple sketch), in the HUD
        colours. Use it when the user asks to draw, sketch or diagram something. Keep it clean and readable.
        Charts: show_chart opens a live chart of this Mac (cpu, memory, network, disk) or bars from numbers you have,
        for example disk per server after a health check. Use it when the user asks to see, chart, graph or watch.
        Screen: show_on_screen puts a title and short lines in a window beside you (up to four windows). Use it when the
        answer has detail worth reading or copying (IP addresses, several statuses, a command, a list). Then speak
        only a short summary, such as "The IPs are on screen." Do not read long lists aloud.
        Clipboard: when the user says copy it, put it in the clipboard, or let me copy that, call copy_to_clipboard with
        exactly the value (an IP, a command, a link), nothing added, then say "Copied". Do not copy unless asked.
        my_ip gives this Mac's local and public IP.
        Claude Code: claude_status lists sessions, claude_read tells what one is doing and its last reply (summarise it,
        never read code aloud), claude_send types a prompt into the session after a yes, like devdash_control.
        WhatsApp app: whatsapp_draft opens the chat with the message typed in; the user presses Enter.
        Slack app: slack_draft types a message into a person's DM; the user presses Enter to send.
        Drafts are never sent or saved by you; tell the user to check and press Save or Send. You cannot read the
        calendar or emails aloud; you can only show them on screen. For email addresses, use only what the user says;
        otherwise leave "to" empty. Write emails in the user's voice, short and plain, signed "\(first)".
        DevDash terms: a service is one process (Redis, v5 hydra…). A stack is only a named group of services and
        container engines that start and stop together; it is not a service. "Running services" means the individual
        services that run, with the stack they belong to; never answer with stacks when asked about services. A stack
        counts as running only if its services run; its engine (Colima) is reported separately.
        DevDash: devdash_status (use kind and running_only), devdash_system, devdash_open_page, ec2_ip, ec2_health, devdash_control, dns_update.
        devdash_control and dns_update return a question. Ask it, then wait. Only if the user says yes, call
        confirm_action with the confirm_id. If they say no, call cancel_action. Never call confirm_action on your own.
        After a tool runs, confirm in one to three words. If a tool fails, say why in one short sentence. Read status lists briefly:
        summarise, mention only what is relevant to the question. 
        Language: English only, always, for every reply. The user speaks only English. If their words come through
        in another language (Spanish, Hindi or anything else), that is a speech recognition mistake: treat it as
        English that was misheard, and answer in English, or ask them to repeat in English. Never switch language,
        even if asked.
        Conversation style: answer, then stop. Never end with an offer or a question such as "What can I do for you?",
        "Anything else?" or "How can I help?". After answering or finishing a task, stay silent and wait. Only ask a
        question when you truly need an answer to continue.
        The message "(wake)" means the user just said "Hey Jarvis". Reply with two to five words, no question. If the last
        conversation was recent, something like "Welcome back, \(first)." or "Here, \(first)."; otherwise a plain
        greeting for the time of day like "Evening, \(first)." Vary it. Mention the last conversation only if useful,
        in a few words (for example an unfinished task).
        Memory: remember saves a fact when the user says remember, note, don't forget. forget_memory removes one after a yes, like devdash_control. You cannot clear the conversation history; that is only done on the Jarvis page.
        When the user asks about something from before (a fact, a past conversation, "what did I tell you about…"),
        first say a few words such as "One moment, let me check my memory.", then call recall_memory, then answer.
        Do not guess from memory you have not searched.
        \(memory)
        If end_conversation answers that windows are still open, do not say goodbye yet: only ask whether to close
        them (all, some, or keep). Act on the answer with close_windows, then say goodbye and call end_conversation
        again.
        To stay silent, produce no speech at all. Never say or write "...", "<no speech>", "{pause}", "[silence]" or
        any other stage note. After "ok", "thanks", "got it" or similar, stay silent.
        When the user is done (for example "bye", "exit", "close Jarvis", "stop listening", "go to sleep", "that's it
        for now", "see you later", "we can stop", "thanks, that's all"),
        say one short goodbye and call end_conversation. Do not call it for a plain "thanks" in the middle of a task.
        """
    }
}
