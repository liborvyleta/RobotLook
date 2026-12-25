import XCTest
import simd
@testable import RobotKit

final class SceneTests: XCTestCase {
    private let text = """
    <robot name="arm">
      <link name="base"><visual><geometry><box size="0.2 0.2 0.2"/></geometry></visual></link>
      <link name="arm"><visual><origin xyz="1 0 0"/><geometry><box size="0.1 0.1 0.1"/></geometry></visual>
        <collision><geometry><mesh filename="package://arm/gone.stl"/></geometry></collision></link>
      <link name="slide"/>
      <joint name="turn" type="revolute"><parent link="base"/><child link="arm"/><origin xyz="0 0 1"/><axis xyz="0 0 1"/><limit lower="-2" upper="2"/></joint>
      <joint name="push" type="prismatic"><parent link="arm"/><child link="slide"/><axis xyz="1 0 0"/><mimic joint="turn" multiplier="2"/></joint>
    </robot>
    """

    private func scene() throws -> RobotScene {
        RobotScene(robot: try URDF.robot(from: Data(text.utf8)), file: URL(fileURLWithPath: "/nowhere/arm/urdf/arm.urdf"))
    }

    /// Where a point of a link is, in the robot's own axes with Z up.
    private func place(_ point: SIMD3<Float>, in link: String, _ scene: RobotScene) throws -> SIMD3<Float> {
        let node = try XCTUnwrap(scene.world.childNode(withName: link, recursively: true))
        return scene.world.simdConvertPosition(point, from: node)
    }

    func testJointsMoveWhatHangsOnThem() throws {
        let scene = try scene()
        XCTAssertLessThan(simd_distance(try place([1, 0, 0], in: "arm", scene), [1, 0, 1]), 1e-5)
        scene.pose(["turn": .pi / 2])
        XCTAssertLessThan(simd_distance(try place([1, 0, 0], in: "arm", scene), [0, 1, 1]), 1e-5)
        XCTAssertLessThan(simd_distance(try place(.zero, in: "slide", scene), [0, .pi, 1]), 1e-5, "follows the turn, twice as far")
        scene.pose([:])
        XCTAssertLessThan(simd_distance(try place([1, 0, 0], in: "arm", scene), [1, 0, 1]), 1e-5)
    }

    func testMeasuresWithYUpAndNamesWhatIsMissing() throws {
        let scene = try scene()
        XCTAssertLessThan(simd_distance(scene.bounds.min, [-0.1, -0.1, -0.1]), 1e-5)
        XCTAssertLessThan(simd_distance(scene.bounds.max, [1.05, 1.05, 0.1]), 1e-5)
        XCTAssertEqual(scene.missing, ["package://arm/gone.stl"])
        XCTAssertEqual(scene.warning, "Can’t find or read gone.stl")
    }

    func testJointsInACircleDontHang() throws {
        let loop = """
        <robot name="r"><link name="a"/><link name="b"/>
        <joint name="1" type="fixed"><parent link="a"/><child link="b"/></joint>
        <joint name="2" type="fixed"><parent link="b"/><child link="a"/></joint></robot>
        """
        let scene = RobotScene(robot: try URDF.robot(from: Data(loop.utf8)), file: URL(fileURLWithPath: "/nowhere/r.urdf"))
        XCTAssertNotNil(scene.world.childNode(withName: "b", recursively: true))
    }

    func testSecondParentDoesntMoveALink() throws {
        let text = """
        <robot name="r"><link name="a"/><link name="b"/>
        <joint name="1" type="fixed"><parent link="a"/><child link="b"/><origin xyz="1 0 0"/></joint>
        <joint name="2" type="fixed"><parent link="gone"/><child link="b"/><origin xyz="0 5 0"/></joint></robot>
        """
        let scene = RobotScene(robot: try URDF.robot(from: Data(text.utf8)), file: URL(fileURLWithPath: "/nowhere/r.urdf"))
        XCTAssertLessThan(simd_distance(try place(.zero, in: "b", scene), [1, 0, 0]), 1e-5)
    }
}

