import Foundation

/// What an expression in a robot template can give, with Python's rules.
indirect enum Value {
    case none
    case bool(Bool)
    case int(Int)
    case float(Double)
    case text(String)
    case list([Value])
    case dict([(key: Value, value: Value)])
    /// A function or a group of them, by its Python name.
    case function(String)
    case scope(XacroScope)
}

struct ExpressionError: Error {
    let message: String
    let choice: Xacro.Choice?
    init(_ message: String, choice: Xacro.Choice? = nil) { self.message = message; self.choice = choice }
}

/// Reads and works out the part of Python that robot templates use: `${pi/2 if side == 'left' else 0}`.
/// It can't reach anything outside, so a file from the internet can do no harm.
struct Expression {
    /// Where names and functions that belong to the template come from.
    struct Names {
        var get: (String) throws -> Value?
        var call: (String, [Value]) throws -> Value?
    }
    private typealias Node = (Names) throws -> Value

    private let root: Node

    init(_ text: String) throws {
        var parser = Parser(tokens: try Expression.tokens(text))
        root = try parser.whole()
    }

    func value(_ names: Names) throws -> Value { try root(names) }

    // MARK: Tokens

    private enum Token: Equatable { case number(String), string(String), name(String), symbol(String), end }

    private static func tokens(_ text: String) throws -> [Token] {
        var rest = Substring(text), result: [Token] = []
        while let first = rest.first {
            if first.isWhitespace { rest.removeFirst(); continue }
            if let match = rest.prefixMatch(of: #/(\d+(\.\d*)?|\.\d+)([eE][-+]?\d+)?/#) {
                result.append(.number(String(match.0))); rest = rest[match.range.upperBound...]
            } else if let match = rest.prefixMatch(of: #/[^\W\d]\w*/#) {
                result.append(.name(String(match.0))); rest = rest[match.range.upperBound...]
            } else if first == "'" || first == "\"" {
                rest.removeFirst()
                var content = "", closed = false
                while let next = rest.popFirst() {
                    if next == first { closed = true; break }
                    if next == "\\", let escaped = rest.popFirst() { content.append(["n": "\n", "t": "\t"][escaped] ?? escaped) } else { content.append(next) }
                }
                guard closed else { throw ExpressionError("a text has no closing quote") }
                result.append(.string(content))
            } else if let match = rest.prefixMatch(of: #/\*\*|\/\/|==|!=|<=|>=|[-+*\/%<>()\[\]{},:.=]/#) {
                result.append(.symbol(String(match.0))); rest = rest[match.range.upperBound...]
            } else { throw ExpressionError("“\(first)” doesn’t belong here") }
        }
        return result + [.end]
    }

    // MARK: Grammar

    private struct Parser {
        let tokens: [Token]
        var at = 0

        init(tokens: [Token]) { self.tokens = tokens }

        var next: Token { tokens[at] }

        mutating func take(_ symbol: String) -> Bool {
            guard next == .symbol(symbol) else { return false }
            at += 1; return true
        }

        mutating func word(_ name: String) -> Bool {
            guard next == .name(name) else { return false }
            at += 1; return true
        }

        mutating func expect(_ symbol: String) throws {
            guard take(symbol) else { throw ExpressionError("“\(symbol)” is missing") }
        }

        mutating func whole() throws -> Node {
            let node = try list(until: .end)
            guard next == .end else { throw ExpressionError("something is left at the end") }
            return node
        }

        /// One value, or several with commas between them.
        mutating func list(until end: Token) throws -> Node {
            let first = try choice()
            guard next == .symbol(",") else { return first }
            var items = [first]
            while take(","), next != end { items.append(try choice()) }
            return { [items] names in .list(try items.map { try $0(names) }) }
        }

        mutating func choice() throws -> Node {
            let yes = try or()
            guard word("if") else { return yes }
            let condition = try or()
            guard word("else") else { throw ExpressionError("“else” is missing") }
            let no = try choice()
            return { try condition($0).isTrue ? yes($0) : no($0) }
        }

