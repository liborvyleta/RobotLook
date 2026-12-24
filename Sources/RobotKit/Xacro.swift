import Foundation

/// Names that a part of a template can see: its own, then those of whoever called it.
final class XacroScope {
    fileprivate enum Entry { case value(Value), text(String), block(XMLElement, contentOnly: Bool) }
    fileprivate struct Macro {
        var body: XMLElement
        var parameters: [(name: String, forwards: Bool, fallback: String?)]
    }

    fileprivate var entries: [String: Entry] = [:]
    fileprivate var macros: [String: Macro] = [:]
    fileprivate let parent: XacroScope?
    fileprivate let isNamespace: Bool
    private unowned let xacro: Xacro
    private var beingRead: Set<String> = []

    fileprivate init(_ xacro: Xacro, parent: XacroScope? = nil, isNamespace: Bool = false) {
        self.xacro = xacro
        self.parent = parent
        self.isNamespace = isNamespace
    }

    /// Values are only worked out when something needs them, so they may use names defined later.
    func value(_ name: String) throws -> Value? {
        switch entries[name] {
        case .value(let value): return value
        case .text(let text):
            guard beingRead.insert(name).inserted else { throw ExpressionError("“\(name)” is defined by itself") }
            defer { beingRead.remove(name) }
            let value = try xacro.evaluate(text, in: self).literal
            entries[name] = .value(value)
            return value
        case .block, nil: return try parent?.value(name)
        }
    }

    fileprivate func block(_ name: String) -> (XMLElement, contentOnly: Bool)? {
        if case .block(let element, let contentOnly) = entries[name] { return (element, contentOnly) }
        return parent?.block(name)
    }

    /// The macro and, when it comes from a file with a name of its own, the names of that file.
    fileprivate func macro(_ name: String) throws -> (Macro, XacroScope?)? {
        if let macro = macros[name] { return (macro, nil) }
        if let found = try parent?.macro(name) { return found }
        // "gripper.finger" is the macro "finger" from a file included as "gripper".
        guard let dot = name.firstIndex(of: "."), case .scope(let scope)? = try value(String(name[..<dot])) else { return nil }
        guard let (macro, home) = try scope.macro(String(name[name.index(after: dot)...])) else { return nil }
        return (macro, home ?? scope)
    }

    fileprivate func has(_ name: String) -> Bool { entries[name] != nil || parent?.has(name) == true }
    fileprivate func remove(_ name: String) { entries[name] = nil; parent?.remove(name) }
    fileprivate var top: XacroScope { parent?.top ?? self }
}

/// Turns a xacro template into a plain robot description without ROS.
public final class Xacro {
    public struct Problem: LocalizedError, Equatable {
        public var message: String
        public var file: String
        /// The settings found so far. A different value of one of them may be all it takes.
        public var arguments: [Argument] = []
        public var choice: Choice?
        public var errorDescription: String? { choice?.question ?? "\(file): \(message)" }
    }

    /// A setting that has to be one of a few names, because the template has a file or a folder for each.
    public struct Choice: Sendable, Equatable {
        public var argument: String
        public var values: [String]
        var question: String { "This template needs to know “\(argument)”, such as \(values.prefix(3).joined(separator: ", "))." }
    }

    /// A setting the template offers, such as the type of a gripper.
    public struct Argument: Sendable, Identifiable, Equatable {
        public var name: String
        public var value: String
        public var standard: String
        public var id: String { name }
    }

    private(set) var arguments: [Argument] = []
    /// Parts of the template that had to be left out, because their files aren't there.
    private(set) var warnings: [String] = []

    private let given: [String: String]
    private let packages: PackageFinder
    /// The file being read now, after those that included it.
    private var files: [URL]
    private var read: [URL]
    private var depth = 0
    private var elements = 0
    private var expressions: [String: Expression] = [:]
    private var isIncomplete = false

    private init(file: URL, arguments: [String: String]) {
        given = arguments
        files = [file]
        read = [file]
        packages = PackageFinder(near: file)
    }

    struct Result: @unchecked Sendable { var root: XMLElement, arguments: [Argument], warnings: [String], files: [URL] }

    static func expand(_ root: XMLElement, file: URL, arguments: [String: String]) throws -> Result {
        do { return try run(root, file: file, arguments: arguments) } catch var problem as Problem where problem.choice == nil {
            // An empty setting leaves no trace in a path. A word in its place shows where it belongs and what would fit there.
            for argument in problem.arguments where argument.value.isEmpty {
                do { _ = try run(root, file: file, arguments: arguments.merging([argument.name: "robotlook-\(argument.name)"]) { $1 }) }
                catch let other as Problem where other.choice?.argument == argument.name { problem.choice = other.choice; break }
                catch {}
            }
            throw problem
        }
    }