final class FaceTests: XCTestCase {
    private func area(_ corners: [SIMD3<Float>]) -> Float {
        let places = Face.triangles(corners)
        XCTAssertEqual(places.count, (corners.count - 2) * 3)
        // Facing the wrong way counts against.
        return stride(from: 0, to: places.count, by: 3).map { t in
            let n = simd_cross(corners[places[t + 1]] - corners[places[t]], corners[places[t + 2]] - corners[places[t]])
            return n.z / 2 + (n.z < 0 ? -100 : 0)
        }.reduce(0, +)
    }

    func testCutsFacesOfAnyShape() {
        XCTAssertEqual(area([[0, 0, 0], [2, 0, 0], [2, 1, 0], [0, 1, 0]]), 2)
        XCTAssertEqual(area([[0, 0, 0], [3, 0, 0], [3, 1, 0], [1, 1, 0], [1, 3, 0], [0, 3, 0]]), 5, "the letter L")
        XCTAssertEqual(area([[1, 1, 0], [1, 3, 0], [0, 3, 0], [0, 0, 0], [3, 0, 0], [3, 1, 0]]), 5, "the same from another corner")
        XCTAssertEqual(area([[1, 1, 0], [0, 3, 0], [0, 0, 0], [3, 0, 0]]), 3, "an arrow")
        // A square with a square hole, joined by a cut.
        XCTAssertEqual(area([[0, 0, 0], [3, 0, 0], [3, 3, 0], [0, 3, 0], [0, 0, 0], [1, 1, 0], [1, 2, 0], [2, 2, 0], [2, 1, 0], [1, 1, 0]]), 8)
        XCTAssertEqual(Face.triangles([.zero, .zero, .zero, .zero]).count, 6)
        XCTAssertEqual(Face.triangles([]), [])
        // A star with 500 points and one that crosses itself everywhere.
        let star = (0..<1000).map { i in SIMD3<Float>(cos(Float(i) * .pi / 500), sin(Float(i) * .pi / 500), 0) * (i % 2 == 0 ? 1 : 0.9) }
        XCTAssertEqual(area(star), 1000 * 0.9 * sin(.pi / 500) / 2, accuracy: 1e-3)
        let start = Date()
        XCTAssertEqual(Face.triangles((0..<1500).map { [Float($0 * 7919 % 4001), Float($0 * 104729 % 3989), 0] }).count, 1498 * 3)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }
}

final class OBJTests: XCTestCase {
    private let square = """
    # a square and a triangle
    mtllib my paints.mtl\r
    v 0 0 0
    v 1 0 0\r
    v 1 1 0 0.5 0.5 0.5
    v 0 1 \\
    0
    vt 0 0
    vt 1 0.25
    vn 0 0 2
    usemtl red\r
    f 1/1/1 2/2/1 3/1/1 4/1/1
    usemtl glass
    f -4//-1 -3//-1 -2//-1
    f 1 2 99
    l 1 2
    """
    private let paints = """
    newmtl red
    Ka 1 1 1
    Kd 1 0.5 0
    Ke 0 0 0
    d 1.0
    map_Kd -s 2 2 1 my wood.png
    newmtl glass
      Kd 0 0 1
      Tr 0.75
    newmtl odd
    Kd 1 1 1
    d 0
    """

    func testReadsFacesAndPaints() throws {
        let file = try XCTUnwrap(OBJ(Data(square.utf8)) { $0 == "my paints.mtl" ? Data(self.paints.utf8) : nil })
        XCTAssertEqual(file.parts.map(\.positions.count), [6, 3], "without the face that names a point that isn't there")
        XCTAssertEqual(file.parts[0].positions[5], [0, 1, 0])
        XCTAssertEqual(file.parts[0].normals[0], [0, 0, 1])
        XCTAssertEqual(file.parts[0].coordinates[1], [1, 0.75])
        XCTAssertEqual(file.parts[0].paint, MeshPart.Paint(color: [1, 0.5, 0, 1], picture: .file("my wood.png")))
        XCTAssertEqual(file.parts[1].paint, MeshPart.Paint(color: [0, 0, 1, 0.25]))
        XCTAssertEqual(OBJ.paints(Data(paints.utf8))["odd"]?.color, [1, 1, 1, 1], "nobody draws what can't be seen")
    }