        mutating func or() throws -> Node {
            var left = try and()
            while word("or") {
                let a = left, b = try and()
                left = { let value = try a($0); return try value.isTrue ? value : b($0) }
            }
            return left
        }

        mutating func and() throws -> Node {
            var left = try not()
            while word("and") {
                let a = left, b = try not()
                left = { let value = try a($0); return try value.isTrue ? b($0) : value }
            }
            return left
        }

        mutating func not() throws -> Node {
            guard word("not") else { return try comparison() }
            let inner = try not()
            return { .bool(!(try inner($0).isTrue)) }
        }

        mutating func comparison() throws -> Node {
            let first = try sum()
            var rest: [(String, Node)] = []
            while let sign = comparisonSign() { rest.append((sign, try sum())) }
            guard !rest.isEmpty else { return first }
            return { [rest] names in
                var left = try first(names)
                for (sign, node) in rest {
                    let right = try node(names)
                    guard try left.compares(sign, right) else { return .bool(false) }
                    left = right
                }
                return .bool(true)
            }
        }

        mutating func comparisonSign() -> String? {
            if case .symbol(let sign) = next, ["==", "!=", "<", ">", "<=", ">="].contains(sign) { at += 1; return sign }
            if word("in") { return "in" }
            if word("is") { return word("not") ? "!=" : "==" }
            if next == .name("not"), tokens[at + 1] == .name("in") { at += 2; return "not in" }
            return nil
        }

        mutating func sum() throws -> Node { try chain(["+", "-"]) { try $0.product() } }
        mutating func product() throws -> Node { try chain(["*", "/", "//", "%"]) { try $0.sign() } }

        mutating func chain(_ signs: [String], _ part: (inout Parser) throws -> Node) throws -> Node {
            var left = try part(&self)
            while case .symbol(let sign) = next, signs.contains(sign) {
                at += 1
                let a = left, b = try part(&self)
                left = { try a($0).combined(sign, with: b($0)) }
            }
            return left
        }

        mutating func sign() throws -> Node {
            if take("+") { return try sign() }
            if take("-") { let inner = try sign(); return { try Value.int(0).combined("-", with: inner($0)) } }
            let base = try postfix()
            guard take("**") else { return base }
            let exponent = try sign()
            return { try base($0).combined("**", with: exponent($0)) }
        }

        mutating func postfix() throws -> Node {
            var node = try atom()
            while true {
                let target = node
                if take(".") {
                    guard case .name(let name) = next else { throw ExpressionError("a name is missing after the dot") }
                    at += 1
                    if take("(") {
                        let (arguments, _) = try arguments()
                        node = { names in
                            let object = try target(names), values = try arguments.map { try $0(names) }
                            if case .function(let group) = object { return try Expression.call("\(group).\(name)", values, names) }
                            return try object.method(name, values)
                        }
                    } else { node = { try target($0).member(name) } }
                } else if take("(") {
                    let (arguments, named) = try arguments()
                    node = { names in
                        guard case .function(let name) = try target(names) else { throw ExpressionError("only functions can be called") }
                        let values = try arguments.map { try $0(names) }
                        if name == "dict", !named.isEmpty { return .dict(try named.map { (.text($0.0), try $0.1(names)) }) }
                        return try Expression.call(name, values, names)
                    }
                } else if take("[") {
                    if take(":") {
                        let end = next == .symbol("]") ? nil : try choice()
                        try expect("]")
                        node = { try target($0).slice(nil, end?($0)) }
                    } else {
                        let start = try choice()
                        if take(":") {
                            let end = next == .symbol("]") ? nil : try choice()
                            try expect("]")
                            node = { try target($0).slice(start($0), end?($0)) }
                        } else {
                            try expect("]")
                            node = { try target($0).item(start($0)) }
                        }
                    }
                } else { return node }
            }
        }

