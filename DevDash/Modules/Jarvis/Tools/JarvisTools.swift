//
//  JarvisTools.swift
//  DevDash
//
//  What Jarvis can do, as Gemini function declarations, and the Swift that does it.
//  Every call is logged. Opening things and making drafts runs at once: nothing is ever sent or saved by Jarvis.
//  DevDash changes (start, stop, restart, DNS update) wait for a yes: spoken, or the Yes button on the panel.
//

import AppKit
import Foundation

@MainActor
enum JarvisTools {
    /// Function declarations for the Live setup.
    static var declarations: [[String: any Sendable]] {
        [
            fn("end_conversation", "Close Jarvis and go back to the background. Call after saying goodbye, when the user says they are done.", [:]),
            fn("open_app", "Open or bring forward a Mac app by name, e.g. \"Visual Studio Code\", \"Safari\", \"Slack\", \"Calendar\".",
               ["name": ("STRING", "The app's name as the user said it.")], required: ["name"]),
            fn("open_url", "Open a web page in the default browser.",
               ["url": ("STRING", "Full URL starting with https://")], required: ["url"]),
            fn("google", "Search Google and show the real results page in a Jarvis window, then read its text to answer. Use for look-ups, rates, prices, scores, news, weather, \"how has X changed\", anything current.",
               ["query": ("STRING", "What to search for, as you would type it into Google.")], required: ["query"]),
            fn("research", "Research a topic in depth (only when the user asks to research or summarise sources): answer, key points and sources in a Jarvis window. Look something up on the web and show the answer, key points and sources in a Jarvis window. Use for look up, find out, search, research, what's the latest on. Takes 5-15 seconds.",
               ["question": ("STRING", "The question, complete, e.g. \"latest PostgreSQL version and what changed\".")],
               required: ["question"]),
            fn("exchange_rate", "Today's exchange rate between two currencies (about 166, e.g. USD, EUR, GBP, INR, LKR, JPY, AUD). Shown in a window.",
               ["from": ("STRING", "Three-letter code, e.g. USD."),
                "to": ("STRING", "Three-letter code. Omit to use the user's home currency."),
                "amount": ("NUMBER", "Amount to convert. Default 1.")],
               required: ["from"]),
            fn("weather", "Current weather and today's forecast for a place. Shown in a window.",
               ["place": ("STRING", "City or place name. Omit to use the user's home city.")]),
            fn("set_default", "Save one of the user's defaults: currency (three letters, e.g. LKR), city, or any other the user asks to keep (units, playlist…). Only after the user agreed.",
               ["kind": ("STRING", "Name: currency, city, or another short name."), "value": ("STRING", "The value.")], required: ["kind", "value"]),
            fn("remove_default", "Remove one of the user's defaults.", ["kind": ("STRING", "Its name.")], required: ["kind"]),
            fn("show_defaults", "Show the user's defaults in a window (one live window).", [:]),
            fn("search_web", "Open a Google search in the user's browser. Only when the user says the browser or Google explicitly.",
               ["query": ("STRING", "What to search for.")], required: ["query"]),
            fn("play_youtube", "Find a video on YouTube and start playing it in the browser.",
               ["query": ("STRING", "What to play, e.g. \"lofi beats\" or \"WWDC keynote\".")], required: ["query"]),

            // The Mac's Calendar (all accounts added in macOS Calendar).
            fn("calendar_events", "Read events from the Mac's Calendar (all the user's calendars) and show them in a window.",
               ["date": ("STRING", "First day as YYYY-MM-DD. Omit for today."),
                "days": ("INTEGER", "How many days, 1 to 31. Default 1.")]),
            fn("calendar_next", "The next event in the Mac's Calendar and how soon it starts.", [:]),
            fn("calendar_add", "Add an event to the Mac's Calendar. Returns a question; nothing is added until the user says yes.",
               ["title": ("STRING", "Event title."),
                "start": ("STRING", "Local start as YYYY-MM-DDTHH:MM, or YYYY-MM-DD for all day."),
                "minutes": ("INTEGER", "Length in minutes. Default 30."),
                "calendar": ("STRING", "Calendar name, only if the user named one."),
                "location": ("STRING", "Optional."), "notes": ("STRING", "Optional.")],
               required: ["title", "start"]),

            // Google in the browser (the user's signed-in account). Drafts only: the user presses Save or Send.
            fn("calendar_show", "Show Google Calendar in the browser. Only when the user asks for the browser or Google Calendar.",
               ["date": ("STRING", "Day to show as YYYY-MM-DD. Omit for today."),
                "view": ("STRING", "day, week or month. Default day.")]),
            fn("calendar_draft_event", "Open a new Google Calendar event, filled in, in the browser. The user checks it and presses Save.",
               ["title": ("STRING", "Event title."),
                "start": ("STRING", "Local start time as YYYY-MM-DDTHH:MM, or YYYY-MM-DD for all day."),
                "minutes": ("INTEGER", "Length in minutes. Default 30."),
                "details": ("STRING", "Description. Optional."),
                "location": ("STRING", "Place or link. Optional."),
                "guests": ("STRING", "Comma-separated email addresses. Only addresses the user said or spelled.")],
               required: ["title", "start"]),
            fn("gmail_draft", "Open a Gmail compose window, filled in, in the browser. Never sends; the user reviews and presses Send.",
               ["to": ("STRING", "Comma-separated email addresses. Leave empty unless the user gave a full address."),
                "subject": ("STRING", "Subject line."),
                "body": ("STRING", "The email text, written for the user in their voice."),
                "cc": ("STRING", "Optional cc addresses.")],
               required: ["subject", "body"]),
            fn("slack_draft", "Type a draft message into a person's Slack DM in the Slack app. Never sends; the user reads it and presses Enter.",
               ["to": ("STRING", "The person's name as it appears in Slack, e.g. \"Alex\" or \"Alex Morgan\"."),
                "message": ("STRING", "The message, written for the user in their voice. Short and plain.")],
               required: ["to", "message"]),
            fn("whatsapp_draft", "Open a WhatsApp chat in the WhatsApp app with the message typed in. Never sends; the user presses Enter.",
               ["to": ("STRING", "Contact name as in the Mac's Contacts. Optional if a number is given."),
                "number": ("STRING", "Phone number with country code, only if the user said it."),
                "message": ("STRING", "The message, in the user's voice, short and plain.")],
               required: ["message"]),
            fn("gmail_search", "Open Gmail in the browser showing a search, e.g. \"from:alex\", \"is:unread\".",
               ["query": ("STRING", "Gmail search words.")], required: ["query"]),

            fn("show_on_screen", "Show a titled list of short lines in a window beside the HUD, with a Copy button. Several can be open at once.",
               ["title": ("STRING", "Two or three words, e.g. \"EC2 IPs\"."),
                "lines": ("STRING", "The lines to show, separated by newlines. Short, one fact per line.")],
               required: ["title", "lines"]),
            fn("show_chart", "Open a chart beside the HUD. Either a live chart of this Mac (metric: cpu, memory, network, disk; last 60 s, updating), or bars from data you have (data + unit).",
               ["title": ("STRING", "Short title, e.g. \"CPU\" or \"Disk per server\"."),
                "metric": ("STRING", "cpu, memory, network or disk for a live chart. Omit when giving data."),
                "data": ("STRING", "For bars: one \"label: number\" per line, e.g. \"web: 72\"."),
                "unit": ("STRING", "Unit for bars, e.g. %, GB, ms.")],
               required: ["title"]),
            fn("draw", "Draw a diagram or simple picture in a window beside the HUD, as SVG you write.",
               ["title": ("STRING", "Short title."),
                "svg": ("STRING", "One <svg> element with a viewBox about 460x330. Style: lines stroke=\"#5AD8FF\" stroke-width 1.5, shapes fill=\"none\" or fill=\"rgba(90,216,255,0.12)\", text fill=\"#DDF5FF\" font-size 12-14. No background rect, no scripts, no images, no links. Keep it simple: at most about 40 elements.")],
               required: ["title", "svg"]),
            fn("music_play", "Play from the Music app's library: a playlist, a song, or an artist. With nothing given, resume. Opens the Now Playing window.",
               ["playlist": ("STRING", "Playlist name."), "song": ("STRING", "Song title words."), "artist": ("STRING", "Artist name.")]),
            fn("music_control", "Control the Music app: pause, resume, next, previous, stop, shuffle_on, shuffle_off, volume_up, volume_down, volume (with value 0-100).",
               ["action": ("STRING", "One of the actions."), "value": ("INTEGER", "Volume 0-100, only for action volume.")],
               required: ["action"]),
            fn("media_key", "Pause, play or skip whatever is playing on the Mac, in any app: YouTube or Netflix in a browser, Spotify, podcasts, Music. Works like the keyboard's media keys. Use for 'pause the video', 'stop Netflix', 'resume', 'next'.",
               ["action": ("STRING", "play_pause, next or previous.")], required: ["action"]),
            fn("music_now_playing", "Say what is playing in the Music app and show the Now Playing window.", [:]),
            fn("show_web", "Show a web page in a window beside the HUD (a status page, docs, a news page). For signing in, use open_url instead.",
               ["url": ("STRING", "Full https:// address."), "title": ("STRING", "Short title.")],
               required: ["url"]),
            fn("gemini_usage", "How much Jarvis has used Gemini today and in the last 7 days, counted by DevDash.", [:]),
            fn("close_windows", "Close windows you opened beside the HUD (lists, charts, Now Playing, drawings).",
               ["which": ("STRING", "\"all\", \"last\" for the newest, or words from its title or kind, e.g. \"cpu chart\", \"now playing\", \"drawing\".")],
               required: ["which"]),
            fn("copy_to_clipboard", "Put text on the Mac clipboard so the user can paste it. Use when they say copy it, put it in the clipboard, let me copy that.",
               ["text": ("STRING", "Exactly the text to copy, nothing added. For an IP, just the IP.")], required: ["text"]),
            fn("my_ip", "This Mac's IP addresses: local network addresses, and the public internet address.", [:]),

            // Todos and reminders
            fn("add_todo", "Add a todo. With a time it is also a reminder: Jarvis reminds the user when it is due.",
               ["text": ("STRING", "The todo, short, e.g. \"Call Sam about the release\"."),
                "at": ("STRING", "Local due time as YYYY-MM-DDTHH:MM, if the user gave a time or day."),
                "in_minutes": ("INTEGER", "Minutes from now, for \"in 20 minutes\".")],
               required: ["text"]),
            fn("list_todos", "List open todos and reminders, and show them in a window.", [:]),
            fn("complete_todo", "Mark a todo done.", ["query": ("STRING", "Words from the todo.")], required: ["query"]),
            fn("delete_todo", "Delete a todo. Returns a question; nothing is removed until the user says yes.",
               ["query": ("STRING", "Words from the todo.")], required: ["query"]),
            fn("health_reminders", "Turn health reminders on or off or change how often: break (after minutes of use), eyes (look far away), water.",
               ["kind": ("STRING", "break, eyes or water."), "every_minutes": ("INTEGER", "How often; 0 turns it off.")],
               required: ["kind", "every_minutes"]),
            fn("health_status", "Read the current health reminder settings, the active hours, and when each comes next.", [:]),
            fn("health_hours", "Set the hours health reminders are active. 0 and 24 means all day.",
               ["from_hour": ("INTEGER", "Start hour 0-23."), "to_hour": ("INTEGER", "End hour 1-24.")],
               required: ["from_hour", "to_hour"]),

            // Memory
            fn("remember", "Save a fact to long-term memory when the user says remember, note or don't forget.",
               ["fact": ("STRING", "The fact, in a short full sentence, e.g. \"The AWS profile for staging is team-dev.\"")], required: ["fact"]),
            fn("recall_memory", "Search long-term memory: saved facts and past conversations (30 days).",
               ["query": ("STRING", "A few key words to look for.")], required: ["query"]),
            fn("forget_memory", "Remove saved facts that match, when the user asks you to forget something. Returns a question; nothing is removed until the user says yes.",
               ["query": ("STRING", "Words from the fact to forget.")], required: ["query"]),

            // Claude Code
            fn("claude_status", "List Claude Code sessions on this Mac (running or active in the last 12 hours): project, branch, what each is doing.", [:]),
            fn("claude_read", "Read one Claude Code session: what it is doing, the user's last prompt and Claude's last reply.",
               ["project": ("STRING", "Project folder name as the user said it. Omit for the most recent session.")]),
            fn("claude_send", "Type a prompt into a Claude Code session in VS Code and press Return. Returns a question; nothing is typed until the user says yes.",
               ["project": ("STRING", "Project folder name."), "prompt": ("STRING", "Exactly what to send to Claude.")],
               required: ["project", "prompt"]),

            // DevDash
            fn("devdash_status", "Read what is running in DevDash. Services are individual processes; a stack is only a group of services (and container engines) started together. Ask for one kind and/or running only.",
               ["kind": ("STRING", "all, services, stacks, containers, vms, tunnels, ec2 or dns. Default all."),
                "running_only": ("BOOLEAN", "Only what is running.")]),
            fn("devdash_system", "Read this Mac's CPU, memory, free disk and the busiest apps.", [:]),
            fn("devdash_open_page", "Show a DevDash page: services, stacks, ec2, dns, docker, vms, resources, storage, repositories, settings.",
               ["page": ("STRING", "Page name.")], required: ["page"]),
            fn("ec2_ip", "Fetch the current public IP of an EC2 server or a whole server group from AWS.",
               ["target": ("STRING", "Server or group name as the user said it.")], required: ["target"]),
            fn("ec2_health", "Run DevDash's health check on an EC2 server or group (state, checks, memory, disk, problems).",
               ["target": ("STRING", "Server or group name.")], required: ["target"]),
            fn("devdash_control", "Start, stop or restart a DevDash service, stack, container, VM or SSH tunnel. Returns a question; nothing happens until the user says yes.",
               ["action": ("STRING", "start, stop or restart."), "target": ("STRING", "Name as the user said it.")],
               required: ["action", "target"]),
            fn("dns_update", "Point a Route 53 DNS record at its linked EC2 server's current IP. Returns a question; nothing changes until the user says yes.",
               ["record": ("STRING", "Record name, e.g. \"v5\" or \"api.example.com\".")], required: ["record"]),
            fn("confirm_action", "Run the waiting change. Call only right after the user clearly said yes to its question.",
               ["confirm_id": ("STRING", "The confirm_id from the question.")], required: ["confirm_id"]),
            fn("cancel_action", "Drop the waiting change when the user says no.", [:]),
        ]
    }

