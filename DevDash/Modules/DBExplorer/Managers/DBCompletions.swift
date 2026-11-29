//
//  DBCompletions.swift
//  DevDash
//
//  Context-aware autocomplete: looks at the statement around the cursor and offers only what fits there
//  (columns after SET / WHERE / alias., tables after FROM / JOIN, databases after USE, …).
//

import Foundation

struct SQLSuggestion: Hashable, Identifiable {
    enum Kind { case column, table, view, procedure, function, keyword, database, schema }
    let text: String
    let kind: Kind
    var detail = ""
    var id: String { "\(kind)|\(text)" }
}

/// What the cursor's position asks for.
struct SQLCompletionResult {
    /// The typed word the chosen suggestion replaces.
    let range: NSRange
    let items: [SQLSuggestion]
    /// Fewest letters before the popup opens by itself (⌃Space ignores it).
    let minLength: Int
}

/// The schema facts autocomplete needs, for one database.
struct SQLCompletionSchema {
    var dialect: SQLDialect
    var databases: [String] = []
    var objects: [DBObject] = []
    var columns: [String: [DBColumnInfo]] = [:]     // by DBManager.key(schema:name:)
    var procedures: [DBObject] = []

    func columns(of object: DBObject) -> [DBColumnInfo] {
        columns[DBManager.key(schema: object.schema, name: object.name)] ?? []
    }
}

enum DBCompletions {
    private enum Context { case columnsOf(DBObject), schemaObjects(String), tables, databases, procedures, expression, statementStart, afterName, none }

    static func complete(text: String, cursor: Int, schema: SQLCompletionSchema) -> SQLCompletionResult {
        let ns = text as NSString
        let cursor = min(max(0, cursor), ns.length)

        // The word being typed.
        var start = cursor
        while start > 0, isWordChar(ns.character(at: start - 1)) { start -= 1 }
        let prefix = ns.substring(with: NSRange(location: start, length: cursor - start))
        let range = NSRange(location: start, length: cursor - start)

        // The statement around the cursor.
        let (stmtStart, stmtEnd) = statementBounds(ns, at: start)
        let statement = ns.substring(with: NSRange(location: stmtStart, length: stmtEnd - stmtStart))
        let before = ns.substring(with: NSRange(location: stmtStart, length: start - stmtStart))
        let referenced = tablesInQuery(statement)
        let statementTables = Array(Set(referenced.values)).sorted().compactMap { find($0, in: schema.objects) }

        let context = self.context(before: before, referenced: referenced, schema: schema)
        let d = schema.dialect
        let upper = prefix.first?.isUppercase == true
        func keywords(_ words: [String]) -> [SQLSuggestion] {
            words.map { SQLSuggestion(text: upper ? $0.uppercased() : $0, kind: .keyword) }
        }
        func columnItems(_ objects: [DBObject]) -> [SQLSuggestion] {
            objects.flatMap { o in
                schema.columns(of: o).map { SQLSuggestion(text: $0.name, kind: .column, detail: $0.type + ($0.nullable ? ", null" : "")) }
            }
        }
        let tableItems = schema.objects.map { SQLSuggestion(text: $0.name, kind: $0.isView ? .view : .table, detail: $0.schema) }

        var items: [SQLSuggestion]
        var minLength = 1
        switch context {
        case .columnsOf(let object):
            items = columnItems([object]); minLength = 0
        case .schemaObjects(let s):
            items = tableItems.filter { $0.detail.lowercased() == s.lowercased() }; minLength = 0
        case .tables:
            let schemas = Set(schema.objects.map(\.schema)).sorted().map { SQLSuggestion(text: $0, kind: .schema) }
            items = tableItems + schemas + schema.databases.map { SQLSuggestion(text: $0, kind: .database) }
        case .databases:
            items = schema.databases.map { SQLSuggestion(text: $0, kind: .database) }
        case .procedures:
            items = schema.procedures.map { SQLSuggestion(text: $0.name, kind: .procedure, detail: $0.schema) }
        case .expression:
            items = columnItems(statementTables)
                + d.functions.map { SQLSuggestion(text: upper ? $0.uppercased() : $0, kind: .function) }
                + keywords(d.clauseKeywords)
        case .statementStart:
            items = keywords(d.statementKeywords); minLength = 2
        case .afterName:
            items = keywords(d.clauseKeywords); minLength = 2
        case .none:
            items = []
        }
        return SQLCompletionResult(range: range, items: rank(items, prefix: prefix), minLength: minLength)
    }

    /// Case-insensitive and forgiving. Best first: starts with what you typed, contains it, has its letters
    /// in order (`aam` → AccountAppMap), then close misspellings (`acount` → Accounts). List order breaks ties.
    private static func rank(_ items: [SQLSuggestion], prefix: String) -> [SQLSuggestion] {
        let p = prefix.lowercased()
        var seen = Set<String>()
        let unique = items.filter { seen.insert($0.text.lowercased()).inserted && $0.text.lowercased() != p }
        guard !p.isEmpty else { return Array(unique.prefix(80)) }
        let scored = unique.enumerated().compactMap { i, item -> (Int, Int, SQLSuggestion)? in
            matchScore(item.text.lowercased(), p).map { ($0, i, item) }
        }
        return scored.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.prefix(80).map(\.2)
    }