        mutating func arguments() throws -> ([Node], [(String, Node)]) {
            var plain: [Node] = [], named: [(String, Node)] = []
            while !take(")") {
                if case .name(let name) = next, tokens[at + 1] == .symbol("=") {
                    at += 2
                    named.append((name, try choice()))
                } else {
                    let value = try choice()
                    plain.append(next == .name("for") ? try comprehension(value) : value)
                }
                if next != .symbol(")") { try expect(",") }
            }
            return (plain, named)
        }

        /// `x * 2 for x in values if x > 0`, after the part before `for`.
        mutating func comprehension(_ item: @escaping Node) throws -> Node {
            _ = word("for")
            var variables: [String] = []
            repeat {
                guard case .name(let name) = next else { throw ExpressionError("a name is missing after “for”") }
                at += 1
                variables.append(name)
            } while take(",")
            guard word("in") else { throw ExpressionError("“in” is missing") }
            let source = try or(), condition = word("if") ? try or() : nil
            return { [variables] names in
                var result: [Value] = []
                for element in try source(names).elements() {
                    let parts = variables.count == 1 ? [element] : try element.elements()
                    guard parts.count == variables.count else { throw ExpressionError("the number of values doesn’t match") }
                    let known = Dictionary(zip(variables, parts), uniquingKeysWith: { $1 })
                    let inner = Names(get: { try known[$0] ?? names.get($0) }, call: names.call)
                    if try condition?(inner).isTrue ?? true { result.append(try item(inner)) }
                }
                return .list(result)
            }
        }

        mutating func atom() throws -> Node {
            let token = next
            at += at < tokens.count - 1 ? 1 : 0
            switch token {
            case .number(let digits):
                let value: Value = Int(digits).map(Value.int) ?? .float(Double(digits.hasSuffix(".") ? digits + "0" : digits) ?? 0)
                return { _ in value }
            case .string(var text):
                while case .string(let more) = next { text += more; at += 1 }
                return { [text] _ in .text(text) }
            case .name(let name): return { try Expression.name(name, $0) }
            case .symbol("("):
                if take(")") { return { _ in .list([]) } }
                let inner = try list(until: .symbol(")"))
                try expect(")")
                return inner
            case .symbol("["):
                if take("]") { return { _ in .list([]) } }
                let first = try choice()
                if next == .name("for") {
                    let node = try comprehension(first)
                    try expect("]")
                    return node
                }
                var items = [first]
                while take(","), next != .symbol("]") { items.append(try choice()) }
                try expect("]")
                return { [items] names in .list(try items.map { try $0(names) }) }
            case .symbol("{"):
                var pairs: [(Node, Node)] = []
                while !take("}") {
                    let key = try choice()
                    try expect(":")
                    pairs.append((key, try choice()))
                    if next != .symbol("}") { try expect(",") }
                }
                return { [pairs] names in .dict(try pairs.map { (try $0.0(names), try $0.1(names)) }) }
            case .end: throw ExpressionError("a value is missing")
            case .symbol(let sign): throw ExpressionError("“\(sign)” doesn’t belong here")
            }
        }
    }

    // MARK: Names and functions

    private static let constants: [String: Value] = [
        "True": .bool(true), "False": .bool(false), "None": .none, "true": .bool(true), "false": .bool(false),
        "pi": .float(.pi), "e": .float(M_E), "tau": .float(2 * .pi), "inf": .float(.infinity), "nan": .float(.nan),
    ]

    private static func name(_ name: String, _ names: Names) throws -> Value {
        if let known = try names.get(name) ?? constants[name] { return known }
        if ["math", "xacro", "python"].contains(name) || functions.contains(name) || mathOne[name] != nil || mathTwo[name] != nil { return .function(name) }
        // Older templates call these without "xacro.".
        if ["load_yaml", "abs_filename", "dotify"].contains(name) { return .function("xacro." + name) }
        throw ExpressionError("nothing is called “\(name)”")
    }

    static func constant(_ name: String) -> Value? { constants[name] }

    private static let functions: Set = [
        "list", "dict", "tuple", "len", "str", "float", "int", "bool", "min", "max", "round", "sorted", "range", "abs", "all", "any",
        "sum", "zip", "enumerate", "map", "reversed",
    ]