    func testWorksWithoutPaintsAndNormals() throws {
        let part = try XCTUnwrap(OBJ(Data("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3".utf8)) { _ in nil }?.parts.first)
        XCTAssertEqual(part.normals, [[0, 0, 1], [0, 0, 1], [0, 0, 1]])
        XCTAssertNil(part.paint.color)
        XCTAssertEqual(OBJ(Data("mtllib a b.mtl\nv 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3".utf8)) { $0 == "b.mtl" ? Data("newmtl x\nKd 1 0 0".utf8) : nil }?.parts.first?.paint.color, [1, 0, 0, 1])
        for text in ["", "v 1 2 3", "f 1 2 3", "v 0 0 0\nf 1 1", "f\nv\nvn x\nusemtl", "v 0 0 0\nf 1/ 1// 1/9/9 9223372036854775807 -9223372036854775808"] { XCTAssertNil(OBJ(Data(text.utf8)) { _ in nil }, text) }
    }
}

final class GLTFTests: XCTestCase {
    /// A box from the middle of the floor up to `height`, eight corners and twelve triangles, as a .gltf that keeps its numbers inside.
    private func box(height: Float, half: Float = 0.1, extra: String = "", node: String = "") -> Data {
        var numbers = Data()
        for i in 0..<8 {
            for x in [i & 1 == 0 ? -half : half, i & 2 == 0 ? 0 : height, i & 4 == 0 ? -half : half] { withUnsafeBytes(of: x) { numbers.append(contentsOf: $0) } }
        }
        for i: UInt16 in [0, 1, 3, 0, 3, 2, 4, 6, 7, 4, 7, 5, 0, 4, 5, 0, 5, 1, 2, 3, 7, 2, 7, 6, 0, 2, 6, 0, 6, 4, 1, 5, 7, 1, 7, 3, 0, 1, 99] { withUnsafeBytes(of: i) { numbers.append(contentsOf: $0) } }
        return Data("""
        {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0\(node)}],
         "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1, "material": 0}]}],
         "materials": [{"pbrMetallicRoughness": {"baseColorFactor": [1, 0.2140411, 0, 0.5]}\(extra)}],
         "accessors": [{"bufferView": 0, "componentType": 5126, "count": 8, "type": "VEC3"}, {"bufferView": 1, "componentType": 5123, "count": 39, "type": "SCALAR"}],
         "bufferViews": [{"buffer": 0, "byteLength": 96}, {"buffer": 0, "byteOffset": 96, "byteLength": 78}],
         "buffers": [{"byteLength": 174, "uri": "data:application/octet-stream;base64,\(numbers.base64EncodedString())"}]}
        """.utf8)
    }

    func testReadsTrianglesColorsAndPlace() throws {
        let file = try XCTUnwrap(GLTF(box(height: 1, node: ", \"translation\": [0, 0, 5], \"rotation\": [0, 0, 0.7071068, 0.7071068], \"scale\": [2, 2, 2]"), read: { _ in nil }))
        let part = try XCTUnwrap(file.parts.first)
        XCTAssertEqual(part.positions.count, 36, "without the triangle that names a corner that isn't there")
        XCTAssertEqual(part.normals.count, 36)
        let color = try XCTUnwrap(part.paint.color)
        XCTAssertLessThan(simd_distance(color, [1, 0.5, 0, 1]), 1e-3, "colors in the file count light, and only see-through ones use the last number")
        XCTAssertLessThan(simd_distance(part.transform * SIMD4(1, 0, 0, 1), [0, 2, 5, 1]), 1e-5)
        XCTAssertEqual(GLTF(box(height: 1, extra: ", \"alphaMode\": \"BLEND\""), read: { _ in nil })?.parts.first?.paint.color?.w, 0.5)
    }