    /// 0 prefix, 1 contains, 2 letters in order, 3 one or two typos; nil = no match.
    static func matchScore(_ candidate: String, _ p: String) -> Int? {
        if candidate.hasPrefix(p) { return 0 }
        if candidate.contains(p) { return 1 }
        if p.count >= 2, isSubsequence(p, of: candidate) { return 2 }
        if p.count >= 3 {
            let allowed = p.count >= 6 ? 2 : 1
            let head = String(candidate.prefix(p.count))
            if editDistance(p, head) <= allowed || editDistance(p, String(candidate.prefix(p.count + 1))) <= allowed { return 3 }
        }
        return nil
    }

    private static func isSubsequence(_ p: String, of s: String) -> Bool {
        var it = s.makeIterator()
        return p.allSatisfy { c in
            while let x = it.next() { if x == c { return true } }
            return false
        }
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var prev = row[0]
            row[0] = i
            for j in stride(from: 1, through: b.count, by: 1) {
                let cur = row[j]
                row[j] = a[i - 1] == b[j - 1] ? prev : min(prev, row[j], row[j - 1]) + 1
                prev = cur
            }
        }
        return a.isEmpty ? b.count : row[b.count]
    }

    private static func context(before: String, referenced: [String: String], schema: SQLCompletionSchema) -> Context {
        // `x.` right before the word.
        if before.hasSuffix(".") {
            let q = String(before.dropLast()).reversed().prefix { $0.isLetter || $0.isNumber || "_[]$#@".contains($0) }
            let qualifier = String(q.reversed()).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            if let table = referenced[qualifier.lowercased()], let o = find(table, in: schema.objects) { return .columnsOf(o) }
            if let o = find(qualifier, in: schema.objects) { return .columnsOf(o) }
            if schema.objects.contains(where: { $0.schema.lowercased() == qualifier.lowercased() }) { return .schemaObjects(qualifier) }
            return .none
        }
        let trimmed = before.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return .statementStart }
        if ",(=<>+-*/%".contains(last) { return .expression }
        if last == "'" { return .none }

        let words = trimmed.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber || "_@#$[].".contains($0)) })
        let word = words.last.map(String.init) ?? ""
        switch word {
        case "from", "join", "update", "into", "table", "apply": return .tables
        case "use": return .databases
        case "exec", "execute": return .procedures
        case "select", "where", "and", "or", "on", "set", "by", "having", "when", "then", "else", "case", "not",
             "distinct", "in", "between", "like", "is", "return", "if", "while", "values", "print": return .expression
        case "as", "top", "declare", "go": return .none
        default: return .afterName
        }
    }

    /// The statement holding `location`: bounded by `;`, a blank line or a GO line.
    private static func statementBounds(_ ns: NSString, at location: Int) -> (Int, Int) {
        let separators = try! NSRegularExpression(pattern: #";|\n[ \t]*\n|(?im)^[ \t]*go[ \t]*$"#)
        var start = 0, end = ns.length
        for m in separators.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)) {
            if NSMaxRange(m.range) <= location { start = NSMaxRange(m.range) }
            else if m.range.location >= location { end = m.range.location; break }
        }
        return (start, max(start, end))
    }

    private static func isWordChar(_ c: unichar) -> Bool {
        guard let s = Unicode.Scalar(c) else { return false }
        return CharacterSet.alphanumerics.contains(s) || s == "_" || s == "@" || s == "#" || s == "$"
    }

    /// `alias or table name (lowercased) → table reference` for every FROM / JOIN / UPDATE / INTO in the text.
    static func tablesInQuery(_ sql: String) -> [String: String] {
        let ident = #"(?:\[[^\]]+\]|[A-Za-z_#][\w$#@]*)"#
        let pattern = #"(?i)\b(?:from|join|update|into|apply)\s+("# + ident + #"(?:\."# + ident + #"){0,2})(?:\s+(?:as\s+)?("# + ident + #"))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        let notAlias: Set<String> = ["where", "on", "join", "inner", "left", "right", "full", "cross", "outer", "group",
                                     "order", "set", "with", "union", "having", "values", "select", "as", "pivot", "apply", "output"]
        let ns = sql as NSString
        var map: [String: String] = [:]
        for m in regex.matches(in: sql, range: NSRange(location: 0, length: ns.length)) {
            let table = ns.substring(with: m.range(at: 1))
            let last = table.split(separator: ".").last.map(String.init)?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) ?? table
            map[last.lowercased()] = table
            if m.range(at: 2).location != NSNotFound {
                let alias = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                if !notAlias.contains(alias.lowercased()) { map[alias.lowercased()] = table }
            }
        }
        return map
    }

    /// Finds `dbo.Users`, `[dbo].[Users]` or `Users` among the database's objects.
    static func find(_ reference: String, in objects: [DBObject]) -> DBObject? {
        let parts = reference.split(separator: ".").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased() }
        guard let name = parts.last else { return nil }
        let schema = parts.count >= 2 ? parts[parts.count - 2] : nil
        return objects.first { $0.name.lowercased() == name && (schema == nil || $0.schema.lowercased() == schema) }
    }
}
