//
//  MediaKeys.swift
//  DevDash
//
//  Presses the keyboard's media keys (play/pause, next, previous) for Jarvis. macOS sends them to whatever is
//  playing: a video in the browser, Spotify, Music. Posting key events needs Accessibility permission.
//

import AppKit

enum MediaKeys {
    // NX_KEYTYPE_PLAY, NX_KEYTYPE_NEXT, NX_KEYTYPE_PREVIOUS
    private static let codes: [String: Int32] = ["play_pause": 16, "play": 16, "pause": 16, "next": 17, "previous": 18]

    static func press(_ action: String) -> [String: any Sendable] {
        guard let code = codes[action.lowercased()] else { return ["error": "Unknown action \(action). Use play_pause, next or previous."] }
        guard AX.trusted else {
            JarvisLog.write("media", "no Accessibility permission")
            return ["error": "DevDash needs Accessibility permission to press media keys. Tell the user: System Settings → Privacy & Security → Accessibility, turn DevDash on (remove and add it again if it is already on)."]
        }
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = Int((code << 16) | ((down ? 0xa : 0xb) << 8))
            let e = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            e?.cgEvent?.post(tap: .cghidEventTap)
        }
        JarvisLog.write("media", "pressed \(action)")
        return ["ok": true, "pressed": action]
    }
}
