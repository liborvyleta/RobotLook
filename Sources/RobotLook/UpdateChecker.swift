import Foundation
import Observation

/// Asks GitHub once a day for the number of the newest version. This is the only
/// place where RobotLook goes online, and it never downloads or installs anything.
@MainActor @Observable
final class UpdateChecker {
    static let shared = UpdateChecker()
    static let page = URL(string: "https://github.com/liborvyleta/RobotLook/releases/latest")!

    /// A version newer than this one.
    private(set) var available: Version?
    /// The same, until someone closes the notice. The next version brings it back.
    var notice: Version? { available.flatMap { $0.description == closed ? nil : $0 } }
    private var closed: String? { didSet { defaults.set(closed, forKey: "closedUpdate") } }

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: "checksForUpdates")
            compare(with: defaults.string(forKey: "latestVersion"))
            if isEnabled { Task { await checkIfDue() } }
        }
    }

    private let current: Version?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let newest: @Sendable () async -> String?

    init(
        current: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
        defaults: UserDefaults = .standard, newest: @escaping @Sendable () async -> String? = UpdateChecker.askGitHub
    ) {
        self.current = current.flatMap(Version.init)
        self.defaults = defaults
        self.newest = newest
        isEnabled = defaults.object(forKey: "checksForUpdates") as? Bool ?? true
        closed = defaults.string(forKey: "closedUpdate")
        compare(with: defaults.string(forKey: "latestVersion"))
    }

    /// Runs as long as the app does. Looking at the clock every hour also covers a Mac that sleeps or has no connection.
    func run() async {
        while !Task.isCancelled {
            await checkIfDue()
            try? await Task.sleep(for: .seconds(3600))
        }
    }

    func checkIfDue() async {
        let last = defaults.double(forKey: "lastUpdateCheck"), now = Date().timeIntervalSince1970
        // A clock that was set back must not stop the checks.
        guard isEnabled, current != nil, last > now || now - last > 22 * 3600, let latest = await newest(), isEnabled else { return }
        defaults.set(now, forKey: "lastUpdateCheck")
        defaults.set(latest, forKey: "latestVersion")
        compare(with: latest)
    }

    func closeNotice() { closed = available?.description }

    private func compare(with latest: String?) {
        guard isEnabled, let current, let latest = latest.flatMap(Version.init), latest > current else { return available = nil }
        available = latest
    }

    private nonisolated static func askGitHub() async -> String? {
        struct Release: Decodable { let tag_name: String }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/liborvyleta/RobotLook/releases/latest")!)
        // The system would add the version of macOS and the language of the user.
        request.setValue("RobotLook", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(Release.self, from: data).tag_name
    }
}