    private static let mathOne: [String: (Double) -> Double] = [
        "sin": sin, "cos": cos, "tan": tan, "asin": asin, "acos": acos, "atan": atan, "sinh": sinh, "cosh": cosh, "tanh": tanh,
        "sqrt": sqrt, "exp": exp, "log": log, "log10": log10, "log2": log2, "fabs": abs,
        "radians": { $0 * .pi / 180 }, "degrees": { $0 * 180 / .pi },
    ]
    private static let mathTwo: [String: (Double, Double) -> Double] = ["atan2": atan2, "pow": pow, "hypot": hypot, "fmod": fmod, "copysign": copysign]

    private static func call(_ full: String, _ a: [Value], _ names: Names) throws -> Value {
        if let result = try names.call(full, a) { return result }
        let name = full.split(separator: ".").last.map(String.init) ?? full
        if let function = mathOne[name], a.count == 1 { return .float(function(try a[0].number())) }
        if let function = mathTwo[name], a.count == 2 { return .float(function(try a[0].number(), try a[1].number())) }
        // One list, or the values themselves.
        func many() throws -> [Value] { a.count == 1 ? try a[0].elements() : a }
        switch (name, a.count) {
        case ("floor", 1): return try .whole(a[0].number().rounded(.down))
        case ("ceil", 1): return try .whole(a[0].number().rounded(.up))
        case ("list", 0), ("tuple", 0): return .list([])
        case ("dict", 0): return .dict([])
        case ("dict", 1), ("dotify", 1): return a[0]
        case ("list", 1), ("tuple", 1): return .list(try a[0].elements())
        case ("reversed", 1): return .list(try a[0].elements().reversed())
        case ("len", 1): return .int(try a[0].elements().count)
        case ("str", 1): return .text(a[0].description)
        case ("bool", 1): return .bool(a[0].isTrue)
        case ("float", 1):
            if case .text(let text) = a[0], Value.number(in: text) == nil { throw ExpressionError("“\(text)” isn’t a number") }
            return .float(try a[0].number())
        case ("int", 1):
            if case .text(let text) = a[0] {
                guard let value = Int(text.trimmingCharacters(in: .whitespaces)) else { throw ExpressionError("“\(text)” isn’t a whole number") }
                return .int(value)
            }
            return try .whole(a[0].number().rounded(.towardZero))
        case ("abs", 1): return try a[0].compares("<", .int(0)) ? Value.int(0).combined("-", with: a[0]) : a[0]
        case ("round", 1): return try .whole(a[0].number().rounded(.toNearestOrEven))
        case ("round", 2):
            let scale = pow(10, try a[1].number())
            return .float((try a[0].number() * scale).rounded(.toNearestOrEven) / scale)
        case ("min", 1...), ("max", 1...):
            let values = try many()
            guard var best = values.first else { throw ExpressionError("\(name)() needs at least one value") }
            for value in values where try value.compares(name == "min" ? "<" : ">", best) { best = value }
            return best
        case ("sum", 1): return try many().reduce(.int(0)) { try $0.combined("+", with: $1) }
        case ("all", 1): return .bool(try many().allSatisfy(\.isTrue))
        case ("any", 1): return .bool(try many().contains(where: \.isTrue))
        case ("sorted", 1): return .list(try many().sorted { try $0.compares("<", $1) })
        case ("range", 1...3):
            let n = try a.map { Int(try $0.number()) }, step = n.count > 2 ? n[2] : 1
            guard step != 0 else { throw ExpressionError("range() can’t go by zero") }
            let values = Array(stride(from: n.count > 1 ? n[0] : 0, to: n.count > 1 ? n[1] : n[0], by: step).prefix(10_001))
            guard values.count <= 10_000 else { throw ExpressionError("range() is too long") }
            return .list(values.map(Value.int))
        case ("zip", 2...):
            let lists = try a.map { try $0.elements() }
            return .list((0..<lists.map(\.count).min()!).map { i in .list(lists.map { $0[i] }) })
        case ("enumerate", 1): return .list(try many().enumerated().map { .list([.int($0.offset), $0.element]) })
        case ("map", 2):
            guard case .function(let inner) = a[0] else { throw ExpressionError("map() needs a function") }
            return .list(try a[1].elements().map { try call(inner, [$0], names) })
        default: throw ExpressionError("\(full)() isn’t known here, or not with \(a.count) values")
        }
    }
}

