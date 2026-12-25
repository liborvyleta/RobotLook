import Foundation

/// Finds the files a URDF names. ROS looks packages up in its own index; here only the folders around the file are known.
public final class MeshFinder {
    private let folder: URL
    private let exists: (URL) -> Bool
    private let list: (URL) -> [URL]
    private let packages: PackageFinder

    public init(robotFile: URL, exists: @escaping (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
                list: @escaping (URL) -> [URL] = MeshFinder.files) {
        folder = robotFile.standardizedFileURL.deletingLastPathComponent()
        packages = PackageFinder(near: robotFile)
        self.exists = exists
        self.list = list
    }

    public func find(_ name: String) -> URL? {
        var name = (name.removingPercentEncoding ?? name).replacingOccurrences(of: "\\", with: "/")
        // Some files count on xacro to fill in the folder, even without being a template.
        if let match = name.prefixMatch(of: #/(file:\/\/)?\$\(find\s+([^)\s]+)\s*\)\/*/#) { name = "package://\(match.2)/" + name[match.range.upperBound...] }
        for scheme in ["package://", "model://"] where name.hasPrefix(scheme) {
            let path = name.dropFirst(scheme.count).split(separator: "/").map(String.init)
            guard let package = path.first else { return nil }
            // Onshape's exporter leaves the package out: "package://arm.stl".
            guard path.count > 1 else { return nearby(path) }
            return inPackage(package, Array(path.dropFirst())) ?? nearby(path)
        }
        if name.hasPrefix("file://") { name = String(name.dropFirst(7)) }
        if name.hasPrefix("/") { return checked(URL(fileURLWithPath: name)) ?? nearby(name.split(separator: "/").map(String.init)) }
        for base in ancestors.prefix(4) {
            if let found = checked(base.appendingPathComponent(name)) { return found }
        }
        return nearby(name.split(separator: "/").map(String.init).filter { $0 != ".." && $0 != "." })
    }

    /// The folder of the robot file and those above it, nearest first.
    private lazy var ancestors: [URL] = {
        var result = [folder], next = folder
        while next.path != "/" && result.count < 12 {
            next = next.deletingLastPathComponent()
            result.append(next)
        }
        return result
    }()

    private func inPackage(_ package: String, _ rest: [String]) -> URL? {
        let rest = rest.joined(separator: "/")
        // The robot usually sits inside its package, or next to it in a workspace.
        for base in ancestors {
            if base.lastPathComponent == package, let found = checked(base.appendingPathComponent(rest)) { return found }
            if let found = checked(base.appendingPathComponent(package).appendingPathComponent(rest)) { return found }
        }
        func inside(_ folder: URL?) -> URL? { folder.flatMap { checked($0.appendingPathComponent(rest)) } }
        return inside(packages.folder(of: package)) ?? inside(packages.folder(calling: package))
    }

    /// For packages that were renamed or moved after downloading, such as "robot_description-main".
    private func nearby(_ path: [String]) -> URL? {
        // The end of the path often still fits: "a/b/meshes/link.stl" is there as "meshes/link.stl".
        for start in path.indices.dropLast() {
            for base in ancestors.prefix(3) {
                if let found = checked(base.appendingPathComponent(path[start...].joined(separator: "/"))) { return found }
            }
        }
        // Otherwise the file of that name whose folders fit best. Two that fit equally well could be the wrong part, so neither is used.
        guard let last = path.last?.lowercased() else { return nil }
        let wanted = path.reversed().map { $0.lowercased() }
        let scored = (index[last] ?? []).map { url in
            (url, zip(url.pathComponents.reversed(), wanted).prefix { $0.0.lowercased() == $0.1 }.count)
        }
        guard let best = scored.map(\.1).max() else { return nil }
        var fitting = scored.filter { $0.1 == best }
        // With nothing but a name, the file nearest to the robot is the one: "assets/arm.stl" rather than "assets/old/arm.stl".
        if path.count == 1, let least = fitting.map(\.0.pathComponents.count).min() { fitting.removeAll { $0.0.pathComponents.count > least } }
        return fitting.count == 1 ? fitting[0].0 : nil
    }

    /// Everything in the robot's package, by file name. Only read when a part isn't where it should be.
    private lazy var index: [String: [URL]] = {
        let inside: Set = ["urdf", "robots", "robot", "model", "models", "description", "cfg", "config", "xml", "xacro"]
        let package = ancestors.prefix(4).first { exists($0.appendingPathComponent("package.xml")) }
            ?? (inside.contains(folder.lastPathComponent.lowercased()) ? folder.deletingLastPathComponent() : folder)
        return Dictionary(grouping: list(package), by: { $0.lastPathComponent.lowercased() })
    }()

    private func checked(_ url: URL) -> URL? {
        let url = url.standardizedFileURL
        return exists(url) ? url : nil
    }

    /// The files in a folder, stopping early in a huge one.
    public static func files(in folder: URL) -> [URL] {
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var result: [URL] = []
        for case let url as URL in walk {
            if walk.level > 7 { walk.skipDescendants() }
            result.append(url.standardizedFileURL)
            if result.count >= 5000 { break }
        }
        return result
    }
}