    /// The Live tools list: our functions plus Gemini's own Google Search for spoken answers.
    static func liveTools(search: Bool) -> [[String: any Sendable]] {
        var tools: [[String: any Sendable]] = [["functionDeclarations": declarations]]
        if search { tools.append(["googleSearch": [String: any Sendable]()]) }
        return tools
    }

    /// Runs one call and returns the result for the model. `end_conversation` is handled by the session.
    static func run(_ name: String, _ argsJSON: String) async -> [String: Any] {
        let args = (try? JSONSerialization.jsonObject(with: Data(argsJSON.utf8))) as? [String: Any] ?? [:]
        func str(_ k: String) -> String { (args[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        JarvisLog.write("tool", "\(name) \(argsJSON)")
        let result: [String: Any]
        switch name {
        case "open_app": result = openApp(str("name"))
        case "open_url": result = openURL(str("url"))
        case "search_web": result = searchWeb(str("query"))
        case "research": result = await research(str("question"))
        case "google": result = await google(str("query"))
        case "set_default": result = JarvisDefaults.shared.set(str("kind"), str("value"))
        case "remove_default": JarvisDefaults.shared.remove(str("kind")); result = ["ok": true]
        case "show_defaults":
            JarvisStage.shared.open("Defaults", .defaults)
            result = ["defaults": JarvisDefaults.shared.list.map { "\($0.name): \($0.value)" }]
        case "exchange_rate":
            let from = str("from"), to = str("to").isEmpty ? JarvisDefaults.shared.currency : str("to")
            if to.isEmpty { result = ["error": "No target currency and no home currency set. Ask which currency."]; break }
            switch await JarvisLive.rate(from: from, to: to, amount: (args["amount"] as? NSNumber)?.doubleValue ?? 1) {
            case .success(let r):
                JarvisStage.shared.open("\(from.uppercased()) → \(to.uppercased())", .list(r.lines), group: "rates")
                result = ["answer": r.answer]
            case .failure(let e):
                _ = searchWeb("\(from) to \(to) exchange rate")
                result = ["error": e.text, "note": "The Google search for it is open in the browser. Say that briefly."]
            }
        case "weather":
            let place = str("place").isEmpty ? JarvisDefaults.shared.city : str("place")
            if place.isEmpty { result = ["error": "No place and no home city set. Ask which city."]; break }
            switch await JarvisLive.weather(place) {
            case .success(let w):
                JarvisStage.shared.open("Weather · \(w.title)", .list(w.lines), group: "weather")
                result = ["answer": w.answer]
            case .failure(let e): result = ["error": e.text]
            }
        case "play_youtube": result = await playYouTube(str("query"))
        case "calendar_events":
            let day = str("date").isEmpty ? Date() : (Self.dayOnly(str("date")) ?? Date())
            result = await JarvisCalendar.show(day: day, days: args["days"] as? Int ?? 1)
        case "calendar_next": result = await JarvisCalendar.next()
        case "calendar_add":
            let s = str("start")
            if let start = JarvisReminders.dueDate(at: s, inMinutes: nil) {
                result = ask(await JarvisCalendar.planAdd(title: str("title"), start: start, minutes: args["minutes"] as? Int ?? 30,
                                                          allDay: false, calendar: str("calendar"), location: str("location"), notes: str("notes")))
            } else if let day = Self.dayOnly(s) {
                result = ask(await JarvisCalendar.planAdd(title: str("title"), start: day, minutes: 0, allDay: true,
                                                          calendar: str("calendar"), location: str("location"), notes: str("notes")))
            } else { result = ["error": "Start must be YYYY-MM-DDTHH:MM or YYYY-MM-DD."] }
        case "calendar_show": result = calendarShow(date: str("date"), view: str("view"))
        case "calendar_draft_event":
            result = calendarDraft(title: str("title"), start: str("start"), minutes: args["minutes"] as? Int ?? 30,
                                   details: str("details"), location: str("location"), guests: str("guests"))
        case "gmail_draft": result = gmailDraft(to: str("to"), subject: str("subject"), body: str("body"), cc: str("cc"))
        case "gmail_search": result = gmailSearch(str("query"))
        case "whatsapp_draft":
            let to = str("to"), num = str("number"), msg = str("message")
            switch await Task.detached(operation: { await WhatsAppDrafter.draft(msg, to: to, number: num) }).value {
            case .drafted(let who): result = ["ok": true, "drafted_to": who, "note": "Open in WhatsApp, not sent. The user presses Enter."]
            case .picker(let note): result = ["ok": true, "drafted_to": "chat picker", "note": note]
            case .failed(let why): result = ["error": why]
            }
        case "slack_draft":
            let to = str("to"), msg = str("message")
            switch await Task.detached(operation: { await SlackDrafter.draft(msg, to: to) }).value {
            case .drafted(let who): result = ["ok": true, "drafted_to": who, "note": "Typed into Slack, not sent. The user presses Enter to send."]
            case .failed(let why): result = ["error": why]
            }
        case "copy_to_clipboard": result = copy(str("text"))
        case "show_web":
            if let u = URL(string: str("url")), let scheme = u.scheme?.lowercased(), ["https", "http"].contains(scheme), u.host != nil {
                JarvisStage.shared.open(str("title").isEmpty ? (u.host ?? "Web") : str("title"), .web(u))
                result = ["ok": true, "shown": u.host ?? ""]
            } else { result = ["error": "Only web addresses (https) can be shown."] }
        case "gemini_usage": result = JarvisUsage.shared.report()
        case "close_windows":
            let open = JarvisStage.shared.windows.map(\.title)
            let closed = JarvisStage.shared.close(matching: str("which"))
            result = closed.isEmpty
                ? ["error": open.isEmpty ? "No windows are open." : "No window matches that. Open: \(open.joined(separator: ", "))."]
                : ["ok": true, "closed": closed]
        case "draw":
            if let svg = JarvisSVG.clean(str("svg")) {
                JarvisStage.shared.open(str("title").isEmpty ? "Drawing" : str("title"), .drawing(svg))
                result = ["ok": true, "shown": "drawing"]
            } else { result = ["error": "That was not an <svg> element."] }
        case "music_play":
            result = JarvisMusic.shared.play(playlist: str("playlist"), song: str("song"), artist: str("artist"))
            if result["error"] == nil { JarvisStage.shared.open("Now Playing", .nowPlaying) }
        case "music_control":
            result = JarvisMusic.shared.control(str("action"), value: args["value"] as? Int)
        case "media_key": result = MediaKeys.press(str("action"))
        case "music_now_playing":
            JarvisMusic.shared.refresh()
            if let t = JarvisMusic.shared.track {
                result = ["name": t.name, "artist": t.artist, "album": t.album, "playing": t.playing]
                JarvisStage.shared.open("Now Playing", .nowPlaying)
            } else { result = ["playing": false, "note": "Nothing is playing in Music."] }
        case "show_chart": result = showChart(title: str("title"), metric: str("metric"), data: str("data"), unit: str("unit"))
        case "show_on_screen":
            let lines = str("lines").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if lines.isEmpty { result = ["error": "Nothing to show."] } else {
                JarvisStage.shared.open(str("title"), .list(Array(lines.prefix(30))))
                result = ["ok": true, "shown": str("title")]
            }
        case "my_ip": result = await myIP()
        case "add_todo":
            result = addTodo(str("text"), at: str("at"), inMinutes: args["in_minutes"] as? Int)
            // The todos window, if open, updates by itself; grow it to fit.
            if result["error"] == nil, JarvisStage.shared.windows.contains(where: { $0.content == .todos }) {
                JarvisStage.shared.open("Todos", .todos)
            }
        case "list_todos":
            let open = JarvisReminders.shared.open
            let lines = open.map { t in t.due.map { "\(t.text) — \($0.formatted(date: .abbreviated, time: .shortened))" } ?? t.text }
            JarvisStage.shared.open("Todos", .todos)
            result = ["open": lines, "count": lines.count]
        case "complete_todo":
            let hits = JarvisReminders.shared.find(str("query"))
            if hits.count == 1 { JarvisReminders.shared.complete(hits[0].id); result = ["ok": true, "done": hits[0].text] }
            else { result = ["error": hits.isEmpty ? "No open todo matches that." : "Several match: \(hits.map(\.text).joined(separator: "; ")). Which one?"] }
        case "delete_todo":
            let hits = JarvisReminders.shared.find(str("query"))
            if hits.count == 1 {
                let t = hits[0]
                result = ask(.success(JarvisPlan(question: "Delete the todo \"\(t.text)\"?") {
                    JarvisReminders.shared.delete(t.id); return ["ok": true, "done": "deleted \(t.text)"]
                }))
            } else { result = ["error": hits.isEmpty ? "No open todo matches that." : "Several match: \(hits.map(\.text).joined(separator: "; ")). Which one?"] }
        case "health_reminders": result = healthReminders(str("kind"), every: args["every_minutes"] as? Int ?? 0)
        case "health_status": result = JarvisReminders.shared.healthStatus()
        case "health_hours":
            let r = JarvisReminders.shared
            r.fromHour = max(0, min(23, args["from_hour"] as? Int ?? 8))
            r.toHour = max(1, min(24, args["to_hour"] as? Int ?? 20))
            result = r.healthStatus()
        case "remember":
            result = JarvisMemory.shared.remember(str("fact")).map { ["ok": true, "remembered": $0.text] } ?? ["error": "Nothing to remember."]
        case "recall_memory":
            let found = JarvisMemory.shared.search(str("query"))
            result = found.facts.isEmpty && found.talk.isEmpty
                ? ["found": false, "note": "Nothing in memory about that. Say so."]
                : ["facts": found.facts, "past_conversations": found.talk]
        case "forget_memory":
            let q = str("query")
            let matches = JarvisMemory.shared.search(q).facts
            result = matches.isEmpty ? ["error": "No saved fact matches that."]
                : ask(.success(JarvisPlan(question: "Forget: \(matches.prefix(3).joined(separator: "; "))?") {
                    let gone = JarvisMemory.shared.forget(q)
                    return gone.isEmpty ? ["error": "Nothing removed."] : ["ok": true, "done": "forgot \(gone.count) fact(s)", "forgot": gone]
                }))
        case "claude_status": result = await claudeStatus()
        case "claude_read": result = await claudeRead(str("project"))
        case "claude_send": result = ask(await claudeSendPlan(str("project"), str("prompt")))
        case "devdash_status": result = JarvisDevDash.status(kind: str("kind"), runningOnly: args["running_only"] as? Bool ?? false)
        case "devdash_system": result = await JarvisDevDash.systemLoad()
        case "devdash_open_page": result = JarvisDevDash.openPage(str("page"))
        case "ec2_ip": result = await JarvisDevDash.ec2IP(str("target"))
        case "ec2_health": result = await JarvisDevDash.ec2Health(str("target"))
        case "devdash_control": result = ask(JarvisDevDash.planControl(str("action"), str("target")))
        case "dns_update": result = ask(await JarvisDevDash.planDNSUpdate(str("record")))
        case "confirm_action": result = await confirm(str("confirm_id"))
        case "cancel_action": result = cancel()
        default: result = ["error": "Unknown tool \(name)."]
        }
        JarvisLog.write("tool", "\(name) → \(result)")
        return result
    }

    // MARK: Tools

    static func openApp(_ name: String) -> [String: Any] {
        guard !name.isEmpty else { return ["error": "No app name given."] }
        guard let url = findApp(name) else { return ["error": "No app called \(name) is installed."] }
        let app = url.deletingPathExtension().lastPathComponent
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return ["ok": true, "opened": app]
    }

    static func openURL(_ text: String) -> [String: Any] {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else {
            return ["error": "Only web addresses (https) can be opened."]
        }
        NSWorkspace.shared.open(url)
        return ["ok": true, "opened": url.absoluteString]
    }

    static func searchWeb(_ query: String) -> [String: Any] {
        guard !query.isEmpty else { return ["error": "No search words given."] }
        var c = URLComponents(string: "https://www.google.com/search")!
        c.queryItems = [URLQueryItem(name: "q", value: query)]
        NSWorkspace.shared.open(c.url!)
        return ["ok": true, "searched": query]
    }

    /// Opens the first matching video. Reads the public results page (no cookies, no account) to find its id;
    /// if that fails, opens the results page instead.
    static func playYouTube(_ query: String) async -> [String: Any] {
        guard !query.isEmpty else { return ["error": "Nothing to play given."] }
        var c = URLComponents(string: "https://www.youtube.com/results")!
        c.queryItems = [URLQueryItem(name: "search_query", value: query)]
        let results = c.url!
        if let id = await firstVideoID(results) {
            NSWorkspace.shared.open(URL(string: "https://www.youtube.com/watch?v=\(id)")!)
            return ["ok": true, "playing": query]
        }
        NSWorkspace.shared.open(results)
        return ["ok": true, "note": "Opened the search results; the user can pick a video."]
    }

    // MARK: Todos

    static func addTodo(_ text: String, at: String, inMinutes: Int?) -> [String: Any] {
        let due = JarvisReminders.dueDate(at: at, inMinutes: inMinutes)
        if !at.isEmpty && due == nil && inMinutes == nil { return ["error": "Time must be YYYY-MM-DDTHH:MM."] }
        if let d = due, d < Date().addingTimeInterval(-60) { return ["error": "That time has already passed."] }
        guard let t = JarvisReminders.shared.add(text, due: due) else { return ["error": "Nothing to add."] }
        return ["ok": true, "added": t.text, "due": t.due.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "no time"]
    }

    static func healthReminders(_ kind: String, every raw: Int) -> [String: Any] {
        let every = max(0, min(240, raw))
        let r = JarvisReminders.shared
        switch kind.lowercased() {
        case "break": r.breakEvery = every
        case "eyes", "eye": r.eyesEvery = every
        case "water", "drink": r.waterEvery = every
        default: return ["error": "Kind must be break, eyes or water."]
        }
        return ["ok": true, "kind": kind, "every_minutes": every, "hours": "\(r.fromHour):00 to \(r.toHour):00"]
    }

    static func dayOnly(_ s: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current; f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(s.prefix(10)))
    }

    // MARK: Google in a Jarvis window

    static func google(_ query: String) async -> [String: Any] {
        guard !query.isEmpty else { return ["error": "Nothing to search for."] }
        var c = URLComponents(string: "https://www.google.com/search")!
        c.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "hl", value: "en")]
        let url = c.url!
        JarvisStage.shared.open("Google · \(query)", .web(url))
        guard let text = await JarvisWebPages.shared.text(of: url) else {
            return ["shown": true, "note": "The Google results are on screen but could not be read yet. Say they are on screen."]
        }
        let low = text.lowercased()
        if low.contains("unusual traffic") || low.contains("not a robot") || low.contains("before you continue") {
            return ["shown": true, "note": "Google shows a check or consent page in the window; the user can answer it there. Say that briefly. For rates or weather you can also use exchange_rate or weather."]
        }
        return ["shown": true, "page_text": text,
                "note": "The real Google results are on screen. Answer from page_text in one or two short sentences (the top answer, number, or summary). Do not read the page out."]
    }

