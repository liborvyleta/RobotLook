import Foundation

/// Finds the folders of ROS packages around a file. ROS has an index of them, but it isn't installed on most Macs.
final class PackageFinder {
    private let ancestors: [URL]
    private var known: [String: URL?] = [:]

    init(near file: URL) {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        var result: [URL] = [], next = file.standardizedFileURL.deletingLastPathComponent()
        // Looking around in the home folder itself would make macOS ask about Documents, Desktop and the rest.
        while next.path != "/", next.path != home, result.count < 10 { result.append(next); next = next.deletingLastPathComponent() }
        ancestors = result
    }

    func folder(of package: String) -> URL? {
        if let answer = known[package] { return answer }
        let answer = search(package)
        known[package] = .some(answer)
        return answer
    }

    /// The folder whose package.xml gives it this name, even where another folder is called the same.
    func folder(calling package: String) -> URL? { index[package] }

    private func search(_ package: String) -> URL? {
        for base in ancestors {
            if base.lastPathComponent == package || name(in: base) == package { return base }
            let inside = base.appendingPathComponent(package)
            if isFolder(inside) { return inside }
        }
        return index[package]
    }

    /// Packages in the folders next to the robot's own, by the name they give themselves. A folder from GitHub is often called differently.
    private lazy var index: [String: URL] = {
        var result: [String: URL] = [:], budget = 1500
        func look(_ folder: URL, _ depth: Int) {
            guard budget > 0 else { return }
            budget -= 1
            if let name = name(in: folder) { if result[name] == nil { result[name] = folder }; return }
            guard depth > 0 else { return }
            let content = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
            for item in content where (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { look(item, depth - 1) }
        }
        // The package itself, its repository and the workspace with others.
        for base in ancestors.prefix(5) {
            if name(in: base) != nil { continue }
            look(base, 2)
        }
        return result
    }()

    private func name(in folder: URL) -> String? {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("package.xml"), encoding: .utf8),
              let match = text.firstMatch(of: #/<name>\s*([^<\s]+)\s*<\/name>/#) else { return nil }
        return String(match.1)
    }

    private func isFolder(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
    }
}
