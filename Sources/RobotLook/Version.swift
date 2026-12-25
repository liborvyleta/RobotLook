/// A version number such as 0.2.10, compared part by part.
struct Version: Comparable, CustomStringConvertible, Sendable {
    let description: String
    private let parts: [Int]

    /// Accepts "0.3.0" and the "v0.3.0" of release tags, and nothing else.
    init?(_ text: String) {
        description = text.hasPrefix("v") ? String(text.dropFirst()) : text
        var parts: [Int] = []
        for part in description.split(separator: ".", omittingEmptySubsequences: false) {
            guard part.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(part) else { return nil }
            parts.append(number)
        }
        // 0.3 and 0.3.0 are the same version.
        while parts.last == 0 { parts.removeLast() }
        self.parts = parts
    }

    static func == (a: Version, b: Version) -> Bool { a.parts == b.parts }
    static func < (a: Version, b: Version) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}