    private static func run(_ root: XMLElement, file: URL, arguments: [String: String]) throws -> Result {
        nonisolated(unsafe) var result: Swift.Result<Result, Error>!
        nonisolated(unsafe) let root = root
        let done = DispatchSemaphore(value: 0)
        // Macros can call each other many times over. The usual background threads have too little room for that.
        let thread = Thread {
            let xacro = Xacro(file: file, arguments: arguments)
            result = Swift.Result {
                do {
                    let target = XMLElement(name: "robot"), scope = XacroScope(xacro)
                    try xacro.expand(root, into: target, in: scope)
                    // Some templates name the robot by a setting that is only defined further down. A robot without a name still works.
                    try? xacro.copyAttributes(of: root, to: target, in: scope)
                    return Result(root: target, arguments: xacro.arguments, warnings: xacro.warnings, files: xacro.read)
                } catch var problem as Problem {
                    problem.arguments = xacro.arguments
                    throw problem
                }
            }
            done.signal()
        }
        thread.stackSize = 64 << 20
        thread.start()
        done.wait()
        return try result.get()
    }

    // MARK: Elements

    private func expand(_ source: XMLElement, into target: XMLElement, in scope: XacroScope) throws {
        for child in source.children ?? [] {
            guard let element = child as? XMLElement else {
                // Texts only matter to simulators and motor controllers, so a mistake in one doesn't stop the robot from being shown.
                if child.kind == .text, let text = child.stringValue, text.contains(where: { !$0.isWhitespace }) {
                    target.addChild(XMLNode.text(withStringValue: (try? evaluate(text, in: scope).description) ?? text) as! XMLNode)
                }
                continue
            }
            do { try add(element, to: target, in: scope) }
            catch let error as ExpressionError { throw problem(error, element) }
        }
    }

    private func add(_ element: XMLElement, to target: XMLElement, in scope: XacroScope) throws {
        let name = element.name ?? ""
        guard name.hasPrefix("xacro:") else {
            elements += 1
            guard elements < 200_000 else { throw ExpressionError("the template never ends") }
            let copy = XMLElement(name: name)
            try copyAttributes(of: element, to: copy, in: scope)
            try expand(element, into: copy, in: scope)
            target.addChild(copy)
            return
        }
        switch name.dropFirst(6) {
        case "property": try define(element, in: scope)
        case "macro": try defineMacro(element, in: scope)
        case "arg":
            let name = try evaluate(try needed("name", element), in: scope).description
            guard !arguments.contains(where: { $0.name == name }) else { return }
            let standard = try evaluate(element["default"] ?? "", in: scope).description
            arguments.append(Argument(name: name, value: given[name] ?? standard, standard: standard))
        case "include": try include(element, into: target, in: scope)
        case "if", "unless":
            let condition = try needed("value", element), value = try evaluate(condition, in: scope)
            if try truth(value, condition) == (name == "xacro:if") { try expand(element, into: target, in: scope) }
        case "insert_block":
            let name = try needed("name", element)
            guard let (block, contentOnly) = scope.block("**" + name) ?? scope.block("*" + name) else {
                throw ExpressionError("no block is called “\(name)”")
            }
            if contentOnly { try expand(block, into: target, in: scope) } else { try add(block, to: target, in: scope) }
        case "attribute":
            target.set(try evaluate(try needed("name", element), in: scope).description, try evaluate(try needed("value", element), in: scope).description)
        case "element":
            let copy = XMLElement(name: try evaluate(try needed("xacro:name", element), in: scope).description)
            try copyAttributes(of: element, to: copy, in: scope)
            try expand(element, into: copy, in: scope)
            target.addChild(copy)
        case "call": try call(try evaluate(try needed("macro", element), in: scope).description, element, into: target, in: scope)
        case let macro: try call(String(macro), element, into: target, in: scope)
        }
    }

    private func copyAttributes(of element: XMLElement, to copy: XMLElement, in scope: XacroScope) throws {
        for attribute in element.attributes ?? [] {
            guard let name = attribute.name, !name.hasPrefix("xacro:") else { continue }
            copy.set(name, try evaluate(attribute.stringValue ?? "", in: scope).description)
        }
    }

