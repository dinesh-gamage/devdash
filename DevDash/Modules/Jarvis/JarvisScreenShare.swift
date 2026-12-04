//
//  JarvisScreenShare.swift
//  DevDash
//
//  Is the screen being shared right now? Health reminders wait while it is.
//  - macOS Screen Sharing / remote management: the session says so.
//  - Calls (Zoom, Teams, Meet, Slack, Webex…): they put a "sharing" bar or border window on screen while
//    sharing. Window names of other apps are only readable with Screen Recording permission, so this part
//    works when DevDash has it.
//  The reminder windows are also hidden from every screen capture, so viewers never see one either way.
//

import AppKit
import CoreGraphics

enum JarvisScreenShare {
    /// Apps that share screens in calls.
    private static let callApps = ["zoom.us", "Microsoft Teams", "Slack", "Webex", "Cisco Webex Meetings", "Google Chrome",
                                   "Arc", "Safari", "Firefox", "Brave Browser", "Microsoft Edge", "FaceTime", "Discord", "Around",
                                   "Tuple", "Pop", "Loom"]
    /// Words in the windows they show while sharing.
    private static let marks = ["is sharing your screen", "sharing your screen", "you are sharing", "you're sharing",
                                "share toolbar", "sharing toolbar", "screen sharing", "stop sharing", "stop share",
                                "presenting", "zoom share"]

    static var isSharing: Bool {
        if let d = CGSessionCopyCurrentDictionary() as? [String: Any], (d["CGSSessionScreenIsShared"] as? Bool) == true {
            return true
        }
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        for w in windows {
            guard let owner = w[kCGWindowOwnerName as String] as? String, callApps.contains(owner),
                  let name = (w[kCGWindowName as String] as? String)?.lowercased(), !name.isEmpty else { continue }
            if marks.contains(where: { name.contains($0) }) { return true }
        }
        return false
    }
}
