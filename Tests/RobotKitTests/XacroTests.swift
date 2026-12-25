import XCTest
@testable import RobotKit

final class XacroTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("xacro-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func write(_ text: String, _ name: String) throws {
        let file = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func robot(_ body: String, _ arguments: [String: String] = [:]) throws -> Robot {
        try write("<robot name=\"r\" xmlns:xacro=\"http://www.ros.org/wiki/xacro\">\(body)</robot>", "robot.urdf.xacro")
        return try URDF.robot(at: folder.appendingPathComponent("robot.urdf.xacro"), arguments: arguments)
    }

    private func value(_ text: String) throws -> String { try Expression(text).value(.init(get: { _ in nil }, call: { _, _ in nil })).description }

    func testExpressionsFollowPython() throws {
        for (text, result) in [
            ("1 + 2 * 3", "7"), ("7 / 2", "3.5"), ("-7 // 2", "-4"), ("-7 % 3", "2"), ("-2 ** 2", "-4"), ("2 ** -1", "0.5"), ("0.1 + 0.2", "0.30000000000000004"),
            ("1e-5", "1e-05"), ("round(2.5)", "2"), ("int(-1.7)", "-1"), ("'a' + 'b'", "ab"), ("'x' if 1 > 2 else 'y'", "y"), ("1 < 2 < 3", "True"), ("not 0 and 5", "5"),
            ("[1, 2.0, 'a'][-1]", "a"), ("{'a': 1}['a']", "1"), ("'b' in ['a', 'b']", "True"), ("'%.2f' % pi", "3.14"), ("[x * 2 for x in range(4) if x > 1]", "[4, 6]"),
            ("degrees(pi)", "180.0"), ("math.sqrt(4)", "2.0"), ("max(1, 3, 2)", "3"), ("'a b'.split()[1]", "b"), ("dict(a=1, b='c')", "{'a': 1, 'b': 'c'}"), ("1 == 1.0", "True"), ("'1' == 1", "False"),
        ] { XCTAssertEqual(try value(text), result, text) }
        for text in ["1 +", "nobody", "1 / 0", "'open", "(1", "'a' + 1", "[1][5]", "range(10**9)"] { XCTAssertThrowsError(try value(text), text) }
        XCTAssertNoThrow(try value("9223372036854775807 * 2 + -9223372036854775807"))
    }

    func testMacrosPropertiesAndConditions() throws {
        let robot = try robot("""
        <xacro:property name="half" value="${size / 2}"/><xacro:property name="size" value="0.5"/>
        <xacro:macro name="arm" params="side reflect:=1 *shape">
          <link name="${side}_arm"><visual><origin xyz="0 ${reflect * half} 0"/><xacro:insert_block name="shape"/></visual></link>
          <xacro:unless value="${side == 'left'}"><link name="${side}_extra"/></xacro:unless>
        </xacro:macro>
        <xacro:arm side="left"><geometry><sphere radius="${size}"/></geometry></xacro:arm>
        <xacro:arm side="right" reflect="-1"><geometry><sphere radius="1"/></geometry></xacro:arm>
        """)
        XCTAssertEqual(robot.links.map(\.name), ["left_arm", "right_arm", "right_extra"])
        XCTAssertEqual(robot.links[0].visuals[0].geometry, .sphere(radius: 0.5))
        XCTAssertEqual(robot.links[0].visuals[0].origin.columns.3.y, 0.25)
        XCTAssertEqual(robot.links[1].visuals[0].origin.columns.3.y, -0.25)
    }

    func testFilesAroundTheTemplate() throws {
        try write("<package><name>my_arm</name></package>", "package.xml")
        try write("""
        <robot xmlns:xacro="x"><xacro:macro name="tool" params="name"><link name="${name}"/></xacro:macro></robot>
        """, "parts/tool.xacro")
        try write("""
        limits: &same   # a comment
          first: {max: !degrees 180, names: ['a', "b"]}
        list:
        - x: 1
          y: two
        - 3
        copy: *same
        """, "config/limits.yaml")
        let robot = try robot("""
        <xacro:include filename="$(find my_arm)/parts/tool.xacro" ns="t"/>
        <xacro:property name="data" value="${xacro.load_yaml('$(find my_arm)/config/limits.yaml')}"/>
        <xacro:t.tool name="${data['list'][0]['y']}_${data['copy']['first']['names'][1]}"/><link name="b"/>
        <joint name="j" type="revolute"><parent link="two_b"/><child link="b"/><limit lower="0" upper="${data.limits.first.max}"/></joint>
        """)
        XCTAssertEqual(robot.links.map(\.name), ["two_b", "b"])
        XCTAssertEqual(try XCTUnwrap(robot.joints[0].limits).upperBound, .pi, accuracy: 1e-12)
        XCTAssertEqual(robot.files.map(\.lastPathComponent), ["robot.urdf.xacro", "tool.xacro", "limits.yaml"])
    }

    func testSettings() throws {
        let body = "<xacro:arg name=\"count\" default=\"2\"/><xacro:if value=\"${xacro.arg('count') == '2'}\"><link name=\"two\"/></xacro:if><link name=\"n$(arg count)\"/>"
        XCTAssertEqual(try robot(body).links.map(\.name), ["two", "n2"])
        let changed = try robot(body, ["count": "5"])
        XCTAssertEqual(changed.links.map(\.name), ["n5"])
        XCTAssertEqual(changed.arguments, [.init(name: "count", value: "5", standard: "2")])
    }

    func testOffersNamesThatWouldWork() throws {
        for name in ["ur3", "ur10"] { try write("size: 1", "config/\(name)/size.yaml") }
        try write("", "config/notes.txt")
        let body = "<xacro:arg name=\"type\" default=\"none\"/><xacro:property name=\"s\" value=\"${load_yaml('config/$(arg type)/size.yaml')['size']}\"/><link name=\"$(arg type)${s}\"/>"
        XCTAssertThrowsError(try robot(body)) { XCTAssertEqual(($0 as? Xacro.Problem)?.choice, .init(argument: "type", values: ["ur3", "ur10"])) }
        XCTAssertEqual(try URDF.anyRobot(at: folder.appendingPathComponent("robot.urdf.xacro")).links[0].name, "ur31")
    }

    func testMissingFilesLeaveTheRest() throws {
        let robot = try robot("<link name=\"base\"/><xacro:include filename=\"$(find camera)/urdf/camera.xacro\"/><xacro:camera name=\"c\"/>")
        XCTAssertEqual(robot.links.map(\.name), ["base"])
        XCTAssertEqual(robot.omissions.count, 2)
        XCTAssertEqual(robot.omissions[0], "Can’t find camera/urdf/camera.xacro")
    }

    func testSaysWhatIsWrong() {
        func message(_ body: String) -> String { do { _ = try robot(body); return "" } catch { return error.localizedDescription } }
        XCTAssertEqual(message("<link name=\"${lenght}\"/>"), "robot.urdf.xacro: nothing is called “lenght”, in ${lenght} (in <link name=\"${lenght}\">)")
        XCTAssertTrue(message("<xacro:nope/>").contains("no macro is called “nope”"))
        XCTAssertTrue(message("<xacro:macro name=\"a\"><xacro:a/></xacro:macro><xacro:a/>").contains("never ends"))
        XCTAssertTrue(message("<xacro:property name=\"a\" value=\"${b}\"/><xacro:property name=\"b\" value=\"${a}\"/><link name=\"${a}\"/>").contains("defined by itself"))
        XCTAssertTrue(message("<xacro:macro name=\"a\"><link name=\"x\"/></xacro:macro>").contains("building blocks"))
    }

    func testKeepsTextsForOtherPrograms() throws {
        let robot = try robot("<xacro:property name=\"n\" value=\"3\"/><link name=\"a\"/><ros2_control><hardware><plugin>p/${n}</plugin></hardware></ros2_control>")
        XCTAssertTrue(robot.plainText.contains("<plugin>p/3</plugin>"))
        XCTAssertFalse(robot.plainText.contains("xacro"))
        XCTAssertEqual(try URDF.robot(from: Data(robot.plainText.utf8)).links.map(\.name), ["a"])
    }

    func testNamesTheFileWithTheWholeRobot() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), inside = work.appendingPathComponent("parts")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        func write(_ name: String, _ body: String) throws -> URL {
            let file = work.appendingPathComponent(name)
            try Data("<robot name=\"r\" xmlns:xacro=\"http://www.ros.org/wiki/xacro\">\(body)</robot>".utf8).write(to: file)
            return file
        }
        let leg = try write("parts/leg.xacro", "<xacro:macro name=\"leg\" params=\"name\"><link name=\"${name}\"/></xacro:macro>")
        let legs = try write("legs.xacro", "<xacro:include filename=\"parts/leg.xacro\"/>")
        _ = try write("dog.xacro", "<xacro:include filename=\"legs.xacro\"/><xacro:leg name=\"left\"/>")
        _ = try write("cup.urdf", "<link name=\"cup\"/>")
        func explain(_ file: URL) -> Explanation {
            do { _ = try URDF.anyRobot(at: file); return Explanation(of: CocoaError(.featureUnsupported), in: file) } catch { return Explanation(of: error, in: file) }
        }
        // Another file that only passes the blocks on is no help, and neither is a robot without them.
        XCTAssertEqual(explain(legs).robots.map(\.lastPathComponent), ["dog.xacro"])
        XCTAssertEqual(explain(legs).text, "This template is a part of other files. The whole robot is in “dog.xacro”.")
        // Without a package only the same folder is searched.
        XCTAssertEqual(explain(leg).robots, [])
        XCTAssertTrue(explain(leg).text.contains("building blocks"))
        try Data("<package><name>dog</name></package>".utf8).write(to: work.appendingPathComponent("package.xml"))
        XCTAssertEqual(explain(leg).robots.map(\.lastPathComponent), ["dog.xacro"])
    }
}