    private func needed(_ name: String, _ element: XMLElement) throws -> String {
        guard let value = element[name] else { throw ExpressionError("<\(element.name ?? "")> has no “\(name)”") }
        return value
    }

    private func truth(_ value: Value, _ condition: String) throws -> Bool {
        guard case .text(let text) = value else { return value.isTrue }
        if case .bool(let answer) = value.literal { return answer }
        guard let number = Value.number(in: text) else { throw ExpressionError("“\(condition)” gives “\(text)”, which is neither true nor false") }
        return number != 0
    }

    private func problem(_ error: ExpressionError, _ element: XMLElement) -> Problem {
        var words = error.message
        if let name = element["name"], !name.isEmpty { words += " (in <\(element.name ?? "") name=\"\(name)\">)" } else { words += " (in <\(element.name ?? "")>)" }
        return Problem(message: words, file: files.last?.lastPathComponent ?? "", choice: error.choice)
    }

    // MARK: Properties

    private func define(_ element: XMLElement, in scope: XacroScope) throws {
        let name = try evaluate(try needed("name", element), in: scope).description
        func flag(_ attribute: String, _ standard: Bool) throws -> Bool {
            try element[attribute].map { try truth(try evaluate($0, in: scope), $0) } ?? standard
        }
        if try flag("remove", false) { return scope.remove(name) }
        var text = element["value"]
        if let standard = element["default"] {
            guard !scope.has(name) else { return }
            text = standard
        }
        var target = scope, isLazy = try flag("lazy_eval", true)
        switch element["scope"] {
        case "global": target = scope.top; isLazy = false
        case "parent":
            guard var caller = scope.parent else { return }
            while !scope.isNamespace, caller.isNamespace, let next = caller.parent { caller = next }
            target = caller; isLazy = false
        default: break
        }
        guard let text else { return target.entries["**" + name] = .block(element, contentOnly: true) }
        let literal = Value.text(text).literal
        if case .text(let text) = literal {
            target.entries[name] = isLazy ? .text(text) : .value(try evaluate(text, in: scope).literal)
        } else { target.entries[name] = .value(literal) }
    }

    // MARK: Macros

    private func defineMacro(_ element: XMLElement, in scope: XacroScope) throws {
        var name = try needed("name", element)
        if name.hasPrefix("xacro:") { name.removeFirst(6) }
        var parameters: [(String, Bool, String?)] = [], rest = Substring(element["params"] ?? "")
        while let first = rest.firstIndex(where: { !$0.isWhitespace }) {
            rest = rest[first...]
            // "side:=left", "size:=^" for the caller's value, or "size:=^|0.1" with a value for when the caller has none.
            if let match = rest.prefixMatch(of: #/([^\s:=]+)\s*:?=\s*(\^\|?)?(\$\{.*?\}|\$\(.*?\)|(?:'[^']*'|"[^"]*"|[^\s'"])*)(?=\s|$)/#) {
                parameters.append((String(match.1), match.2 != nil, match.3.isEmpty ? nil : String(match.3)))
                rest = rest[match.range.upperBound...]
            } else {
                let word = rest.prefix { !$0.isWhitespace }
                parameters.append((String(word), false, nil))
                rest = rest[word.endIndex...]
            }
        }
        scope.macros[name] = .init(body: element, parameters: parameters.map { (name: $0.0, forwards: $0.1, fallback: $0.2) })
    }

    private func call(_ name: String, _ element: XMLElement, into target: XMLElement, in scope: XacroScope) throws {
        guard let (macro, home) = try scope.macro(name) else {
            // Its definition may be in a file that isn't here. The rest of the robot is still worth showing.
            if isIncomplete { return warn("Left out “\(name)”, which is defined in a missing file") }
            throw ExpressionError("no macro is called “\(name)”")
        }
        depth += 1
        defer { depth -= 1 }
        guard depth < 400 else { throw ExpressionError("the macro “\(name)” never ends") }

        // A macro sees the names of its caller, one from a named file sees those of that file.
        let inner = XacroScope(self, parent: home ?? scope)
        var missing = macro.parameters
        for attribute in element.attributes ?? [] {
            guard let name = attribute.name, !(name == "macro" && element.name == "xacro:call") else { continue }
            guard let index = missing.firstIndex(where: { $0.name == name }) else { throw ExpressionError("there is no parameter “\(name)”") }
            missing.remove(at: index)
            inner.entries[name] = .value(try evaluate(attribute.stringValue ?? "", in: scope).literal)
        }
        // What is written inside the call belongs to the caller, so its names are filled in first.
        let content = XMLElement(name: "content")
        try expand(element, into: content, in: scope)
        var blocks = (content.children ?? []).compactMap { $0 as? XMLElement }[...]
        for parameter in missing {
            if parameter.name.hasPrefix("*") {
                guard let block = blocks.popFirst() else { throw ExpressionError("the block “\(parameter.name.drop { $0 == "*" })” is missing") }
                inner.entries[parameter.name] = .block(block, contentOnly: parameter.name.hasPrefix("**"))
            } else if parameter.forwards, let value = try scope.value(parameter.name) {
                inner.entries[parameter.name] = .value(value)
            } else if let fallback = parameter.fallback {
                inner.entries[parameter.name] = .value(try evaluate(fallback, in: scope).literal)
            } else { throw ExpressionError("the parameter “\(parameter.name)” is missing") }
        }
        try expand(macro.body, into: target, in: inner)
    }

