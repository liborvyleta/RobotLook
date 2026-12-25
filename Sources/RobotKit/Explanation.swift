import Foundation

/// Why a file can't be shown and what to open instead.
public struct Explanation: Sendable {
    public let title: String
    public let text: String
    /// The files that hold the whole robot, when this one only holds its building blocks.
    public let robots: [URL]

    public init(of error: Error, in file: URL) {
        robots = error as? URDF.Problem == .onlyMacros ? Self.robots(using: file) : []
        title = error as? URDF.Problem == .onlyMacros ? "Only Building Blocks" : "Can’t Show This Robot"
        let names = robots.map { "“\($0.lastPathComponent)”" }
        text = names.isEmpty ? error.localizedDescription
            : "This template is a part of other files. The whole robot is in \(names.formatted(.list(type: .or).locale(Locale(identifier: "en"))))."
    }

    /// Reads the templates around this one and keeps those that use it and have a robot in them, the closest first.
    static func robots(using part: URL, atMost most: Int = 3) -> [URL] {
        let part = part.standardizedFileURL, end = ContinuousClock.now + .seconds(1.5)
        var result: [URL] = []
        for file in templates(around: part) where file.path != part.path {
            guard result.count < most, ContinuousClock.now < end else { break }
            guard let data = try? Data(contentsOf: file), data.range(of: Data(":include".utf8)) != nil, let robot = try? URDF.anyRobot(at: file) else { continue }
            if robot.files.contains(where: { $0.standardizedFileURL.path == part.path }) { result.append(file) }
        }
        return result
    }

    /// Everything in the same package. Without one only the same folder, which could be Downloads or the home folder.
    private static func templates(around part: URL) -> [URL] {
        let folder = part.deletingLastPathComponent(), files = FileManager.default
        var package: URL?, next = folder
        for _ in 0..<5 where package == nil && next.path != "/" {
            if files.fileExists(atPath: next.appendingPathComponent("package.xml").path) { package = next }
            next = next.deletingLastPathComponent()
        }
        let options: FileManager.DirectoryEnumerationOptions = package == nil ? [.skipsHiddenFiles, .skipsSubdirectoryDescendants] : .skipsHiddenFiles
        var found: [URL] = [], seen = 0
        for case let file as URL in files.enumerator(at: package ?? folder, includingPropertiesForKeys: nil, options: options) ?? .init() {
            seen += 1
            if seen > 5000 { break }
            if ["xacro", "urdf"].contains(file.pathExtension.lowercased()) { found.append(file.standardizedFileURL) }
        }
        let here = folder.pathComponents
        func steps(to file: URL) -> Int {
            let there = file.deletingLastPathComponent().pathComponents
            let shared = zip(here, there).prefix { $0 == $1 }.count
            return here.count + there.count - 2 * shared
        }
        return found.sorted { a, b in
            let first = steps(to: a), second = steps(to: b)
            return first != second ? first < second : a.path.localizedStandardCompare(b.path) == .orderedAscending
        }
    }
}
