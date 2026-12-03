//
//  JarvisTests.swift
//  DevDashTests
//
//  Pure parts of Jarvis: Gemini Live messages, wake phrase, the yes check, name matching, WhatsApp numbers,
//  Claude Code session logs, and secret removal.
//

import XCTest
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