    // MARK: Files

    private func include(_ element: XMLElement, into target: XMLElement, in scope: XacroScope) throws {
        var inner = scope
        if let name = element["ns"] {
            inner = XacroScope(self, parent: scope, isNamespace: true)
            scope.entries[try evaluate(name, in: scope).description] = .value(.scope(inner))
        }
        let name = try evaluate(try needed("filename", element), in: scope).description
        let isOptional = try element["optional"].map { try truth(try evaluate($0, in: scope), $0) } ?? false
        for file in self.files(named: name) {
            guard files.count < 100 else { throw ExpressionError("the files include each other in a circle") }
            guard let data = try? Data(contentsOf: file) else {
                if !isOptional, let choice = choice(insteadOf: file) { throw ExpressionError("can’t find \(Self.short(name))", choice: choice) }
                if !isOptional { isIncomplete = true; warn("Can’t find \(Self.short(name))") }
                continue
            }
            files.append(file)
            if !read.contains(file) { read.append(file) }
            defer { files.removeLast() }
            do {
                guard let root = try URDF.xml(data).rootElement() else { continue }
                try expand(root, into: target, in: inner)
            } catch let error as Problem { throw error }
            catch { throw Problem(message: "isn’t valid XML", file: file.lastPathComponent) }
        }
    }

    private func files(named name: String) -> [URL] {
        let url = location(name)
        guard name.contains(where: { "*?[".contains($0) }), !FileManager.default.fileExists(atPath: url.path) else { return [url] }
        var found = glob_t()
        defer { globfree(&found) }
        guard glob(url.path, 0, nil, &found) == 0 else { return [] }
        return (0..<Int(found.gl_pathc)).compactMap { found.gl_pathv[$0].map { URL(fileURLWithPath: String(cString: $0)) } }
    }

    private func location(_ name: String) -> URL {
        let folder = files.last!.deletingLastPathComponent()
        return (name.hasPrefix("/") ? URL(fileURLWithPath: name) : folder.appendingPathComponent(name)).standardizedFileURL
    }