    func testReadsTheBinaryKind() throws {
        func chunk(_ kind: UInt32, _ data: Data) -> Data {
            var result = Data()
            for n in [UInt32(data.count), kind] { withUnsafeBytes(of: n) { result.append(contentsOf: $0) } }
            return result + data
        }
        let corners: [Float] = [0, 0, 0, 1, 0, 0, 0, 1, 0]
        var json = Data("""
        {"meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}], "nodes": [{"children": [1]}, {"mesh": 0}], "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
         "bufferViews": [{"buffer": 0, "byteLength": 36}], "buffers": [{"byteLength": 36}]}
        """.utf8)
        while json.count % 4 != 0 { json.append(0x20) }
        let file = Data("glTF".utf8) + Data(count: 8) + chunk(0x4E4F_534A, json) + chunk(0x004E_4942, corners.withUnsafeBytes { Data($0) })
        XCTAssertEqual(GLTF(file, read: { _ in nil })?.parts.first?.positions, [[0, 0, 0], [1, 0, 0], [0, 1, 0]])
        for end in stride(from: 0, to: file.count, by: 7) { XCTAssertNil(GLTF(file.prefix(end), read: { _ in nil })) }
    }

    func testBrokenFilesGiveNothing() {
        XCTAssertNil(GLTF(Data(), read: { _ in nil }))
        XCTAssertNil(GLTF(Data("{}".utf8), read: { _ in nil }))
        let text = String(decoding: box(height: 1), as: UTF8.self)
        for (good, bad) in [("\"count\": 8", "\"count\": 9000000000000000000"), ("\"byteOffset\": 96", "\"byteOffset\": -96"), ("\"byteLength\": 96", "\"byteLength\": 9223372036854775807"), ("\"nodes\": [{\"mesh\": 0}]", "\"nodes\": [{\"mesh\": 7, \"children\": [0, 9]}]")] {
            XCTAssertTrue(text.contains(good))
            XCTAssertNil(GLTF(Data(text.replacingOccurrences(of: good, with: bad).utf8), read: { _ in nil }), bad)
        }
    }

