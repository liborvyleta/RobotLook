import XCTest
import simd
@testable import RobotKit

final class URDFTests: XCTestCase {
    private func robot(_ body: String) throws -> Robot { try URDF.robot(from: Data("<robot name=\"test\">\(body)</robot>".utf8)) }

    func testReadsLinksJointsAndLimits() throws {
        let robot = try robot("""
        <link name="base"><inertial><mass value="2.5"/></inertial></link><link name="arm"/>
        <joint name="hinge" type="revolute"><parent link="base"/><child link="arm"/><origin xyz="0 0 1" rpy="0 0 0"/>
          <axis xyz="0 0 2"/><limit lower="-0.5" upper="1.5" effort="1" velocity="1"/></joint>
        """)
        XCTAssertEqual(robot.links.map(\.name), ["base", "arm"])
        XCTAssertEqual(robot.mass, 2.5)
        XCTAssertEqual(robot.roots, ["base"])
        let joint = try XCTUnwrap(robot.joints.first)
        XCTAssertEqual(joint.axis, [0, 0, 1], "the axis is made one long")
        XCTAssertEqual(joint.limits, -0.5...1.5)
        XCTAssertEqual(joint.origin.columns.3, [0, 0, 1, 1])
    }

    func testRestStaysInsideTheLimits() throws {
        let robot = try robot("""
        <link name="a"/><link name="b"/>
        <joint name="j" type="prismatic"><parent link="a"/><child link="b"/><limit lower="0.2" upper="0.6"/></joint>
        """)
        XCTAssertEqual(robot.joints[0].rest, 0.2)
        XCTAssertEqual(robot.values(for: [:])["j"], 0.2)
    }

    func testRollPitchYawTurnInTheRightOrder() {
        // Roll sends Y to Z. Yaw then leaves Z alone, but moves X to Y.
        let m = simd_float4x4(xyz: .zero, rpy: [.pi / 2, 0, .pi / 2])
        XCTAssertLessThan(simd_distance(m * SIMD4(0, 1, 0, 1), [0, 0, 1, 1]), 1e-5)
        XCTAssertLessThan(simd_distance(m * SIMD4(1, 0, 0, 1), [0, 1, 0, 1]), 1e-5)
    }

    func testColorsCanBeDefinedElsewhere() throws {
        let robot = try robot("""
        <material name="blue"><color rgba="0 0 1 1"/></material>
        <link name="a"><visual><geometry><sphere radius="1"/></geometry><material name="blue"/></visual>
          <visual><geometry><box size="1 2 3"/></geometry><material name="red"><color rgba="1 0 0 0.5"/></material></visual>
          <visual><geometry><mesh filename="a.stl"/></geometry></visual></link>
        <link name="b"><visual><geometry><cylinder radius="1" length="2"/></geometry><material name="red"/></visual></link>
        """)
        XCTAssertEqual(robot.links[0].visuals.map(\.color), [[0, 0, 1, 1], [1, 0, 0, 0.5], nil])
        XCTAssertEqual(robot.links[1].visuals[0].color, [1, 0, 0, 0.5])
        XCTAssertEqual(robot.links[0].visuals[1].geometry, .box([1, 2, 3]))
        XCTAssertEqual(robot.links[0].visuals[2].geometry, .mesh("a.stl", scale: [1, 1, 1]))
    }

    func testColorsUpTo255() throws {
        let robot = try robot("<link name=\"a\"><visual><geometry><sphere radius=\"1\"/></geometry><material name=\"o\"><color rgba=\"255 102 0 255\"/></material></visual></link>")
        XCTAssertEqual(robot.links[0].visuals[0].color, [1, 0.4, 0, 1])
        XCTAssertTrue(robot.findings.contains { $0.text.contains("go up to 255") })
    }

    func testJointsFollowOthersEvenInAChainOrACircle() throws {
        func joint(_ name: String, _ extra: String) -> String {
            "<joint name=\"\(name)\" type=\"continuous\"><parent link=\"a\"/><child link=\"\(name)L\"/>\(extra)</joint>"
        }
        let robot = try robot("<link name=\"a\"/>" + joint("lead", "") + joint("one", "<mimic joint=\"lead\" multiplier=\"-2\" offset=\"0.5\"/>")
            + joint("two", "<mimic joint=\"one\"/>") + joint("x", "<mimic joint=\"y\"/>") + joint("y", "<mimic joint=\"x\"/>"))
        let values = robot.values(for: ["lead": 1])
        XCTAssertEqual(values["one"], -1.5)
        XCTAssertEqual(values["two"], -1.5)
        XCTAssertNotNil(values["x"])
        XCTAssertEqual(robot.controls.map(\.name), ["lead"])
    }

    func testSaysWhatIsWrong() {
        func problem(_ text: String) -> URDF.Problem? {
            do { _ = try URDF.robot(from: Data(text.utf8)); return nil } catch { return error as? URDF.Problem }
        }
        XCTAssertEqual(problem("<sdf version=\"1.9\"/>"), .notARobot(root: "sdf"))
        XCTAssertEqual(problem("<robot name=\"r\"/>"), .empty)
        XCTAssertEqual(problem("<robot>\n<link name=\"a\">\n</robot>"), .notXML(line: 3))
        XCTAssertNotNil(problem(""))
    }