    // MARK: Research

    static func research(_ question: String) async -> [String: Any] {
        guard !question.isEmpty else { return ["error": "No question given."] }
        guard let key = JarvisSession.shared.loadKey() else { return ["error": "No Gemini key."] }
        switch await JarvisResearch.run(question, apiKey: key) {
        case .failure(let e) where e.text == "LIVE":
            _ = searchWeb(question)
            return ["ok": true, "opened": "Google search in the browser",
                    "note": "Web search inside Jarvis is not available on the free tier right now, so the Google results are open in the browser. Say that in a few words."]
        case .failure(let e): return ["error": e.text]
        case .success(let r):
            JarvisStage.shared.open("Research", .research(r))
            return ["answer": r.answer, "points": r.points, "sources": r.sources.count, "via": r.via,
                    "note": "The answer, points and sources are on screen. Say only the answer, in one or two short sentences."]
        }
    }

    // MARK: Charts

    static func showChart(title: String, metric: String, data: String, unit: String) -> [String: Any] {
        if let m = JarvisMetric(rawValue: metric.lowercased()) {
            JarvisStage.shared.open(title.isEmpty ? m.title : title, .live(m))
            return ["ok": true, "shown": "live \(m.title) chart"]
        }
        let bars = parseBars(data)
        guard !bars.isEmpty else { return ["error": "Give a metric (cpu, memory, network, disk) or data lines like \"web: 72\"."] }
        JarvisStage.shared.open(title, .bars(Array(bars.prefix(20)), unit: unit))
        return ["ok": true, "shown": "\(bars.count) bars"]
    }

