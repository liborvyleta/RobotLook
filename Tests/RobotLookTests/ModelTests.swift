import RobotKit
import XCTest
@testable import RobotLook

@MainActor final class ModelTests: XCTestCase {
    private var folder: URL!
    private var reading: Task<Void, Never>?

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        reading?.cancel()
        try FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String, _ name: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: file)
        return file
    }

    private func open(_ file: URL) -> RobotModel {
        let model = RobotModel(url: file)
        reading = Task { await model.follow() }
        return model
    }

    private func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done(), what)
    }

    private func arm(_ upper: String) -> String {
        """
        <robot name="arm"><link name="a"/><link name="b"/>
        <joint name="j" type="revolute"><parent link="a"/><child link="b"/><limit lower="0" upper="\(upper)"/></joint></robot>
        """
    }

    func testFollowsTheFileAndKeepsTheRobotWhileItIsBroken() async throws {
        let model = open(try write(arm("1"), "arm.urdf"))
        try await wait("opens") { model.scene != nil }
        model.pose["j"] = 0.5
        try await Task.sleep(for: .milliseconds(700))

        _ = try write("<robot name=\"arm\"><link name=", "arm.urdf")
        try await wait("says what is wrong") { model.trouble != nil }
        XCTAssertNotNil(model.scene, "the last good robot stays")

        _ = try write(arm("2"), "arm.urdf")
        try await wait("shows the new limit") { model.scene?.robot.controls.first?.range.upperBound == 2 }
        XCTAssertNil(model.trouble)
        XCTAssertEqual(model.pose["j"], 0.5, "the pose stays")
    }

    func testTemplateAsksWhichRobotAndFollowsItsPieces() async throws {
        let sizes = folder.appendingPathComponent("config")
        for (name, size) in [("small", "1"), ("large", "3")] {
            try FileManager.default.createDirectory(at: sizes.appendingPathComponent(name), withIntermediateDirectories: true)
            _ = try write("size: \(size)\n", "config/\(name)/size.yaml")
        }
        let model = open(try write("""
        <robot name="t" xmlns:xacro="http://www.ros.org/wiki/xacro"><xacro:arg name="type" default=""/>
        <xacro:property name="data" value="${xacro.load_yaml('config/$(arg type)/size.yaml')}"/>
        <link name="a"><visual><geometry><box size="${data['size']} 1 1"/></geometry></visual></link></robot>
        """, "t.urdf.xacro"))
        try await wait("asks") { if case .failed(let failure) = model.state { failure.choice?.values == ["large", "small"] } else { false } }

        model.arguments["type"] = "large"
        try await wait("shows it") { model.scene?.robot.plainText.contains("3 1 1") == true }
        XCTAssertEqual(model.choices["type"], ["large", "small"])
        try await Task.sleep(for: .milliseconds(700))
        _ = try write("size: 4\n", "config/large/size.yaml")
        try await wait("reads the changed numbers") { model.scene?.robot.plainText.contains("4 1 1") == true }

        // What gets exported opens again without the template.
        let plain = try XCTUnwrap(model.scene?.robot.plainText), again = try URDF.robot(at: try write(plain, "plain.urdf"))
        XCTAssertEqual(again.links.map(\.name), ["a"])
        XCTAssertFalse(plain.contains("xacro:"))
    }

    func testMovesStayWithinLimits() async throws {
        let model = open(try write(arm("1"), "arm.urdf"))
        try await wait("opens") { model.scene != nil }
        let joint = try XCTUnwrap(model.scene?.robot.controls.first)
        model.move(joint, by: 5)
        XCTAssertEqual(model.pose["j"], 1)
        model.randomPose()
        XCTAssertTrue((0...1).contains(try XCTUnwrap(model.pose["j"])))
        model.reset()
        XCTAssertEqual(model.pose, [:])
    }
}