    func testAcceptsWhatRobotToolsAccept() throws {
        let link = "<link name=\"a\"/>"
        XCTAssertEqual(try URDF.robot(from: Data("\n<?xml version=\"1.0\"?>\n<robot>\(link)</robot>".utf8)).links.count, 1)
        XCTAssertEqual(try URDF.robot(from: Data("<?xml version=\"0.0\" ?>\n<robot>\(link)</robot>".utf8)).links.count, 1)
        let sensor = "<robot>\(link)<gazebo><sensor:camera name=\"c\"><a b:c=\"12:30\"/></sensor:camera></gazebo></robot>"
        XCTAssertEqual(try URDF.robot(from: Data(sensor.utf8)).links.count, 1)
        // A template that forgot to say what "xacro" stands for.
        XCTAssertEqual(try URDF.robot(from: Data("<robot><xacro:property name=\"n\" value=\"2\"/><link name=\"a${n}\"/></robot>".utf8)).links[0].name, "a2")
    }

    func testNeverReadsOtherFilesNamedByTheXML() throws {
        let secret = FileManager.default.temporaryDirectory.appendingPathComponent("robotlook-\(UUID().uuidString).txt")
        try "SECRET".write(to: secret, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: secret) }
        let text = "<!DOCTYPE robot [<!ENTITY x SYSTEM \"\(secret.absoluteString)\">]><robot name=\"r\"><link name=\"a\">&x;</link></robot>"
        let robot = try? URDF.robot(from: Data(text.utf8))
        XCTAssertFalse("\(String(describing: robot))".contains("SECRET"))
    }
}

final class MeshFinderTests: XCTestCase {
    private func find(_ name: String, file: String = "/work/src/arm_description/urdf/arm.urdf", have: String...) -> String? {
        let have = Set(have)
        let list = { (folder: URL) in have.filter { $0.hasPrefix(folder.path + "/") }.sorted().map { URL(fileURLWithPath: $0) } }
        return MeshFinder(robotFile: URL(fileURLWithPath: file), exists: { have.contains($0.path) }, list: list).find(name)?.path
    }

    func testPackagesAroundTheFile() {
        XCTAssertEqual(find("package://arm_description/meshes/a.stl", have: "/work/src/arm_description/meshes/a.stl"), "/work/src/arm_description/meshes/a.stl")
        XCTAssertEqual(find("package://hand/meshes/h.stl", have: "/work/src/hand/meshes/h.stl"), "/work/src/hand/meshes/h.stl")
        XCTAssertEqual(find("package://arm_description/meshes/a.stl", file: "/d/arm-main/urdf/arm.urdf", have: "/d/arm-main/meshes/a.stl"), "/d/arm-main/meshes/a.stl")
        XCTAssertNil(find("package://other/meshes/a.stl"))
    }

    func testRenamedAndMovedPackages() {
        XCTAssertEqual(find("package://drake/models/arm/meshes/visual/a.obj", have: "/work/src/arm_description/meshes/visual/a.obj"), "/work/src/arm_description/meshes/visual/a.obj")
        XCTAssertEqual(find("package://visual/a.dae", have: "/work/src/arm_description/meshes/x/visual/a.dae", "/work/src/arm_description/meshes/x/collision/a.dae"),
                       "/work/src/arm_description/meshes/x/visual/a.dae")
        XCTAssertNil(find("package://visual/a.dae", have: "/work/src/arm_description/meshes/x/visual/a.dae", "/work/src/arm_description/meshes/y/visual/a.dae"),
                     "either could be the wrong robot's part")
        XCTAssertNil(find("package://hand/meshes/a.stl", have: "/work/src/other/deep/er/a.stl"), "outside the robot's package")
    }

    func testPlainPaths() {
        XCTAssertEqual(find("../meshes/a.stl", have: "/work/src/arm_description/meshes/a.stl"), "/work/src/arm_description/meshes/a.stl")
        XCTAssertEqual(find("meshes/a.stl", have: "/work/src/arm_description/meshes/a.stl"), "/work/src/arm_description/meshes/a.stl", "written from the package's folder")
        XCTAssertEqual(find("file:///m/a%20b.stl", have: "/m/a b.stl"), "/m/a b.stl")
        XCTAssertEqual(find("a.stl", have: "/work/src/arm_description/urdf/meshes/a.stl"), "/work/src/arm_description/urdf/meshes/a.stl")
    }

