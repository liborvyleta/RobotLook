import Foundation

/// Reads the YAML that robot templates keep their numbers in: nested lists and dictionaries, no long texts.
struct YAML {
    private struct Line { var indent: Int, text: String }
    private var lines: [Line] = []
    private var at = 0
    private var anchors: [String: Value] = [:]

    static func value(of text: String) throws -> Value {
        var yaml = YAML()
        for line in text.components(separatedBy: .newlines) {
            let content = withoutComment(line)
            let trimmed = content.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("%") || trimmed == "---" { continue }
            if trimmed == "..." { break }
            // A list or dictionary in brackets can go on over several lines.
            if let last = yaml.lines.last, isOpen(last.text) { yaml.lines[yaml.lines.count - 1].text += " " + trimmed; continue }
            yaml.lines.append(Line(indent: content.prefix { $0 == " " }.count, text: trimmed))
        }
        guard let first = yaml.lines.first else { return .none }
        let value = try yaml.block(first.indent, 0)
        guard yaml.at == yaml.lines.count else { throw ExpressionError("can’t read “\(yaml.lines[yaml.at].text)”") }
        return value
    }

    private static func withoutComment(_ line: String) -> String {
        var quote: Character?, last: Character = " "
        for index in line.indices {
            let c = line[index]
            if let open = quote { if c == open { quote = nil } }
            else if (c == "'" || c == "\""), " [{,:-".contains(last) { quote = c }
            else if c == "#", last.isWhitespace { return String(line[..<index]) }
            last = c
        }
        return line
    }

    private static func isOpen(_ text: String) -> Bool {
        var depth = 0, quote: Character?
        for c in text {
            if let open = quote { if c == open { quote = nil } }
            else if c == "'" || c == "\"" { quote = c }
            else if c == "[" || c == "{" { depth += 1 } else if c == "]" || c == "}" { depth -= 1 }
        }
        return depth > 0
    }