// MARK: Values

extension Value: CustomStringConvertible {
    /// The same text that Python writes.
    var description: String {
        switch self {
        case .none: return "None"
        case .bool(let value): return value ? "True" : "False"
        case .int(let value): return String(value)
        case .float(let value): return value.description
        case .text(let text): return text
        case .list(let items): return "[" + items.map(\.quoted).joined(separator: ", ") + "]"
        case .dict(let pairs): return "{" + pairs.map { "\($0.key.quoted): \($0.value.quoted)" }.joined(separator: ", ") + "}"
        case .function(let name): return name
        case .scope: return "namespace"
        }
    }

    private var quoted: String { if case .text(let text) = self { "'\(text)'" } else { description } }

    static func whole(_ value: Double) throws -> Value {
        guard let whole = Int(exactly: value) else { throw ExpressionError("\(value) is too large for a whole number") }
        return .int(whole)
    }

    static func number(in text: String) -> Double? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.contains("x") || text.contains("X") ? nil : Double(text)
    }

    /// Text that looks like a number or a yes or no becomes one, the way xacro reads property values.
    var literal: Value {
        guard case .text(let text) = self else { return self }
        if text.count >= 2, text.first == "'", text.last == "'" { return .text(String(text.dropFirst().dropLast())) }
        if text.contains("_") { return self }
        if let whole = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return .int(whole) }
        if let number = Value.number(in: text) { return .float(number) }
        return ["true": .bool(true), "True": .bool(true), "false": .bool(false), "False": .bool(false)][text] ?? self
    }

    var isTrue: Bool {
        switch self {
        case .none: return false
        case .bool(let value): return value
        case .int(let value): return value != 0
        case .float(let value): return value != 0
        case .text(let text): return !text.isEmpty
        case .list(let items): return !items.isEmpty
        case .dict(let pairs): return !pairs.isEmpty
        case .function, .scope: return true
        }
    }

    func number() throws -> Double {
        switch self {
        case .bool(let value): return value ? 1 : 0
        case .int(let value): return Double(value)
        case .float(let value): return value
        case .text(let text): if let number = Value.number(in: text) { return number }
        default: break
        }
        throw ExpressionError("“\(self)” isn’t a number")
    }

    func elements() throws -> [Value] {
        switch self {
        case .list(let items): return items
        case .dict(let pairs): return pairs.map(\.key)
        case .text(let text): return text.map { .text(String($0)) }
        default: throw ExpressionError("“\(self)” isn’t a list")
        }
    }

    func compares(_ sign: String, _ other: Value) throws -> Bool {
        switch sign {
        case "==": return equals(other)
        case "!=": return !equals(other)
        case "in", "not in":
            let found: Bool
            if case .text(let whole) = other, case .text(let part) = self { found = part.isEmpty || whole.contains(part) } else {
                found = try other.elements().contains { $0.equals(self) }
            }
            return found == (sign == "in")
        default:
            let order: (Int)
            if case .text(let a) = self, case .text(let b) = other { order = a < b ? -1 : a == b ? 0 : 1 } else {
                let a = try number(), b = try other.number()
                if a.isNaN || b.isNaN { return false }
                order = a < b ? -1 : a == b ? 0 : 1
            }
            switch sign { case "<": return order < 0; case ">": return order > 0; case "<=": return order <= 0; default: return order >= 0 }
        }
    }

    private func equals(_ other: Value) -> Bool {
        switch (self, other) {
        case (.none, .none): return true
        case (.text(let a), .text(let b)): return a == b
        case (.text, _), (_, .text): return false
        case (.list(let a), .list(let b)): return a.count == b.count && zip(a, b).allSatisfy { $0.equals($1) }
        case (.dict(let a), .dict(let b)): return a.count == b.count && a.allSatisfy { pair in b.contains { $0.key.equals(pair.key) && $0.value.equals(pair.value) } }
        default:
            guard let a = try? number(), let b = try? other.number() else { return false }
            return a == b
        }
    }

    func combined(_ sign: String, with other: Value) throws -> Value {
        switch (self, sign, other) {
        case (.text(let a), "+", .text(let b)): return .text(a + b)
        case (.list(let a), "+", .list(let b)): return .list(a + b)
        case (.text(let format), "%", _): return .text(try Value.format(format, other))
        case (.text(let text), "*", .int(let n)), (.int(let n), "*", .text(let text)):
            guard text.count * max(n, 0) < 100_000 else { throw ExpressionError("the text is too long") }
            return .text(String(repeating: text, count: max(n, 0)))
        case (.list(let items), "*", .int(let n)), (.int(let n), "*", .list(let items)):
            guard items.count * max(n, 0) < 100_000 else { throw ExpressionError("the list is too long") }
            return .list((0..<max(n, 0)).flatMap { _ in items })
        case (.text, _, _), (_, _, .text): throw ExpressionError("can’t use “\(sign)” with text “\(self)” and “\(other)”")
        default: break
        }
        if let a = integer, let b = other.integer {
            let result: (partialValue: Int, overflow: Bool)?
            switch sign {
            case "+": result = a.addingReportingOverflow(b)
            case "-": result = a.subtractingReportingOverflow(b)
            case "*": result = a.multipliedReportingOverflow(by: b)
            case "//" where b != 0 && b != -1: result = (a / b - (a % b != 0 && (a < 0) != (b < 0) ? 1 : 0), false)
            case "%" where b != 0 && b != -1: result = ((a % b + b) % b, false)
            case "**" where b >= 0:
                let power = pow(Double(a), Double(b))
                result = abs(power) < 9e15 ? (Int(power), false) : nil
            default: result = nil
            }
            if let result, !result.overflow { return .int(result.partialValue) }
        }
        let a = try number(), b = try other.number()
        if ["/", "//", "%"].contains(sign), b == 0 { throw ExpressionError("division by zero") }
        switch sign {
        case "+": return .float(a + b)
        case "-": return .float(a - b)
        case "*": return .float(a * b)
        case "/": return .float(a / b)
        case "//": return .float((a / b).rounded(.down))
        case "%": let rest = fmod(a, b); return .float(rest != 0 && (rest < 0) != (b < 0) ? rest + b : rest)
        default: return .float(pow(a, b))
        }
    }

    private var integer: Int? {
        switch self { case .int(let value): return value; case .bool(let value): return value ? 1 : 0; default: return nil }
    }

    /// `'%02d' % 7`
    private static func format(_ format: String, _ value: Value) throws -> String {
        var values: [Value] = if case .list(let items) = value { items } else { [value] }
        var result = "", rest = Substring(format)
        while let match = rest.firstMatch(of: #/%([-+0 ]*\d*(?:\.\d+)?)([sdifgeEr%])/#) {
            result += rest[..<match.range.lowerBound]
            rest = rest[match.range.upperBound...]
            if match.2 == "%" { result += "%"; continue }
            guard !values.isEmpty else { throw ExpressionError("there are too few values for “\(format)”") }
            let next = values.removeFirst()
            switch match.2 {
            case "s", "r": result += next.description
            case "d", "i": result += String(format: "%\(match.1)ld", Int(try next.number()))
            default: result += String(format: "%\(match.1)\(match.2)", try next.number())
            }
        }
        return result + rest
    }

    func item(_ key: Value) throws -> Value {
        switch self {
        case .dict(let pairs):
            guard let pair = pairs.last(where: { $0.key.equals(key) }) else { throw ExpressionError("there is no “\(key)”") }
            return pair.value
        case .list, .text:
            let items = try elements()
            guard let index = key.integer else { throw ExpressionError("“\(key)” isn’t a position in a list") }
            let at = index < 0 ? items.count + index : index
            guard items.indices.contains(at) else { throw ExpressionError("the list has no item \(index)") }
            return items[at]
        default: throw ExpressionError("“\(self)” has no items")
        }
    }

    func slice(_ start: Value?, _ end: Value?) throws -> Value {
        let items = try elements()
        func place(_ value: Value?, _ missing: Int) throws -> Int {
            guard let value else { return missing }
            let index = Int(try value.number())
            return min(max(index < 0 ? items.count + index : index, 0), items.count)
        }
        let from = try place(start, 0), to = max(try place(end, items.count), from)
        if case .text(let text) = self { return .text(String(Array(text)[from..<to])) }
        return .list(Array(items[from..<to]))
    }

    func member(_ name: String) throws -> Value {
        switch self {
        case .function(let group): return Expression.constant(name) ?? .function("\(group).\(name)")
        case .scope(let scope):
            guard let value = try scope.value(name) else { throw ExpressionError("nothing is called “\(name)”") }
            return value
        default: return try item(.text(name))
        }
    }

    func method(_ name: String, _ a: [Value]) throws -> Value {
        func text(_ i: Int) throws -> String {
            guard a.count > i, case .text(let text) = a[i] else { throw ExpressionError("\(name)() needs a text") }
            return text
        }
        switch (self, name) {
        case (.dict(let pairs), "keys"): return .list(pairs.map(\.key))
        case (.dict(let pairs), "values"): return .list(pairs.map(\.value))
        case (.dict(let pairs), "items"): return .list(pairs.map { .list([$0.key, $0.value]) })
        case (.dict(let pairs), "get") where !a.isEmpty: return pairs.last { $0.key.equals(a[0]) }?.value ?? (a.count > 1 ? a[1] : .none)
        case (.list(let items), "index") where a.count == 1:
            guard let index = items.firstIndex(where: { $0.equals(a[0]) }) else { throw ExpressionError("“\(a[0])” isn’t in the list") }
            return .int(index)
        case (.list(let items), "count") where a.count == 1: return .int(items.filter { $0.equals(a[0]) }.count)
        case (.text(let s), "split"):
            if a.isEmpty { return .list(s.split(whereSeparator: \.isWhitespace).map { .text(String($0)) }) }
            return .list(s.components(separatedBy: try text(0)).map(Value.text))
        case (.text(let s), "replace"): return .text(s.replacingOccurrences(of: try text(0), with: try text(1)))
        case (.text(let s), "lower"): return .text(s.lowercased())
        case (.text(let s), "upper"): return .text(s.uppercased())
        case (.text(let s), "title"), (.text(let s), "capitalize"): return .text(name == "title" ? s.capitalized : s.prefix(1).uppercased() + s.dropFirst().lowercased())
        case (.text(let s), "strip"): return .text(s.trimmingCharacters(in: a.isEmpty ? .whitespacesAndNewlines : CharacterSet(charactersIn: try text(0))))
        case (.text(let s), "startswith"): return .bool(s.hasPrefix(try text(0)))
        case (.text(let s), "endswith"): return .bool(s.hasSuffix(try text(0)))
        case (.text(let s), "find"): return .int(s.range(of: try text(0)).map { s.distance(from: s.startIndex, to: $0.lowerBound) } ?? -1)
        case (.text(let s), "join") where a.count == 1: return .text(try a[0].elements().map(\.description).joined(separator: s))
        case (.text(let s), "format"):
            var result = s
            for (index, value) in a.enumerated() {
                if let range = result.range(of: "{}") { result.replaceSubrange(range, with: value.description) }
                result = result.replacingOccurrences(of: "{\(index)}", with: value.description)
            }
            return .text(result)
        default: throw ExpressionError("\(name)() isn’t known here")
        }
    }
}
