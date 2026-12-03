//
//  Redactor.swift
//  DevDash
//
//  Screens text before it leaves the Mac (to Gemini). Keys, tokens, passwords, private keys and credentials
//  inside URLs are replaced with "[removed]". Used on Claude Code text Jarvis reads.
//

import Foundation

nonisolated enum Redactor {
    static let mark = "[removed]"

    private static let patterns: [String] = [
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#,   // PEM private keys
        #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#,                                                 // AWS access key id
        #"\bsk-(?:ant-|proj-)?[A-Za-z0-9_\-]{20,}"#,                                       // OpenAI / Anthropic
        #"\b(?:ghp|gho|ghs|ghu|ghr)_[A-Za-z0-9]{30,}\b"#, #"\bgithub_pat_[A-Za-z0-9_]{40,}\b"#, // GitHub
        #"\bxox[abprs]-[A-Za-z0-9\-]{10,}"#,                                               // Slack
        #"\bAIza[0-9A-Za-z_\-]{35}\b"#,                                                    // Google API key
        #"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}"#,               // JWT
        #"(?i)\bbearer\s+[A-Za-z0-9._~+/\-]{16,}=*"#,                                      // Bearer tokens
        #"(?<=://)[^\s/:@]+:[^\s/@]+(?=@)"#,                                               // user:password@ in URLs
    ]
    // A pattern that doesn't compile must fail loudly, never be skipped (tests run every pattern).
    private static let regexes = patterns.map { try! NSRegularExpression(pattern: $0) }

    /// "password is X", "api key: X", "secret = X": keeps the label, removes the value.
    private static let labelled = try! NSRegularExpression(pattern:
        #"(?i)(\b(?:password|passwd|pwd|passcode|secret|token|api[ _\-]?key|access[ _\-]?key|private[ _\-]?key|client[ _\-]?secret)\b(?:\s{1,3}is|\s{0,3}[:=])\s{0,3})[^\s,;]+"#)

    /// Long random-looking strings (32+ chars mixing upper, lower and digits) are treated as secrets too.
    private static let blob = try! NSRegularExpression(pattern: #"[A-Za-z0-9+/_\-]{32,}={0,2}"#)

    static func clean(_ text: String) -> (text: String, removed: Int) {
        var s = text, removed = 0
        for re in regexes {
            let n = re.numberOfMatches(in: s, range: NSRange(s.startIndex..., in: s))
            guard n > 0 else { continue }
            removed += n
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: mark)
        }
        let n = labelled.numberOfMatches(in: s, range: NSRange(s.startIndex..., in: s))
        if n > 0 {
            removed += n
            s = labelled.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1\(mark)")
        }
        for m in blob.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let r = Range(m.range, in: s) else { continue }
            let w = s[r]
            if w.contains(where: \.isUppercase), w.contains(where: \.isLowercase), w.contains(where: \.isNumber) {
                s.replaceSubrange(r, with: mark); removed += 1
            }
        }
        return (s, removed)
    }
}