    /// A path like "config/ur5x/limits.yaml" fails when a setting is "ur5x", but the folders next to it tell which names would work.
    private func choice(insteadOf file: URL) -> Choice? {
        var folder = file.deletingLastPathComponent(), missing = file.lastPathComponent, isFolder = false
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" {
            missing = folder.lastPathComponent
            isFolder = true
            folder = folder.deletingLastPathComponent()
        }
        guard folder.path != "/" else { return nil }
        let content = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        let names = content.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == isFolder }.map(\.lastPathComponent)
        // The longest first: “arm” could also be a part of “arm_left”.
        for argument in arguments.sorted(by: { $0.value.count > $1.value.count }) where argument.value.count > 1 {
            guard let place = missing.range(of: argument.value) else { continue }
            let before = missing[..<place.lowerBound], after = missing[place.upperBound...]
            let values = names.filter { $0.count > before.count + after.count && $0.hasPrefix(before) && $0.hasSuffix(after) }
                .map { String($0.dropFirst(before.count).dropLast(after.count)) }
            if !values.isEmpty { return Choice(argument: argument.name, values: values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }) }
        }
        return nil
    }

    private func warn(_ text: String) { if !warnings.contains(text) { warnings.append(text) } }

    /// The package and the file say more than a whole path.
    private static func short(_ path: String) -> String {
        path.range(of: Self.unknownPackage).map { String(path[$0.upperBound...]) } ?? path
    }

    /// Stands for the folder of a package that isn't there. Meshes and includes in it are reported as missing.
    private static let unknownPackage = "/package-not-found/"

    // MARK: Texts

    /// Fills in `${…}` and `$(…)`. A text that is a single expression keeps the type of its value.
    func evaluate(_ text: String, in scope: XacroScope) throws -> Value {
        guard text.contains("$") else { return .text(text) }
        var parts: [Value] = [], rest = Substring(text)
        func plain(_ text: Substring) { parts.append(.text(String(text))) }
        while let dollar = rest.firstIndex(of: "$") {
            if dollar > rest.startIndex { plain(rest[..<dollar]) }
            rest = rest[dollar...]
            let dollars = rest.prefix { $0 == "$" }, after = rest[dollars.endIndex...]
            guard let open = after.first, open == "{" || open == "(" else {
                plain(dollars); rest = after; continue
            }
            if dollars.count > 1 {
                // "$${" is how a template writes "${" itself.
                plain(dollars.dropFirst() + after.prefix(1)); rest = after.dropFirst(); continue
            }
            guard let close = after.firstIndex(of: open == "{" ? "}" : ")") else { throw ExpressionError("“\(rest)” has no closing bracket") }
            let content = try evaluate(String(after[after.index(after: after.startIndex)..<close]), in: scope).description
            parts.append(open == "{" ? try value(of: content, in: scope) : .text(try substitute(content, in: scope)))
            rest = after[after.index(after: close)...]
        }
        if !rest.isEmpty { plain(rest) }
        return parts.count == 1 ? parts[0] : .text(parts.map(\.description).joined())
    }

    private func value(of text: String, in scope: XacroScope) throws -> Value {
        do {
            let expression = try expressions[text] ?? Expression(text)
            expressions[text] = expression
            return try expression.value(.init(get: scope.value, call: function))
        } catch let error as ExpressionError {
            throw ExpressionError(error.message.contains("${") ? error.message : "\(error.message), in ${\(text)}", choice: error.choice)
        }
    }

    /// The functions that only templates have.
    private func function(_ name: String, _ values: [Value]) throws -> Value? {
        switch (name, values.count) {
        case ("xacro.load_yaml", 1):
            let name = values[0].description, file = location(name)
            guard let data = try? Data(contentsOf: file) else { throw ExpressionError("can’t find \(Self.short(name))", choice: choice(insteadOf: file)) }
            if !read.contains(file) { read.append(file) }
            do { return try YAML.value(of: String(decoding: data, as: UTF8.self)) }
            catch let error as ExpressionError { throw ExpressionError("\(file.lastPathComponent): \(error.message)") }
        case ("xacro.abs_filename", 1): return .text(location(values[0].description).path)
        case ("xacro.arg", 1): return .text(try argument(values[0].description))
        case ("xacro.message", _), ("xacro.warning", _), ("xacro.error", _), ("xacro.print_location", _): return .text("")
        case ("xacro.fatal", _): throw ExpressionError(values.map(\.description).joined(separator: " "))
        case ("xacro.tokenize", 1...2):
            let separators = values.count > 1 ? values[1].description : ",; "
            return .list(values[0].description.split { separators.contains($0) }.map { .text(String($0)) })
        default: return nil
        }
    }

    private func argument(_ name: String) throws -> String {
        if let known = arguments.first(where: { $0.name == name })?.value ?? given[name] { return known }
        throw ExpressionError("the argument “\(name)” isn’t defined")
    }

    /// `$(find package)`, `$(arg name)` and the like.
    private func substitute(_ text: String, in scope: XacroScope) throws -> String {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        switch (words.first, words.count) {
        case ("find", 2): return packages.folder(of: words[1])?.path ?? Self.unknownPackage + words[1]
        case ("arg", 2): return try argument(words[1])
        case ("dirname", 1): return files.last!.deletingLastPathComponent().path
        case ("cwd", 1): return files[0].deletingLastPathComponent().path
        // The person's own settings are none of a template's business.
        case ("env", 2): throw ExpressionError("it needs the setting “\(words[1])” of the computer it was made on")
        case ("optenv", 2...): return words.dropFirst(2).joined(separator: " ")
        case ("eval", 2...):
            return try value(of: String(text.trimmingCharacters(in: .whitespaces).dropFirst(5)), in: scope).description
        default: throw ExpressionError("$(\(text)) isn’t known here")
        }
    }
}

extension XMLElement {
    func set(_ name: String, _ value: String) {
        removeAttribute(forName: name)
        guard let attribute = XMLNode.attribute(withName: name, stringValue: value) as? XMLNode else { return }
        addAttribute(attribute)
    }
}
