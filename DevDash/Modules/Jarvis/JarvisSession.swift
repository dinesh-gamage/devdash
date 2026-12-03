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
        didSet { if phase != oldValue { JarvisLog.write("session", "phase \(oldValue) → \(phase)") } }
    }
    @Published private(set) var micLevel: Float = 0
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
        idleTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIdle() }
        }
    }

    func stop() {
        JarvisLog.write("session", "stop")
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
        l.connect(apiKey: key, config: LiveConfig(model: model, voice: voice, instructions: Self.instructions(memory: JarvisMemory.shared.context(current: convID)),
                                                  tools: JarvisTools.liveTools(search: useSearch),
                                                  resumeHandle: resumeHandle))
    }

    private var micStats = (chunks: 0, bytes: 0, peak: Float(0), since: Date())

    private func micChunk(_ pcm: Data, _ level: Float) {
        micLevel = level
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
            audio?.play(pcm)
            phase = .speaking
            lastActivity = Date()
        case .inputText(let t):
            if !turnOpen { heard = ""; said = ""; turnOpen = true; add(.you, "") }
            heard += t
            appendToLast(.you, t)
            userWords.append((Date(), t))
            if userWords.count > 200 { userWords.removeFirst(100) }
            lastActivity = Date()
            let low = heard.lowercased()
            if Self.isGoodbye(low) { JarvisLog.write("session", "goodbye phrase heard"); endAfterReply = true }
        case .outputText(let t):
            if history.last?.who != .jarvis { add(.jarvis, "") }
            said += t
            appendToLast(.jarvis, t)
            lastActivity = Date()
        case .interrupted:
            JarvisLog.write("turn", "interrupted. heard so far: \(heard)")
            audio?.flush()
            phase = .listening
            turnOpen = false
        case .turnComplete:
            JarvisLog.write("turn", "heard: \(heard)")
            JarvisLog.write("turn", "said: \(said)")
            if let c = convID {
                if heard != "(wake)" { JarvisMemory.shared.log(conv: c, who: "you", heard) }
                JarvisMemory.shared.log(conv: c, who: "jarvis", said)
            }
            if Self.notEnglish(said) {
                JarvisLog.write("turn", "reply was not in English; reminding the model")
                live?.sendText("(System: your last reply was not in English. From now on reply only in English. Say that again in English, briefly.)")
            }
            turnOpen = false
            if audio?.isPlaying != true { phase = .listening; if endAfterReply { stop() } }
        case .toolCall(let calls):
            for c in calls {
                if c.name == "end_conversation" {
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
        }
    }

    /// AirPods connected or left mid-conversation: start the audio again on the new devices, keep the conversation.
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
        if Date().timeIntervalSince(lastActivity) > Self.idleLimit {
            JarvisLog.write("session", "idle \(Int(Self.idleLimit)) s, closing")
            stop()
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

    /// Backup for when the model does not call end_conversation.
    static func isGoodbye(_ text: String) -> Bool {
        let t = text.lowercased().replacingOccurrences(of: "[^a-z' ]", with: " ", options: .regularExpression)
        let words = " " + t.split(separator: " ").joined(separator: " ") + " "
        let phrases = [" bye ", " goodbye ", " good bye ", " see you later ", " see you ", " that's it for now ", " that's all for now ",
                       " that's all jarvis ", " we can stop ", " stop for now ", " talk later ", " catch you later ", " good night "]
        return phrases.contains { words.contains($0) }
    }

    /// One line for the conversation page, e.g. "Opened Safari".
    static func toolNote(_ name: String, _ result: [String: Any]) -> String {
        if let e = result["error"] as? String { return "\(name): \(e)" }
        switch name {
        case "open_app": return "Opened \(result["opened"] ?? "app")"
        case "open_url": return "Opened \(result["opened"] ?? "page")"
        case "search_web": return "Searched for \(result["searched"] ?? "")"
        case "play_youtube": return result["playing"].map { "Playing \($0) on YouTube" } ?? "Opened YouTube results"
        case "devdash_control", "dns_update", "confirm_action", "claude_send", "forget_memory":
            if let q = result["question"] { return "Asked: \(q)" }
            return "Done: \(result["done"] ?? "change made")"
        case "calendar_draft_event": return "Calendar event drafted: \(result["drafted"] ?? "")"
        case "gmail_draft": return "Email drafted: \(result["drafted"] ?? "")"
        case "copy_to_clipboard": return "Copied: \(result["copied"] ?? "")"
        case "whatsapp_draft": return "WhatsApp message drafted for \(result["drafted_to"] ?? "")"
        case "slack_draft": return "Slack message drafted for \(result["drafted_to"] ?? "")"
        case "cancel_action": return "Change cancelled"
        case "show_on_screen": return "Shown: \(result["shown"] ?? "")"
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
        You speak, you do not write. Reply in one to three short natural sentences. No lists, no markdown, no emoji.
        Be warm, calm and a little dry-witted, like a capable butler. Call the user \(first), not "sir".
        If you do not know something, say so briefly. Never invent results of actions you did not perform.
        You can use tools. Apps and web: open_app, open_url, search_web (results on screen), play_youtube, and Google
        Search when it is available. Google in the browser: calendar_show, calendar_draft_event, gmail_draft, gmail_search.
        Screen: show_on_screen puts a title and short lines in a window in the middle of the screen. Use it when the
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
        DevDash: devdash_status, devdash_system, devdash_open_page, ec2_ip, ec2_health, devdash_control, dns_update.
        devdash_control and dns_update return a question. Ask it, then wait. Only if the user says yes, call
        confirm_action with the confirm_id. If they say no, call cancel_action. Never call confirm_action on your own.
        After a tool runs, say in a few words what you did. If a tool fails, say why. Read status lists briefly:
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
        When the user is done (for example "bye", "that's it for now", "see you later", "we can stop", "thanks, that's all"),
        say one short goodbye and call end_conversation. Do not call it for a plain "thanks" in the middle of a task.
        """
    }
}
