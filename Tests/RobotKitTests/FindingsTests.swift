import XCTest
import simd
@testable import RobotKit

final class FindingsTests: XCTestCase {
    private func robot(_ body: String) throws -> Robot { try URDF.robot(from: Data("<robot name=\"test\">\(body)</robot>".utf8)) }
    private func link(_ name: String, _ mass: Double = 1, _ xx: Double = 1, _ yy: Double = 1, _ zz: Double = 1, xy: Double = 0) -> String {
        "<link name=\"\(name)\"><inertial><mass value=\"\(mass)\"/><inertia ixx=\"\(xx)\" iyy=\"\(yy)\" izz=\"\(zz)\" ixy=\"\(xy)\" ixz=\"0\" iyz=\"0\"/></inertial></link>"
    }
    private func joint(_ name: String, _ parent: String, _ child: String, _ rest: String = "<limit lower=\"0\" upper=\"1\"/>", type: String = "revolute") -> String {
        "<joint name=\"\(name)\" type=\"\(type)\"><parent link=\"\(parent)\"/><child link=\"\(child)\"/>\(rest)</joint>"
    }

    func testGoodRobotHasNoFindings() throws {
        XCTAssertEqual(try robot(link("a") + link("b") + joint("j", "a", "b")).findings, [])
        // Made only for looking at, or with a base and a sensor without mass.
        XCTAssertEqual(try robot("<link name=\"a\"/><link name=\"b\"/>" + joint("j", "a", "b")).findings, [])
        XCTAssertEqual(try robot("<link name=\"a\"/>" + link("b") + "<link name=\"c\"/>" + joint("j", "a", "b") + joint("k", "b", "c", type: "fixed")).findings, [])
    }

    func testFindsMistakes() throws {
        func texts(_ body: String) throws -> String { try robot(body).findings.map(\.text).joined(separator: "\n") }
        XCTAssertTrue(try texts(link("a") + joint("j", "a", "b")).contains("“b”, which doesn’t exist"))
        XCTAssertTrue(try texts(link("a") + link("b")).contains("2 separate pieces"))
        XCTAssertTrue(try texts(link("a") + link("a")).contains("Several links are called “a”"))
        XCTAssertTrue(try texts(link("a") + link("b") + joint("j", "a", "b", "")).contains("no limits"))
        XCTAssertTrue(try texts(link("a") + link("b") + joint("j", "a", "b", "<limit lower=\"2\" upper=\"1\"/>")).contains("above the upper"))
        XCTAssertTrue(try texts(link("a") + link("b") + joint("j", "a", "b", "<axis xyz=\"0 0 0\"/><limit lower=\"0\" upper=\"1\"/>")).contains("no direction"))
        XCTAssertTrue(try texts(link("a") + link("b") + joint("j", "a", "b", type: "hinge")).contains("unknown type"))
        XCTAssertTrue(try texts(link("a") + "<link name=\"b\"/>" + joint("j", "a", "b")).contains("moves but has no mass"))
        XCTAssertTrue(try texts(link("a", 1, 1, 1, 3)).contains("larger than the other two"))
        XCTAssertTrue(try texts(link("a", 1, 1, 1, 1, xy: 2)).contains("above zero"))
        XCTAssertTrue(try texts(link("a", -1)).contains("mass of “a”"))
        XCTAssertTrue(try texts(link("a") + link("b") + joint("j", "a", "b") + joint("k", "b", "a")).contains("form a circle"))
    }

    /// Drake's files hang the robot on "world" without saying what that is.
    func testRobotHangingOnALinkThatIsntThereStillHasABase() throws {
        let robot = try robot(link("a") + link("b") + joint("w", "world", "a", type: "fixed") + joint("j", "a", "b"))
        XCTAssertEqual(robot.roots, ["a"])
        XCTAssertEqual(robot.findings.map(\.text), ["“w” connects the link “world”, which doesn’t exist"])
    }

    func testPointsWithoutMassAreFine() throws {
        let point = link("b", 1e-9, 0, 0, 0)
        XCTAssertEqual(try robot(link("a") + point + joint("j", "a", "b", type: "fixed")).findings, [])
        XCTAssertEqual(try robot(link("a") + point + joint("j", "a", "b")).findings.count, 1, "but they can't move")
    }

    func testInertiaHasToSuitTheSize() throws {
        func findings(_ moment: Double) throws -> [Finding] {
            let body = link("a", 0.6, moment, moment, moment).replacingOccurrences(of: "</link>", with: "<visual><geometry><box size=\"0.1 0.1 0.1\"/></geometry></visual></link>")
            return RobotScene(robot: try robot(body), file: URL(fileURLWithPath: "/robot.urdf")).findings
        }
        XCTAssertEqual(try findings(0.001), [], "exactly this box")
        XCTAssertTrue(try XCTUnwrap(findings(1).first).text.contains("matches an object"), "3.2 m across")
        XCTAssertEqual(try findings(1e-9).count, 1)
    }

    func testBoxHasTheSameInertia() throws {
        // A box of 0.2 × 0.4 × 0.6 m and 3 kg, turned by 30° about Z.
        let size = SIMD3<Double>(0.2, 0.4, 0.6), mass = 3.0, k = mass / 12
        let straight = simd_double3x3(diagonal: [k * (0.16 + 0.36), k * (0.04 + 0.36), k * (0.04 + 0.16)])
        let turn = simd_double3x3(simd_quatd(angle: .pi / 6, axis: [0, 0, 1]))
        let inertia = Robot.Inertia(mass: mass, origin: matrix_identity_float4x4, matrix: turn * straight * turn.transpose)
        let box = try XCTUnwrap(inertia.box), (moments, axes) = inertia.principal
        for (a, b) in zip([box.x, box.y, box.z].sorted(), [size.x, size.y, size.z]) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        let back = axes * simd_double3x3(diagonal: moments) * axes.transpose
        for i in 0..<3 { XCTAssertLessThan(simd_distance(back[i], inertia.matrix[i]), 1e-12) }
    }

    func testCenterOfMassMovesWithTheRobot() throws {
        let robot = try robot("""
        <link name="a"/><link name="b"><inertial><origin xyz="1 0 0"/><mass value="2"/><inertia ixx="1" iyy="1" izz="1" ixy="0" ixz="0" iyz="0"/></inertial>
        <collision><geometry><box size="1 1 1"/></geometry></collision></link>
        <joint name="j" type="continuous"><parent link="a"/><child link="b"/><axis xyz="0 1 0"/></joint>
        """)
        let scene = RobotScene(robot: robot, file: URL(fileURLWithPath: "/robot.urdf"))
        XCTAssertLessThan(simd_distance(try XCTUnwrap(scene.centerOfMass), [1, 0, 0]), 1e-5)
        // A quarter turn about Y sends X to -Z in a URDF, which is down.
        scene.pose(["j": .pi / 2])
        XCTAssertLessThan(simd_distance(try XCTUnwrap(scene.centerOfMass), [0, -1, 0]), 1e-5)
        XCTAssertLessThan(simd_distance(scene.drift(of: [0, -1, 0], by: robot.joints[0]), [-1, 0, 0]), 1e-5)
        XCTAssertEqual(scene.control(moving: "b")?.name, "j")
        XCTAssertNil(scene.control(moving: "a"))
        scene.show([.axes, .mass, .inertia])
        scene.selected = "b"; scene.selected = nil
        XCTAssertEqual(scene.triangles(of: "b"), 12)
    }
}
