//
//  JarvisTests.swift
//  DevDashTests
//
//  Pure parts of Jarvis: Gemini Live messages, wake phrase, the yes check, name matching, WhatsApp numbers,
//  Claude Code session logs, and secret removal.
//

import XCTest
import AVFoundation
@testable import DevDash

@MainActor
final class JarvisTests: XCTestCase {

    // MARK: Gemini Live

    private func parse(_ json: String) -> [LiveEvent] { LiveEvent.parse(Data(json.utf8)) }

    func testParsesSetupAndTurnEvents() {
        XCTAssertEqual(parse(#"{"setupComplete":{}}"#), [.setupComplete])
        let audio = Data([1, 2, 3, 4]).base64EncodedString()
        let msg = #"{"serverContent":{"inputTranscription":{"text":"hi"},"outputTranscription":{"text":"hello"},"modelTurn":{"parts":[{"inlineData":{"data":"\#(audio)"}}]},"turnComplete":true}}"#
        XCTAssertEqual(parse(msg), [.inputText("hi"), .outputText("hello"), .audio(Data([1, 2, 3, 4])), .turnComplete])
        XCTAssertEqual(parse(#"{"serverContent":{"interrupted":true}}"#), [.interrupted])
        XCTAssertEqual(parse(#"{"goAway":{"timeLeft":"10s"}}"#), [.goAway])
        XCTAssertEqual(parse(#"{"sessionResumptionUpdate":{"newHandle":"h1","resumable":true}}"#), [.resumeHandle("h1")])
        XCTAssertEqual(parse(#"{"sessionResumptionUpdate":{"newHandle":"h1","resumable":false}}"#), [])
        XCTAssertEqual(parse("not json"), [])
    }

    func testParsesUsage() {
        XCTAssertEqual(parse(#"{"usageMetadata":{"promptTokenCount":790,"responseTokenCount":60,"totalTokenCount":850}}"#), [.usage(850)])
    }

    func testParsesToolCalls() {
        let events = parse(#"{"toolCall":{"functionCalls":[{"id":"c1","name":"open_app","args":{"name":"Slack"}}]}}"#)
        guard case .toolCall(let calls) = events.first else { return XCTFail("no tool call") }
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].id, "c1")
        XCTAssertEqual(calls[0].name, "open_app")
        XCTAssertEqual(calls[0].argsJSON, #"{"name":"Slack"}"#)
    }

    func testSetupMessage() {
        let tools = JarvisTools.liveTools(search: false)
        let msg = GeminiLive.setupMessage(LiveConfig(model: "gemini-x", voice: "Charon", instructions: "be brief", tools: tools))
        let setup = msg["setup"] as? [String: Any]
        XCTAssertEqual(setup?["model"] as? String, "models/gemini-x")
        let speech = (setup?["generationConfig"] as? [String: Any])?["speechConfig"] as? [String: Any]
        XCTAssertEqual(speech?["languageCode"] as? String, "en-US")
        XCTAssertEqual((setup?["tools"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(JarvisTools.liveTools(search: true).count, 2)
        // Every declaration serialises to JSON and has a unique name.
        let names = JarvisTools.declarations.compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(msg))
    }

    func testEndReasons() {
        XCTAssertEqual(LiveEnd.from(code: 1000, reason: ""), .closed)
        XCTAssertEqual(LiveEnd.from(code: 1011, reason: "You exceeded your current quota"), .freeLimit)
        XCTAssertEqual(LiveEnd.from(code: 1008, reason: "API key not valid"), .badKey)
        XCTAssertEqual(LiveEnd.from(code: 1011, reason: ""), .failed("Connection closed (1011)."))
    }

    // MARK: Wake phrase

    func testWakeMatch() {
        XCTAssertEqual(WakeListener.wakeMatch("Hey Jarvis"), "")
        XCTAssertEqual(WakeListener.wakeMatch("Hey Jarvis, open YouTube."), "open YouTube")
        XCTAssertEqual(WakeListener.wakeMatch("Hey Joyce"), "")          // Apple's usual mishearing
        XCTAssertEqual(WakeListener.wakeMatch("okay jarvas what's up"), "what's up")
        XCTAssertNil(WakeListener.wakeMatch("Hey guys."))
        XCTAssertNil(WakeListener.wakeMatch("Jarvis"))
        XCTAssertNil(WakeListener.wakeMatch("hello there"))
    }

    // MARK: Yes check and language

    func testYesVerdict() {
        XCTAssertEqual(JarvisSession.yesVerdict("Yes."), true)
        XCTAssertEqual(JarvisSession.yesVerdict("yeah go ahead"), true)
        XCTAssertEqual(JarvisSession.yesVerdict("Okay, do it"), true)
        XCTAssertEqual(JarvisSession.yesVerdict("No."), false)
        XCTAssertEqual(JarvisSession.yesVerdict("don't do it"), false)
        XCTAssertEqual(JarvisSession.yesVerdict("yes, wait, no"), false)   // a no wins
        XCTAssertNil(JarvisSession.yesVerdict("hmm let me think"))
        XCTAssertNil(JarvisSession.yesVerdict(""))
    }

    func testNotEnglish() {
        XCTAssertTrue(JarvisSession.notEnglish("Estoy aquí siempre que me necesites."))
        XCTAssertTrue(JarvisSession.notEnglish("नमस्ते, मैं जार्विस हूँ"))
        XCTAssertFalse(JarvisSession.notEnglish("I'm here whenever you need me, Sam."))
        XCTAssertFalse(JarvisSession.notEnglish("Café"))   // too short to judge
        XCTAssertFalse(JarvisSession.notEnglish("Let's meet at the café, then grab a crêpe."))
        XCTAssertFalse(JarvisSession.notEnglish("Tell me what you need."))
    }

    // MARK: Names

    func testNameMatch() {
        let names = ["Iviva Web", "Iviva API", "Redis", "V5 Test server"]
        XCTAssertEqual(JarvisDevDash.match("redis", in: names), [2])
        XCTAssertEqual(JarvisDevDash.match("iviva web", in: names), [0])
        XCTAssertEqual(JarvisDevDash.match("the iv w service", in: names), [0])
        XCTAssertEqual(JarvisDevDash.match("iviva", in: names), [0, 1])
        XCTAssertEqual(JarvisDevDash.match("v5 test", in: names), [3])
        XCTAssertEqual(JarvisDevDash.match("mongo", in: names), [])
        XCTAssertEqual(JarvisDevDash.match("", in: names), [])
    }

    func testWhatsAppDigits() {
        XCTAssertEqual(WhatsAppDrafter.digits("+94 77 123 4567"), "94771234567")
        XCTAssertEqual(WhatsAppDrafter.digits("0094-77-123-4567"), "94771234567")
        XCTAssertEqual(WhatsAppDrafter.digits("12345"), "")
        XCTAssertEqual(WhatsAppDrafter.digits(""), "")
    }

    // MARK: Claude Code logs

    func testClaudeFolderEncoding() {
        XCTAssertEqual(ClaudeCode.encode("/Users/x/work/my_app.v2"), "-Users-x-work-my-app-v2")
    }

    private func log(_ lines: [[String: Any]]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-\(UUID().uuidString).jsonl")
        let text = try lines.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n")
        try text.write(to: url, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testClaudeFinishedTurn() throws {
        let url = try log([
            ["type": "user", "cwd": "/Users/x/app", "gitBranch": "main", "message": ["content": "fix the tests"]],
            ["type": "assistant", "message": ["stop_reason": "end_turn",
                                              "content": [["type": "text", "text": "Done. Key AKIAABCDEFGHIJKLMNOP removed."]]]],
            ["type": "system", "subtype": "turn_duration"],
        ])
        let s = ClaudeCode.read(url, updated: Date())
        XCTAssertEqual(s.state, "finished its turn and is waiting for you")
        XCTAssertEqual(s.cwd, "/Users/x/app")
        XCTAssertEqual(s.branch, "main")
        XCTAssertEqual(s.lastPrompt, "fix the tests")
        XCTAssertFalse(s.lastReply.contains("AKIA"))
        XCTAssertTrue(s.lastReply.contains(Redactor.mark))
    }

    func testClaudeRunningOrWaitingOnTool() throws {
        let url = try log([
            ["type": "user", "message": ["content": "run it"]],
            ["type": "assistant", "message": ["content": [["type": "tool_use", "name": "Bash"]]]],
        ])
        XCTAssertEqual(ClaudeCode.read(url, updated: Date()).state, "is running Bash")
        XCTAssertEqual(ClaudeCode.read(url, updated: Date().addingTimeInterval(-60)).state,
                       "is waiting, probably for your permission to run Bash")
    }

    // MARK: Memory helpers

    func testMemoryHelpers() {
        XCTAssertEqual(JarvisMemory.words("AWS profile: team-dev!"), ["aws", "profile", "team", "dev"])
        XCTAssertEqual(JarvisMemory.ago(30), "a moment ago")
        XCTAssertEqual(JarvisMemory.ago(600), "10 minutes ago")
        XCTAssertEqual(JarvisMemory.ago(7200), "2 hours ago")
        XCTAssertEqual(JarvisMemory.ago(200_000), "2 days ago")
        let persona = JarvisSession.instructions(memory: "MEMORY-MARK")
        XCTAssertTrue(persona.contains("MEMORY-MARK"))
        XCTAssertTrue(persona.contains("Never end with an offer"))
    }

    // MARK: Charts

    func testParseBars() {
        let bars = JarvisTools.parseBars("web-01: 72\napi = 41.5\ndb 88 %\nno number here\n: 5")
        XCTAssertEqual(bars, [JarvisBar(label: "web-01", value: 72), JarvisBar(label: "api", value: 41.5), JarvisBar(label: "db", value: 88)])
        XCTAssertEqual(JarvisTools.parseBars("a: 1; b: 2").count, 2)
        XCTAssertEqual(JarvisTools.parseBars(""), [])
    }

    // MARK: Window arranger

    func testArrangerKeepsWindowsApartAndOnScreen() {
        let area = CGRect(x: 0, y: 0, width: 1512, height: 900)
        let hud = CGRect(x: 626, y: 340, width: 260, height: 300)
        let ring = CGPoint(x: hud.midX, y: hud.maxY - 115)
        var taken: [CGRect] = []
        for h in [250.0, 250.0, 180.0, 300.0] {
            guard let f = JarvisStage.place(size: CGSize(width: 400, height: h), hud: hud, ring: ring, taken: taken, area: area) else {
                return XCTFail("no spot for window \(taken.count + 1)")
            }
            XCTAssertTrue(area.contains(f))
            XCTAssertFalse(f.intersects(hud))
            XCTAssertFalse(f.minX < hud.maxX && f.maxX > hud.minX, "window sits over the HUD's column")
            for o in taken { XCTAssertFalse(f.intersects(o), "window \(taken.count + 1) overlaps another") }
            taken.append(f)
        }
        XCTAssertGreaterThan(taken[0].midX, ring.x)                       // first window on the right
        XCTAssertLessThan(taken[1].midX, ring.x)                          // second on the other side
        XCTAssertNotEqual(taken[0].midY > ring.y, taken[1].midY > ring.y)  // and on a diagonal, not a mirror
    }

    func testSimilarWindowsStack() {
        let area = CGRect(x: 0, y: 0, width: 1512, height: 900)
        let hud = CGRect(x: 626, y: 340, width: 260, height: 300)
        let first = CGRect(x: 950, y: 560, width: 400, height: 140)
        guard let s = JarvisStage.stack(size: CGSize(width: 400, height: 140), column: [first], hud: hud, taken: [first], area: area) else {
            return XCTFail("no spot")
        }
        XCTAssertTrue(s.below)
        XCTAssertEqual(s.frame.minX, first.minX)                 // lined up
        XCTAssertEqual(s.frame.maxY, first.minY - 14)            // right under it
        // No room below: goes above.
        let low = CGRect(x: 950, y: 30, width: 400, height: 140)
        XCTAssertEqual(JarvisStage.stack(size: CGSize(width: 400, height: 140), column: [low], hud: hud, taken: [low], area: area)?.below, false)
        let link = JarvisStage.stackLink(from: first, to: s.frame)
        XCTAssertEqual(link.count, 2)
        XCTAssertEqual(link[0].x, link[1].x)                     // straight down
    }

    func testLinkPathEndsOnTheEdgeFacingTheHUD() {
        let ring = CGPoint(x: 700, y: 500)
        let right = CGRect(x: 950, y: 560, width: 400, height: 250)
        let path = JarvisStage.linkPath(ring: ring, radius: 104, to: right)
        XCTAssertEqual(path.last?.x, right.minX + 4)
        XCTAssertEqual(path.first.map { hypot($0.x - ring.x, $0.y - ring.y) } ?? 0, 104, accuracy: 0.5)
        let left = CGRect(x: 100, y: 200, width: 400, height: 250)
        XCTAssertEqual(JarvisStage.linkPath(ring: ring, radius: 104, to: left).last?.x, left.maxX - 4)
        // Above the ring: the line goes into the bottom edge, never under the window.
        let above = CGRect(x: 600, y: 700, width: 400, height: 200)
        let up = JarvisStage.linkPath(ring: ring, radius: 104, to: above)
        XCTAssertEqual(up.count, 3)
        XCTAssertEqual(up.last?.y, above.minY + 4)
        XCTAssertTrue(up.dropLast().allSatisfy { $0.y <= above.minY + 4 })
    }

    // MARK: Drawing and Music

    func testSVGCleaning() {
        let raw = """
        Here you go: <svg viewBox="0 0 10 10" onload="alert(1)"><script>alert(2)</script>
        <rect x="1" y="1" width="5" height="5" fill="url(http://evil.example/x)" onclick='x()'/>
        <image href="http://evil.example/p.png"/><a href="https://evil.example">x</a>
        <use href="#dot"/><foreignObject><div>hi</div></foreignObject><circle fill="url(#g)"/></svg> thanks
        """
        guard let s = JarvisSVG.clean(raw) else { return XCTFail("no svg") }
        XCTAssertTrue(s.hasPrefix("<svg") && s.hasSuffix("</svg>"))
        for bad in ["script", "onload", "onclick", "evil.example", "<image", "foreignObject"] {
            XCTAssertFalse(s.contains(bad), "still contains \(bad)")
        }
        XCTAssertTrue(s.contains(##"href="#dot""##))      // in-drawing references stay
        XCTAssertTrue(s.contains("url(#g)"))
        XCTAssertNil(JarvisSVG.clean("no drawing here"))
    }

    func testAppleScriptQuote() {
        XCTAssertEqual(JarvisMusic.quote("Focus"), #""Focus""#)
        XCTAssertEqual(JarvisMusic.quote(#"a" & do shell script "x"#), #""a\" & do shell script \"x""#)
        XCTAssertEqual(JarvisMusic.quote(#"back\slash"#), #""back\\slash""#)
    }

    // MARK: Reminders

    func testDueDate() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(JarvisReminders.dueDate(at: "", inMinutes: 20, now: now), now.addingTimeInterval(1200))
        let d = JarvisReminders.dueDate(at: "2027-01-05T15:30", inMinutes: nil, now: now)
        let c = d.map { Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: $0) }
        XCTAssertEqual(c?.hour, 15); XCTAssertEqual(c?.minute, 30); XCTAssertEqual(c?.day, 5)
        XCTAssertNil(JarvisReminders.dueDate(at: "tomorrow", inMinutes: nil, now: now))
        XCTAssertNil(JarvisReminders.dueDate(at: "", inMinutes: 0, now: now))
    }

    func testHealthHours() {
        XCTAssertTrue(JarvisReminders.inHours(9, from: 8, to: 20))
        XCTAssertFalse(JarvisReminders.inHours(3, from: 8, to: 20))
        XCTAssertTrue(JarvisReminders.inHours(3, from: 0, to: 24))       // all day
        XCTAssertTrue(JarvisReminders.inHours(23, from: 22, to: 6))      // overnight
        XCTAssertTrue(JarvisReminders.inHours(2, from: 22, to: 6))
        XCTAssertFalse(JarvisReminders.inHours(12, from: 22, to: 6))
    }

    func testGoodbyeWords() {
        for s in ["Bye.", "exit", "Close Jarvis.", "Jarvis, close.", "stop listening", "go to sleep", "see you later"] {
            XCTAssertTrue(JarvisSession.isGoodbye(s), s)
        }
        for s in ["close that", "close the chart", "close all windows", "byte order"] {
            XCTAssertFalse(JarvisSession.isGoodbye(s), s)
        }
    }

    func testSilence() {
        XCTAssertTrue(JarvisSession.isSilence("..."))
        XCTAssertTrue(JarvisSession.isSilence(" … "))
        XCTAssertTrue(JarvisSession.isSilence(""))
        XCTAssertFalse(JarvisSession.isSilence("Done."))
        XCTAssertTrue(JarvisSession.isSilence("<no speech>{pause}"))
        XCTAssertEqual(JarvisSession.stripNotes("On your screen.<no speech>{pause}"), "On your screen.")
        XCTAssertEqual(JarvisSession.stripNotes("[silence] ok"), " ok")
    }

    // MARK: Research

    func testResearchParse() {
        let text = """
        ANSWER: PostgreSQL 18 is the latest release.
        POINTS:
        - Async I/O
        * **Virtual** columns
        • uuidv7()
        """
        let src = [JarvisSource(title: "A", url: "https://a"), JarvisSource(title: "a", url: "https://a2"), JarvisSource(title: "B", url: "https://b")]
        let r = JarvisResearch.parse("q", text, sources: src, via: "Google Search")
        XCTAssertEqual(r.answer, "PostgreSQL 18 is the latest release.")
        XCTAssertEqual(r.points, ["Async I/O", "Virtual columns", "uuidv7()"])
        XCTAssertEqual(r.sources.map(\.title), ["A", "B"])          // same title once
        XCTAssertEqual(JarvisResearch.parse("q", "Just a plain reply.", sources: [], via: "x").answer, "Just a plain reply.")
    }

    func testLiveHelpers() {
        XCTAssertTrue(JarvisLive.needsLiveData("USD to INR exchange rate"))
        XCTAssertTrue(JarvisLive.needsLiveData("latest news on Swift"))
        XCTAssertFalse(JarvisLive.needsLiveData("who wrote Dune"))
        XCTAssertEqual(JarvisLive.describe(0), "Clear")
        XCTAssertEqual(JarvisLive.describe(95), "Thunderstorm")
    }

    /// Cleaned speech peaks at 40% of full scale, loses the hiss at the end, and leaves silence silent.
    @MainActor
    func testVoiceCleaning() {
        // 0.5 s of a loud 300 Hz tone, then 0.5 s of faint hiss.
        var pcm = Data()
        for i in 0..<24_000 {
            let v: Double = i < 12_000 ? sin(Double(i) * 2 * .pi * 300 / 24_000) * 0.95 : Double((i * 7919) % 200 - 100) / 32_768
            var x = Int16(v * 32_767).littleEndian
            pcm.append(Data(bytes: &x, count: 2))
        }
        let out = JarvisVoice.cleaned(pcm)
        // The hiss after the tone is cut off: about 0.5 s plus a short tail is left.
        XCTAssertGreaterThan(out.count, 24_000)
        XCTAssertLessThan(out.count, 28_000)
        let samples = out.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.map { abs(Int(Int16(littleEndian: $0))) }
        let peak = samples.max() ?? 0
        XCTAssertLessThan(peak, 14_000)
        XCTAssertGreaterThan(peak, 12_000)
        XCTAssertEqual(JarvisVoice.cleaned(Data(count: 960)).count, 960)
    }

    /// The content-credentials block Gemini adds after the sound is cut off.
    func testAudioOnlyCutsCredentials() {
        var pcm = Data(repeating: 1, count: 1000)
        let sound = pcm.count
        pcm.append(Data("C2PA".utf8))
        pcm.append(Data([0x1c, 0x1e, 0, 0, 0, 0, 0x1e, 0x1c]))
        pcm.append(Data("jumb".utf8))
        pcm.append(Data(repeating: 0xAA, count: 500))
        XCTAssertEqual(JarvisVoice.audioOnly(pcm).count, sound)
        XCTAssertEqual(JarvisVoice.audioOnly(Data(repeating: 3, count: 800)).count, 800)
    }

    /// Slowed speech is longer by the rate and not silent.
    @MainActor
    func testStretchedSpeech() throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false))
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
        b.frameLength = 24_000
        for i in 0..<24_000 { b.floatChannelData![0][i] = Float(sin(Double(i) * 2 * .pi * 300 / 24_000)) * 0.5 }
        let out = try XCTUnwrap(JarvisDuck.stretched(b, rate: 0.88))
        XCTAssertGreaterThan(out.frameLength, 27_000)
        let loud = (0..<Int(out.frameLength)).map { abs(out.floatChannelData![0][$0]) }.max() ?? 0
        XCTAssertGreaterThan(loud, 0.2)
    }

    func testWavHeader() {
        let w = JarvisVoice.wav(Data(repeating: 0, count: 480))
        XCTAssertEqual(w.count, 44 + 480)
        XCTAssertEqual(String(data: w.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: w[8..<12], encoding: .ascii), "WAVE")
        XCTAssertEqual(JarvisVoice.hash("a"), JarvisVoice.hash("a"))
        XCTAssertNotEqual(JarvisVoice.hash("a"), JarvisVoice.hash("b"))
    }

    func testCurrencyCode() {
        XCTAssertEqual(JarvisDefaults.currencyCode(" lkr "), "LKR")
        XCTAssertNil(JarvisDefaults.currencyCode("rupees"))
        XCTAssertNil(JarvisDefaults.currencyCode("L1R"))
    }

    // MARK: DB Explorer

    func testRedisCommandSplit() {
        XCTAssertEqual(DBRedisModel.split("HGETALL user:1"), ["HGETALL", "user:1"])
        XCTAssertEqual(DBRedisModel.split("SET greeting \"hello world\""), ["SET", "greeting", "hello world"])
        XCTAssertEqual(DBRedisModel.split("  GET   'a b'  "), ["GET", "a b"])
        XCTAssertTrue(DBRedisModel.readOnly.contains("HGETALL"))
        XCTAssertFalse(DBRedisModel.readOnly.contains("DEL"))
        XCTAssertFalse(DBRedisModel.readOnly.contains("FLUSHALL"))
    }

    func testDBKinds() {
        XCTAssertEqual(DBKind.redis.defaultPort, 6379)
        XCTAssertEqual(DBKind.mongodb.defaultPort, 27017)
        XCTAssertTrue(DBKind.redis.optionalLogin)
        XCTAssertFalse(DBKind.mssql.optionalLogin)
    }

    func testProcessSafety() {
        func row(_ name: String, _ path: String, uid: uid_t = getuid()) -> ProcRow {
            ProcRow(id: 99999, ppid: 1, uid: uid, name: name, path: path, memMB: 100, cpu: 0, diskMBps: 0, threads: 1)
        }
        XCTAssertTrue(ProcessKinds.isSystem(row("WindowServer", "/System/Library/X/WindowServer", uid: 88)))
        XCTAssertTrue(ProcessKinds.isSystem(row("Dock", "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock")))
        XCTAssertTrue(ProcessKinds.isSystem(row("Finder", "/Applications/Finder")))                 // critical by name
        XCTAssertTrue(ProcessKinds.isSystem(row("node", "/opt/homebrew/bin/node", uid: 0)))          // not yours
        XCTAssertFalse(ProcessKinds.isSystem(row("node", "/opt/homebrew/bin/node")))
        XCTAssertNotNil(ProcessKinds.warning(row("limactl", "/opt/homebrew/bin/limactl")))
        XCTAssertNotNil(ProcessKinds.warning(row("postgres", "/opt/homebrew/bin/postgres")))
        XCTAssertNil(ProcessKinds.warning(row("node", "/opt/homebrew/bin/node")))
        XCTAssertEqual(MonitorFormat.mem(512), "512 MB")
        XCTAssertEqual(MonitorFormat.mem(2048), "2.0 GB")
    }

    func testProcessSamplerReadsThisProcess() {
        let s = ProcessSampler()
        _ = s.sample()
        let me = s.sample().first { $0.id == ProcessInfo.processInfo.processIdentifier }
        XCTAssertNotNil(me)
        XCTAssertGreaterThan(me?.memMB ?? 0, 1)
        XCTAssertGreaterThan(me?.threads ?? 0, 0)
    }

    func testServicePromptDetection() {
        for yes in ["Password:", "Enter passphrase for key '/x':", "Continue? (y/n)", "Overwrite [y/N]", "mysql>", "Name:"] {
            XCTAssertTrue(ServiceRuntime.looksLikePrompt(yes), yes)
        }
        for no in [".", ". . .", "....", "waiting for SQL Server", "45%", "⠋", "Loading...", ""] {
            XCTAssertFalse(ServiceRuntime.looksLikePrompt(no), no)
        }
    }

    // MARK: Secrets

    func testRedactor() {
        let (text, n) = Redactor.clean("aws AKIAABCDEFGHIJKLMNOP and password: hunter2 and sk-ant-abcdefghijklmnopqrstuvwxyz")
        XCTAssertEqual(n, 3)
        XCTAssertFalse(text.contains("AKIA"))
        XCTAssertFalse(text.contains("hunter2"))
        XCTAssertFalse(text.contains("sk-ant"))
        XCTAssertEqual(Redactor.clean("nothing secret here").removed, 0)
    }
}