    /// "label: 12.5" per line (also "label = 12.5" or "label 12.5 %"); lines without a number are skipped.
    nonisolated static func parseBars(_ data: String) -> [JarvisBar] {
        func number(_ s: Substring) -> Double? {
            guard let r = s.range(of: #"-?\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
            return Double(s[r])
        }
        return data.split(whereSeparator: { $0 == "\n" || $0 == ";" }).compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            let label: String, value: Double?
            if let sep = line.lastIndex(where: { $0 == ":" || $0 == "=" }) {
                label = line[..<sep].trimmingCharacters(in: .whitespaces)
                value = number(line[line.index(after: sep)...])
            } else {
                // "db 88 %": the label is everything before the first token that is a number.
                let tokens = line.split(separator: " ")
                guard let i = tokens.firstIndex(where: { Double($0) != nil }) else { return nil }
                label = tokens[..<i].joined(separator: " ")
                value = Double(tokens[i])
            }
            guard let value, !label.isEmpty else { return nil }
            return JarvisBar(label: label, value: value)
        }
    }

    // MARK: Clipboard and IP

    static func copy(_ text: String) -> [String: Any] {
        guard !text.isEmpty else { return ["error": "Nothing to copy."] }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        return ["ok": true, "copied": text.count > 60 ? String(text.prefix(60)) + "…" : text]
    }

