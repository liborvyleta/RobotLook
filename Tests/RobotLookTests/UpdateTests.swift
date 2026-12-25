import XCTest
@testable import RobotLook

@MainActor final class UpdateTests: XCTestCase {
    /// Counts how many times GitHub would be asked.
    private actor Server {
        var answer: String?, questions = 0
        init(_ answer: String?) { self.answer = answer }
        func ask() -> String? { questions += 1; return answer }
        func answer(_ text: String?) { answer = text }
    }

    private var defaults: UserDefaults!
    private let suite = "robotlook-update-tests"

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func checker(_ current: String?, _ server: Server) -> UpdateChecker {
        UpdateChecker(current: current, defaults: defaults) { await server.ask() }
    }

    func testVersionsAreComparedPartByPart() throws {
        XCTAssertLessThan(try XCTUnwrap(Version("0.2.9")), try XCTUnwrap(Version("v0.2.10")))
        XCTAssertEqual(Version("v0.3.0"), Version("0.3"))
        for text in ["", "v", "1..2", "1.2-beta", "latest", "1.²"] { XCTAssertNil(Version(text), text) }
    }

    func testTellsAboutANewerVersionAndAsksOnceADay() async {
        let server = Server("v0.3.0"), updates = checker("0.2.1", server)
        XCTAssertNil(updates.available)
        await updates.checkIfDue()
        XCTAssertEqual(updates.notice?.description, "0.3.0")
        await updates.checkIfDue()
        var questions = await server.questions
        XCTAssertEqual(questions, 1)

        // Opened again the same day it knows without asking, and after the update it is quiet.
        XCTAssertEqual(checker("0.2.1", server).notice?.description, "0.3.0")
        XCTAssertNil(checker("0.3.0", server).available)

        defaults.set(Date().timeIntervalSince1970 - 23 * 3600, forKey: "lastUpdateCheck")
        await updates.checkIfDue()
        defaults.set(Date().timeIntervalSince1970 + 1e6, forKey: "lastUpdateCheck")
        await updates.checkIfDue()
        questions = await server.questions
        XCTAssertEqual(questions, 3, "the next day, and after the clock was set back")
    }

    func testAClosedNoticeStaysClosedUntilTheNextVersion() async {
        let server = Server("v0.3.0"), updates = checker("0.2.1", server)
        await updates.checkIfDue()
        updates.closeNotice()
        XCTAssertNil(updates.notice)
        XCTAssertNotNil(updates.available, "the menu still offers it")
        XCTAssertNil(checker("0.2.1", server).notice)

        await server.answer("v0.3.1")
        defaults.removeObject(forKey: "lastUpdateCheck")
        await updates.checkIfDue()
        XCTAssertEqual(updates.notice?.description, "0.3.1")
    }

    func testNeverAsksWhenTurnedOff() async {
        let server = Server("v0.3.0"), updates = checker("0.2.1", server)
        updates.isEnabled = false
        await updates.checkIfDue()
        let questions = await server.questions
        XCTAssertEqual(questions, 0)
        XCTAssertFalse(checker("0.2.1", server).isEnabled, "it stays off")
    }

    func testNoAnswerAndNonsenseAreNoNews() async {
        let server = Server(nil), updates = checker("0.2.1", server)
        await updates.checkIfDue()
        XCTAssertEqual(defaults.double(forKey: "lastUpdateCheck"), 0, "without a connection it tries again soon")
        await server.answer("<html>")
        await updates.checkIfDue()
        XCTAssertNil(updates.available)
        await server.answer("v0.2.0")
        defaults.removeObject(forKey: "lastUpdateCheck")
        await updates.checkIfDue()
        XCTAssertNil(updates.available, "an older version is no update")
    }
}
