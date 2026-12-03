//
//  JarvisMediaViews.swift
//  DevDash
//
//  Two stage windows:
//  - Now Playing: the Music app's current track, artwork, progress and play/pause/next, in the HUD style.
//  - Drawing: an SVG that Gemini wrote (a diagram, a sketch). It is cleaned first (no scripts, no links, no outside
//    files) and shown in a web view with JavaScript off and no base URL, so it cannot load anything.
//

import SwiftUI
import WebKit

// MARK: - Now Playing

struct JarvisNowPlayingView: View {
    @ObservedObject private var music = JarvisMusic.shared

    var body: some View {
        let blue = CyberFrame.blue
        if let t = music.track {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ZStack {
                        if let art = music.artwork {
                            Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                        } else {
                            Image(systemName: "music.note").font(.system(size: 26)).foregroundColor(blue)
                        }
                    }
                    .frame(width: 62, height: 62).clipped()
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(blue.opacity(0.6), lineWidth: 1))
                    .shadow(color: blue.opacity(0.4), radius: 4)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.name).font(.system(size: 14, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                        Text([t.artist, t.album].filter { !$0.isEmpty }.joined(separator: " — "))
                            .font(.system(size: 11, design: .monospaced)).foregroundColor(blue.opacity(0.85)).lineLimit(1)
                        Text(t.playing ? "PLAYING · VOL \(t.volume)" : "PAUSED · VOL \(t.volume)")
                            .font(.system(size: 9, design: .monospaced)).tracking(2).foregroundColor(.white.opacity(0.45))
                    }
                }
                VStack(spacing: 3) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(blue.opacity(0.12))
                            Rectangle().fill(blue).frame(width: t.duration > 0 ? g.size.width * t.position / t.duration : 0)
                                .shadow(color: blue, radius: 3)
                        }
                    }
                    .frame(height: 3)
                    HStack {
                        Text(Self.time(t.position)); Spacer(); Text(Self.time(t.duration))
                    }
                    .font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.5))
                }
                HStack(spacing: 22) {
                    Spacer()
                    control("backward.fill") { _ = music.control("previous", value: nil) }
                    control(t.playing ? "pause.fill" : "play.fill", big: true) { _ = music.control("toggle", value: nil) }
                    control("forward.fill") { _ = music.control("next", value: nil) }
                    Spacer()
                }
            }
        } else {
            Text("Nothing is playing in Music.").font(.system(size: 13, design: .monospaced)).foregroundColor(.white.opacity(0.6))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func control(_ icon: String, big: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: big ? 18 : 13, weight: .semibold))
                .foregroundColor(CyberFrame.blue)
                .frame(width: big ? 40 : 30, height: big ? 40 : 30)
                .background(Circle().stroke(CyberFrame.blue.opacity(0.5), lineWidth: 1))
                .shadow(color: CyberFrame.blue.opacity(0.5), radius: 3)
        }
        .buttonStyle(.plain).pointerStyle(.link)
    }

    static func time(_ s: Double) -> String {
        let s = Int(max(0, s)); return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Drawing

enum JarvisSVG {
    /// Keeps only the <svg>…</svg> element and removes anything that could run code or load something:
    /// scripts, foreignObject, images, event handlers, outside links and url(...) other than #ids.
    nonisolated static func clean(_ raw: String) -> String? {
        guard let a = raw.range(of: "<svg", options: .caseInsensitive),
              let b = raw.range(of: "</svg>", options: [.caseInsensitive, .backwards]), a.lowerBound < b.upperBound else { return nil }
        var s = String(raw[a.lowerBound..<b.upperBound])
        let patterns = [
            #"(?is)<script\b.*?</script\s*>"#, #"(?is)<script\b[^>]*/>"#,
            #"(?is)<foreignObject\b.*?</foreignObject\s*>"#,
            #"(?is)<image\b[^>]*>"#, #"(?is)<use\b[^>]*href\s*=\s*["'](?!#)[^"']*["'][^>]*>"#,
            #"(?i)\son[a-z]+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#,
            #"(?i)\s(xlink:)?href\s*=\s*("(?!#)[^"]*"|'(?!#)[^']*')"#,
            #"(?i)url\(\s*(?!['"]?#)[^)]*\)"#,
            #"(?i)@import[^;]*;"#,
        ]
        for p in patterns { s = s.replacingOccurrences(of: p, with: "", options: .regularExpression) }
        return s
    }

    nonisolated static func page(_ svg: String) -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <style>
        html,body{margin:0;padding:0;background:transparent;height:100%;overflow:hidden}
        svg{width:100%;height:100%;display:block}
        svg text{fill:#DDF5FF;font-family:Menlo,monospace}
        </style></head><body>\(svg)</body></html>
        """
    }
}

struct JarvisDrawingView: NSViewRepresentable {
    let svg: String

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        web.loadHTMLString(JarvisSVG.page(svg), baseURL: nil)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {}
}

// MARK: - Web page

/// A web page inside a stage window. http(s) only, no cookies or storage kept (non-persistent), links open in the
/// same small view. For signing in or anything serious, the user opens it in the browser.
struct JarvisWebView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.pageZoom = 0.8
        if ["http", "https"].contains(url.scheme?.lowercased() ?? "") { web.load(URLRequest(url: url)) }
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {}
}