    private mutating func block(_ indent: Int, _ depth: Int) throws -> Value {
        guard depth < 60 else { throw ExpressionError("the lists are nested too deep") }
        let first = lines[at].text
        if first == "-" || first.hasPrefix("- ") {
            var items: [Value] = []
            while at < lines.count, lines[at].indent == indent, lines[at].text == "-" || lines[at].text.hasPrefix("- ") {
                let line = lines[at].text, rest = line.dropFirst().drop { $0 == " " }
                if rest.isEmpty { at += 1; items.append(try nested(under: indent, depth)); continue }
                // "- name: x" starts a dictionary whose other lines are indented as far as "name".
                lines[at] = Line(indent: indent + line.count - rest.count, text: String(rest))
                items.append(try block(lines[at].indent, depth + 1))
            }
            return .list(items)
        }
        guard Self.pair(first) != nil else { at += 1; return try scalar(first) }
        var pairs: [(key: Value, value: Value)] = [], merged: [(key: Value, value: Value)] = []
        while at < lines.count, lines[at].indent == indent, let (key, text) = Self.pair(lines[at].text) {
            at += 1
            var rest = text, anchor: String?
            if let match = rest.prefixMatch(of: #/&(\S+)\s*/#) { anchor = String(match.1); rest = String(rest[match.range.upperBound...]) }
            let value = rest.isEmpty ? try nested(under: indent, depth, listsToo: true) : try scalar(rest)
            if let anchor { anchors[anchor] = value }
            if key == "<<", case .dict(let more) = value { merged += more } else { pairs.append((try scalar(key), value)) }
        }
        return .dict(merged + pairs)
    }

    /// What belongs to the line before: everything indented more. A list may also start right below its name.
    private mutating func nested(under indent: Int, _ depth: Int, listsToo: Bool = false) throws -> Value {
        guard at < lines.count else { return .none }
        let line = lines[at], isList = line.text == "-" || line.text.hasPrefix("- ")
        return line.indent > indent || listsToo && isList && line.indent == indent ? try block(line.indent, depth + 1) : .none
    }

    /// "key: value" in two parts, unless the colon belongs to a text or a list in brackets.
    private static func pair(_ text: String) -> (String, String)? {
        guard let match = text.prefixMatch(of: #/("[^"]*"|'[^']*'|[^\s\[\]{},"'#&*!|>%@`][^\[\]{}"]*?)\s*:(?:\s+(.*)|$)/#) else { return nil }
        return (String(match.1), match.2.map(String.init) ?? "")
    }

    private func scalar(_ text: String) throws -> Value {
        var rest = Substring(text)
        let value = try flow(&rest, inside: false)
        guard rest.allSatisfy(\.isWhitespace) else { throw ExpressionError("can’t read “\(text)”") }
        return value
    }

    /// Lengths and angles can name their unit: `!degrees 90`.
    private static let units: [String: Double] = [
        "radians": 1, "degrees": .pi / 180, "meters": 1, "millimeters": 0.001, "foot": 0.3048, "inches": 0.0254,
    ]

    private func flow(_ rest: inout Substring, inside: Bool) throws -> Value {
        rest = rest.drop(while: \.isWhitespace)
        guard let first = rest.first else { return .none }
        switch first {
        case "[", "{":
            rest.removeFirst()
            var items: [Value] = [], pairs: [(key: Value, value: Value)] = []
            let end: Character = first == "[" ? "]" : "}"
            while true {
                rest = rest.drop { $0.isWhitespace || $0 == "," }
                guard let next = rest.first else { throw ExpressionError("a bracket isn’t closed") }
                if next == end { rest.removeFirst(); break }
                if next == "]" || next == "}" { throw ExpressionError("the brackets don’t match") }
                let value = try flow(&rest, inside: true)
                rest = rest.drop(while: \.isWhitespace)
                if first == "[" { items.append(value); continue }
                guard rest.first == ":" else { throw ExpressionError("a colon is missing") }
                rest.removeFirst()
                pairs.append((value, try flow(&rest, inside: true)))
            }
            return first == "[" ? .list(items) : .dict(pairs)
        case "'", "\"":
            rest.removeFirst()
            guard let end = rest.firstIndex(of: first) else { throw ExpressionError("a text has no closing quote") }
            defer { rest = rest[rest.index(after: end)...] }
            return .text(String(rest[..<end]))
        case "*":
            let name = rest.dropFirst().prefix { !$0.isWhitespace && !",]}".contains($0) }
            rest = rest[name.endIndex...]
            guard let value = anchors[String(name)] else { throw ExpressionError("nothing is called “\(name)”") }
            return value
        case "!":
            let name = rest.drop { $0 == "!" }.prefix { !$0.isWhitespace }
            rest = rest[name.endIndex...]
            guard let unit = Self.units[String(name)] else { return try flow(&rest, inside: inside) }
            let text = plain(&rest, inside).trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
            return .float(try Expression(text).value(.init(get: { _ in nil }, call: { _, _ in nil })).number() * unit)
        default:
            let text = plain(&rest, inside)
            switch text {
            case "~", "null", "Null", "NULL": return .none
            case "true", "True", "TRUE", "yes", "Yes", "on", "On": return .bool(true)
            case "false", "False", "FALSE", "no", "No", "off", "Off": return .bool(false)
            default: break
            }
            if let whole = Int(text) { return .int(whole) }
            guard text.first.map({ $0.isNumber || "+-.".contains($0) }) == true, let number = Value.number(in: text) else { return .text(text) }
            return .float(number)
        }
    }

    private func plain(_ rest: inout Substring, _ inside: Bool) -> String {
        let text = inside ? rest.prefix { !",]}:".contains($0) } : rest
        rest = rest[text.endIndex...]
        return text.trimmingCharacters(in: .whitespaces)
    }
}