    /// Local addresses from the network interfaces; public address from Cloudflare's trace page (no account, no cookies).
    static func myIP() async -> [String: Any] {
        var local: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
                guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
                let name = String(cString: p.pointee.ifa_name)
                guard name.hasPrefix("en") else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    local.append(String(cString: host))
                }
            }
            freeifaddrs(ifaddr)
        }
        var result: [String: Any] = ["local": local]
        var req = URLRequest(url: URL(string: "https://1.1.1.1/cdn-cgi/trace")!, timeoutInterval: 5)
        req.httpShouldHandleCookies = false
        if let (data, _) = try? await URLSession(configuration: .ephemeral).data(for: req),
           let line = String(decoding: data, as: UTF8.self).split(separator: "\n").first(where: { $0.hasPrefix("ip=") }) {
            result["public"] = String(line.dropFirst(3))
        } else {
            result["public"] = "unavailable"
        }
        return result
    }

    // MARK: Claude Code

    static func claudeStatus() async -> [String: Any] {
        let list = await ClaudeCode.sessions()
        guard !list.isEmpty else { return ["sessions": [], "note": "No Claude Code sessions in the last 12 hours."] }
        return ["sessions": list.map { s in
            let mins = Int(Date().timeIntervalSince(s.updated) / 60)
            return "\(s.project)\(s.branch.isEmpty ? "" : " (\(s.branch))"): \(s.state), last activity \(mins) min ago"
        }]
    }

    private static func claudeSession(_ spoken: String) async -> Result<ClaudeSessionInfo, JarvisError> {
        let list = await ClaudeCode.sessions()
        guard !list.isEmpty else { return .failure(JarvisError("No Claude Code sessions in the last 12 hours.")) }
        if spoken.isEmpty { return .success(list[0]) }
        let hits = JarvisDevDash.match(spoken, in: list.map(\.project))
        if hits.count == 1 { return .success(list[hits[0]]) }
        let names = list.map(\.project).joined(separator: ", ")
        return .failure(JarvisError(hits.isEmpty ? "No Claude session for \(spoken). Sessions: \(names)." : "\(spoken) matches several: \(names). Ask which."))
    }

    static func claudeRead(_ spoken: String) async -> [String: Any] {
        switch await claudeSession(spoken) {
        case .failure(let e): return ["error": e.text]
        case .success(let s):
            return ["project": s.project, "branch": s.branch, "state": s.state, "running": s.running,
                    "last_prompt": s.lastPrompt, "last_reply": s.lastReply,
                    "note": "Summarise the reply in a sentence or two. Do not read code aloud."]
        }
    }

    static func claudeSendPlan(_ spoken: String, _ prompt: String) async -> Result<JarvisPlan, JarvisError> {
        guard !prompt.isEmpty else { return .failure(JarvisError("No prompt given.")) }
        return await claudeSession(spoken).flatMap { s in
            guard s.running else { return .failure(JarvisError("The \(s.project) session is closed.")) }
            let preview = prompt.count > 80 ? String(prompt.prefix(80)) + "…" : prompt
            return .success(JarvisPlan(question: "Send to Claude in \(s.project): \"\(preview)\"?") {
                switch await ClaudeCode.send(prompt, to: s) {
                case .sent: return ["ok": true, "done": "sent to Claude in \(s.project)"]
                case .clipboard(let why): return ["error": why]
                }
            })
        }
    }

    // MARK: Google in the browser

    static func calendarShow(date: String, view: String) -> [String: Any] {
        let v = ["week", "month"].contains(view.lowercased()) ? view.lowercased() : "day"
        var path = "https://calendar.google.com/calendar/r/\(v)"
        if let d = day(date) {
            let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
            path += "/\(c.year!)/\(c.month!)/\(c.day!)"
        }
        NSWorkspace.shared.open(URL(string: path)!)
        return ["ok": true, "shown": "\(v) \(date.isEmpty ? "today" : date)",
                "note": "Shown on screen. Jarvis cannot read the events aloud."]
    }

    static func calendarDraft(title: String, start: String, minutes: Int, details: String, location: String,
                              guests: String) -> [String: Any] {
        guard !title.isEmpty else { return ["error": "No title given."] }
        let utc = DateFormatter(); utc.timeZone = TimeZone(identifier: "UTC"); utc.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let dates: String
        if let s = localTime(start) {
            let e = s.addingTimeInterval(TimeInterval(max(5, minutes) * 60))
            dates = "\(utc.string(from: s))/\(utc.string(from: e))"
        } else if let d = day(start) {
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd"
            dates = "\(f.string(from: d))/\(f.string(from: d.addingTimeInterval(86_400)))"
        } else {
            return ["error": "Start must be YYYY-MM-DDTHH:MM or YYYY-MM-DD."]
        }
        var c = URLComponents(string: "https://calendar.google.com/calendar/render")!
        var q = [URLQueryItem(name: "action", value: "TEMPLATE"), URLQueryItem(name: "text", value: title),
                 URLQueryItem(name: "dates", value: dates)]
        if !details.isEmpty { q.append(URLQueryItem(name: "details", value: details)) }
        if !location.isEmpty { q.append(URLQueryItem(name: "location", value: location)) }
        if !guests.isEmpty { q.append(URLQueryItem(name: "add", value: guests.replacingOccurrences(of: " ", with: ""))) }
        c.queryItems = q
        NSWorkspace.shared.open(c.url!)
        return ["ok": true, "drafted": title, "note": "The event is open in the browser, not saved. The user presses Save."]
    }

    static func gmailDraft(to: String, subject: String, body: String, cc: String) -> [String: Any] {
        guard !subject.isEmpty || !body.isEmpty else { return ["error": "Nothing to write."] }
        var c = URLComponents(string: "https://mail.google.com/mail/")!
        var q = [URLQueryItem(name: "view", value: "cm"), URLQueryItem(name: "fs", value: "1")]
        if !to.isEmpty { q.append(URLQueryItem(name: "to", value: to.replacingOccurrences(of: " ", with: ""))) }
        if !cc.isEmpty { q.append(URLQueryItem(name: "cc", value: cc.replacingOccurrences(of: " ", with: ""))) }
        q.append(URLQueryItem(name: "su", value: subject))
        q.append(URLQueryItem(name: "body", value: body))
        c.queryItems = q
        NSWorkspace.shared.open(c.url!)
        return ["ok": true, "drafted": subject,
                "note": "The email is open in Gmail, not sent. The user reviews it and presses Send." + (to.isEmpty ? " Add the recipient there." : "")]
    }

    static func gmailSearch(_ query: String) -> [String: Any] {
        guard !query.isEmpty else { return ["error": "No search words given."] }
        let enc = query.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/#?"))) ?? query
        NSWorkspace.shared.open(URL(string: "https://mail.google.com/mail/u/0/#search/\(enc)")!)
        return ["ok": true, "searched": query]
    }

    private static func localTime(_ s: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current
        for fmt in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    private static func day(_ s: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current; f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(s.prefix(10)))
    }

    // MARK: Yes before changes

    /// The one change waiting for a yes.
    private(set) static var pending: (id: String, plan: JarvisPlan, at: Date)?

    private static func ask(_ r: Result<JarvisPlan, JarvisError>) -> [String: Any] {
        switch r {
        case .failure(let e): return ["error": e.text]
        case .success(let plan):
            let id = String(UUID().uuidString.prefix(6)).lowercased()
            pending = (id, plan, Date())
            JarvisSession.shared.showAsk(plan.question)
            return ["needs_yes": true, "confirm_id": id, "question": plan.question,
                    "note": "Nothing has happened yet. Ask the user this question in a few words and wait for their answer."]
        }
    }

    private static func confirm(_ id: String) async -> [String: Any] {
        guard let p = pending, p.id == id else { return ["error": "No change is waiting with that id."] }
        // The model may not decide on its own: the user's own words since the question must be a yes.
        var yes = JarvisSession.shared.saidYes(since: p.at)
        if yes == nil { try? await Task.sleep(for: .milliseconds(800)); yes = JarvisSession.shared.saidYes(since: p.at) }
        guard yes == true else {
            return ["error": yes == false ? "The user said no. Call cancel_action." : "The user has not said yes yet. Ask them and wait."]
        }
        return await runPending()
    }

    /// The panel's Yes button, or a confirmed spoken yes.
    static func runPending() async -> [String: Any] {
        guard let p = pending else { return ["error": "Nothing is waiting."] }
        pending = nil
        JarvisSession.shared.showAsk(nil)
        JarvisLog.write("tool", "confirmed: \(p.plan.question)")
        return await p.plan.perform()
    }

    static func cancel() -> [String: Any] {
        if let p = pending { JarvisLog.write("tool", "cancelled: \(p.plan.question)") }
        pending = nil
        JarvisSession.shared.showAsk(nil)
        return ["ok": true, "cancelled": true]
    }

    // MARK: Helpers

    nonisolated private static func firstVideoID(_ url: URL) async -> String? {
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpShouldHandleCookies = false
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                     forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await URLSession(configuration: .ephemeral).data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let html = String(decoding: data, as: UTF8.self)
            let marker = "\"videoId\":\""
            guard let r = html.range(of: marker) else {
                JarvisLog.write("tool", "youtube: no video id (status \(status), \(data.count) bytes, final \(resp.url?.host ?? "?"))")
                return nil
            }
            let id = String(html[r.upperBound...].prefix(11))
            guard id.count == 11, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
                JarvisLog.write("tool", "youtube: odd video id \(id)")
                return nil
            }
            return id
        } catch {
            JarvisLog.write("tool", "youtube: request failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Finds an installed app by spoken name: exact, then common short names, then the closest contains-match.
    static func findApp(_ spoken: String) -> URL? {
        let aliases = ["vs code": "Visual Studio Code", "vscode": "Visual Studio Code", "code": "Visual Studio Code",
                       "chrome": "Google Chrome", "teams": "Microsoft Teams", "outlook": "Microsoft Outlook",
                       "word": "Microsoft Word", "excel": "Microsoft Excel", "settings": "System Settings",
                       "whatsapp": "WhatsApp", "devdash": "DevDash", "terminal": "Terminal", "iterm": "iTerm"]
        let want = spoken.lowercased().replacingOccurrences(of: ".app", with: "")
        let target = (aliases[want] ?? spoken).lowercased()
        let fm = FileManager.default
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                    NSHomeDirectory() + "/Applications"]
        var apps: [URL] = []
        for d in dirs {
            for name in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where name.hasSuffix(".app") {
                apps.append(URL(fileURLWithPath: d).appendingPathComponent(name))
            }
        }
        func base(_ u: URL) -> String { u.deletingPathExtension().lastPathComponent.lowercased() }
        if let exact = apps.first(where: { base($0) == target }) { return exact }
        return apps.filter { base($0).contains(target) || target.contains(base($0)) }
            .min { base($0).count < base($1).count }
    }

    private static func fn(_ name: String, _ description: String, _ props: [String: (String, String)],
                           required: [String] = []) -> [String: any Sendable] {
        var properties: [String: any Sendable] = [:]
        for (k, v) in props { properties[k] = ["type": v.0, "description": v.1] as [String: any Sendable] }
        var params: [String: any Sendable] = ["type": "OBJECT", "properties": properties]
        if !required.isEmpty { params["required"] = required }
        return ["name": name, "description": description, "parameters": params]
    }
}
