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

    func testBrokenFilesGiveNothing() {
        XCTAssertNil(Collada(Data()))
        XCTAssertNil(Collada(Data("<COLLADA/>".utf8)))
        XCTAssertNil(Collada(file().prefix(900)))
    }
}