    func testPathsFromOtherComputersAndTools() {
        let mesh = "/work/src/arm_description/meshes/a.stl"
        XCTAssertEqual(find("file:///root/ws/install/arm_description/share/arm_description/meshes/a.stl", have: mesh), mesh)
        XCTAssertEqual(find("$(find arm_description)/meshes/a.stl", have: mesh), mesh)
        XCTAssertEqual(find("file://$(find arm_description)/meshes/a.stl", have: mesh), mesh)
        // Onshape's exporter.
        XCTAssertEqual(find("package://a.stl", file: "/d/dog/robot.urdf", have: "/d/dog/assets/a.stl", "/d/dog/assets/merged/a.stl"), "/d/dog/assets/a.stl")
        XCTAssertNil(find("package://a.stl", file: "/d/dog/robot.urdf", have: "/d/dog/left/a.stl", "/d/dog/right/a.stl"), "either could be the wrong part")
        XCTAssertNil(find("package://", have: mesh))
    }

    func testPackageWhoseNameAnotherFolderHas() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("robotlook-\(UUID().uuidString)"), file = work.appendingPathComponent("made/robots/r.urdf")
        defer { try? FileManager.default.removeItem(at: work) }
        for folder in ["arm/meshes", "arm_manual/meshes", "made/robots"] {
            try FileManager.default.createDirectory(at: work.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("<package><name>arm</name></package>".utf8).write(to: work.appendingPathComponent("arm_manual/package.xml"))
        try Data().write(to: work.appendingPathComponent("arm_manual/meshes/a.stl"))
        XCTAssertEqual(MeshFinder(robotFile: file).find("package://arm/meshes/a.stl")?.path.hasSuffix("/arm_manual/meshes/a.stl"), true)
    }
}

final class STLTests: XCTestCase {
    private static let cube: [SIMD3<Float>] = {
        // Two triangles for each of the six sides, all facing out.
        var corners: [SIMD3<Float>] = []
        for axis in 0..<3 { for side in [Float(0), 1] {
            func p(_ u: Float, _ v: Float) -> SIMD3<Float> { var p = SIMD3<Float>.zero; p[axis] = side; p[(axis + 1) % 3] = u; p[(axis + 2) % 3] = v; return p }
            let q = side == 1 ? [p(0, 0), p(1, 0), p(1, 1), p(0, 1)] : [p(0, 0), p(0, 1), p(1, 1), p(1, 0)]
            corners += [q[0], q[1], q[2], q[0], q[2], q[3]]
        } }
        return corners
    }()

    private func binary(_ corners: [SIMD3<Float>], header: String = "") -> Data {
        var data = Data(header.utf8) + Data(count: 80 - header.utf8.count)
        withUnsafeBytes(of: UInt32(corners.count / 3).littleEndian) { data.append(contentsOf: $0) }
        for t in 0..<corners.count / 3 {
            data.append(Data(count: 12))
            for c in 0..<3 { for i in 0..<3 { withUnsafeBytes(of: corners[t * 3 + c][i]) { data.append(contentsOf: $0) } } }
            data.append(Data(count: 2))
        }
        return data
    }

    /// Positive when the triangles face out.
    private func volume(_ mesh: Mesh) -> Float {
        stride(from: 0, to: mesh.indices.count, by: 3).reduce(0) { sum, i in
            let p = (0..<3).map { mesh.positions[Int(mesh.indices[i + $0])] }
            return sum + simd_dot(p[0], simd_cross(p[1], p[2])) / 6
        }
    }

    func testSharpEdgesStaySharp() throws {
        let mesh = try XCTUnwrap(STL.mesh(from: binary(Self.cube)))
        XCTAssertEqual(mesh.indices.count, 36)
        XCTAssertEqual(mesh.positions.count, 24, "each corner once per side")
        XCTAssertEqual(volume(mesh), 1, accuracy: 1e-5)
        for i in mesh.indices { XCTAssertEqual(simd_reduce_max(simd_abs(mesh.normals[Int(i)])), 1, accuracy: 1e-5) }
    }

    func testBinaryFilesThatStartWithSolid() {
        XCTAssertEqual(STL.mesh(from: binary(Self.cube, header: "solid made by a CAD"))?.indices.count, 36)
    }

    func testText() throws {
        var text = "solid cube\n"
        for t in 0..<12 {
            text += "facet normal 0 0 0\n outer loop\n"
            for c in 0..<3 { let p = Self.cube[t * 3 + c]; text += "  vertex \(p.x) \(p.y) \(p.z)e0\n" }
            text += " endloop\nendfacet\n"
        }
        XCTAssertEqual(volume(try XCTUnwrap(STL.mesh(from: Data((text + "endsolid").utf8)))), 1, accuracy: 1e-5)
    }

    func testMirroredPartsStillFaceOut() throws {
        XCTAssertEqual(volume(try XCTUnwrap(STL.mesh(from: binary(Self.cube), scale: [1, -2, 1]))), 2, accuracy: 1e-5)
    }

    func testBrokenFilesGiveNothing() {
        XCTAssertNil(STL.mesh(from: Data()))
        XCTAssertNil(STL.mesh(from: Data("solid nothing\nendsolid".utf8)))
        XCTAssertNil(STL.mesh(from: binary(Self.cube).prefix(400)), "cut off in the middle")
    }
}