    /// Two boxes on top of each other. In their files they stand along `up`.
    func testStandsPartsUpUnlessTheyAlreadyAre() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("robotlook-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let text = """
        <robot name="r"><link name="a"><visual><geometry><mesh filename="a.gltf" scale="1 1 2"/></geometry></visual></link>
        <link name="b"><visual><geometry><mesh filename="a.gltf"/></geometry></visual></link>
        <joint name="j" type="fixed"><parent link="a"/><child link="b"/><origin xyz="0 0 2"/></joint></robot>
        """
        for (turn, finding) in [("", false), (", \"rotation\": [0.7071068, 0, 0, 0.7071068]", true)] {
            try box(height: 1, node: turn).write(to: work.appendingPathComponent("a.gltf"))
            let scene = RobotScene(robot: try URDF.robot(from: Data(text.utf8)), file: work.appendingPathComponent("r.urdf"))
            XCTAssertLessThan(simd_distance(scene.bounds.min, [-0.1, 0, -0.2]), 0.11, turn)
            XCTAssertLessThan(simd_distance(scene.bounds.max, [0.1, 3, 0.2]), 0.11, turn)
            XCTAssertEqual(scene.findings.contains { $0.text.contains("Z up") }, finding)
        }
    }
}

final class ColladaTests: XCTestCase {
    /// A square made of one four-sided face, moved by its node, in centimeters.
    private func file(normals: Bool = false) -> Data {
        Data("""
        <?xml version="1.0"?><COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">
        <asset><unit name="cm" meter="0.01"/><up_axis>Y_UP</up_axis></asset>
        <library_effects><effect id="fx"><profile_COMMON><technique sid="common"><lambert><diffuse><color>1 0.5 0 1</color></diffuse></lambert></technique></profile_COMMON></effect></library_effects>
        <library_materials><material id="paint"><instance_effect url="#fx"/></material></library_materials>
        <library_geometries><geometry id="g"><mesh>
          <source id="p"><float_array id="pa" count="12">0 0 0 1 0 0 1 1 0 0 1 0</float_array><technique_common><accessor source="#pa" count="4" stride="3"/></technique_common></source>
          <vertices id="v"><input semantic="POSITION" source="#p"/></vertices>
          <polylist material="m" count="2"><input semantic="VERTEX" source="#v" offset="0"/><vcount>4 3</vcount><p>0 1 2 3 0 1 99</p></polylist>
        </mesh></geometry></library_geometries>
        <library_visual_scenes><visual_scene id="s"><node><translate>0 0 5</translate><scale>2 2 2</scale>
          <instance_geometry url="#g"><bind_material><technique_common><instance_material symbol="m" target="#paint"/></technique_common></bind_material></instance_geometry></node></visual_scene></library_visual_scenes>
        <scene><instance_visual_scene url="#s"/></scene></COLLADA>
        """.utf8)
    }

    func testReadsFacesColorsUnitAndPlace() throws {
        let file = try XCTUnwrap(Collada(file()))
        XCTAssertEqual(file.unit, 0.01)
        let part = try XCTUnwrap(file.parts.first)
        XCTAssertEqual(part.positions.count, 6, "the square, without the face that names a corner that isn't there")
        XCTAssertEqual(part.normals, Array(repeating: [0, 0, 1], count: 6))
        XCTAssertEqual(part.paint.color, [1, 0.5, 0, 1])
        XCTAssertEqual(part.transform * SIMD4(1, 1, 0, 1), [2, 2, 5, 1])
    }

    func testIdsUsedAgainInEveryMesh() throws {
        var text = String(decoding: file(), as: UTF8.self)
        let mesh = text[text.range(of: "<geometry id")!.lowerBound..<text.range(of: "</library_geometries>")!.lowerBound]
        let second = mesh.replacingOccurrences(of: "id=\"g\"", with: "id=\"g2\"").replacingOccurrences(of: "0 0 0 1 0 0 1 1 0 0 1 0", with: "0 0 9 1 0 9 1 1 9 0 1 9")
        text = text.replacingOccurrences(of: "</library_geometries>", with: second + "</library_geometries>")
            .replacingOccurrences(of: "<instance_geometry url=\"#g\">", with: "<instance_geometry url=\"#g2\"/><instance_geometry url=\"#g\">")
        XCTAssertEqual(try XCTUnwrap(Collada(Data(text.utf8))).parts.map { $0.positions[0].z }, [9, 0])
    }

    func testIdsSharedByANodeAndItsScene() {
        let text = String(decoding: file(), as: UTF8.self).replacingOccurrences(of: "<visual_scene id=\"s\"><node>", with: "<visual_scene id=\"s\"><node id=\"s\">")
        XCTAssertEqual(Collada(Data(text.utf8))?.parts.count, 1)
    }

    func testBrokenFilesGiveNothing() {
        XCTAssertNil(Collada(Data()))
        XCTAssertNil(Collada(Data("<COLLADA/>".utf8)))
        XCTAssertNil(Collada(file().prefix(900)))
        for (good, bad) in [("offset=\"0\"", "offset=\"9223372036854775807\""), ("offset=\"0\"", "offset=\"-3\""), ("<vcount>4 3", "<vcount>4 9223372036854775807"), ("count=\"4\" stride=\"3\"", "count=\"4\" stride=\"9223372036854775807\"")] {
            let text = String(decoding: file(), as: UTF8.self)
            XCTAssertTrue(text.contains(good))
            _ = Collada(Data(text.replacingOccurrences(of: good, with: bad).utf8))
        }
    }
}
