import SceneKit
import XCTest
@testable import RobotKit

final class ContactsTests: XCTestCase {
    private struct Numbers: RandomNumberGenerator {
        var state: UInt64 = 7
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ (state >> 29) }
    }

    /// Two boxes are apart exactly when one of 15 directions separates them, which is a different way to find out.
    func testBoxesAgreeWithSeparatingAxes() {
        var random = Numbers(), seen = [0, 0]
        func number(_ range: ClosedRange<Float>) -> Float { Float.random(in: range, using: &random) }
        func box() -> (Contacts.Solid, simd_float3x3, SIMD3<Float>, SIMD3<Float>) {
            let half = SIMD3(number(0.02...0.6), number(0.02...0.6), number(0.02...0.6)), place = SIMD3(number(-1...1), number(-1...1), number(-1...1))
            let turn = simd_quatf(angle: number(0...6), axis: simd_normalize([number(-1...1), number(-1...1), number(0.1...1)]))
            var m = simd_float4x4(turn); m.columns.3 = SIMD4(place, 1)
            let corners = (0..<8).map { half * SIMD3<Float>($0 & 1 == 0 ? 1 : -1, $0 & 2 == 0 ? 1 : -1, $0 & 4 == 0 ? 1 : -1) }
            return (Contacts.Solid(points: corners).moved(by: m), simd_float3x3(turn), half, place)
        }
        for _ in 0..<4000 {
            let (a, ra, ha, pa) = box(), (b, rb, hb, pb) = box()
            let own = [ra.columns.0, ra.columns.1, ra.columns.2], other = [rb.columns.0, rb.columns.1, rb.columns.2]
            var gap = -Float.infinity
            for axis in own + other + own.flatMap({ x in other.map { simd_cross(x, $0) } }) where simd_length(axis) > 1e-3 {
                let d = simd_normalize(axis)
                func reach(_ axes: [SIMD3<Float>], _ half: SIMD3<Float>) -> Float { (0..<3).reduce(0) { $0 + abs(simd_dot(axes[$1], d)) * half[$1] } }
                gap = max(gap, abs(simd_dot(pb - pa, d)) - reach(own, ha) - reach(other, hb))
            }
            guard abs(gap) > 1e-4 else { continue }
            seen[gap < 0 ? 0 : 1] += 1
            XCTAssertEqual(Contacts.overlap(a, b), gap < 0, "gap \(gap)")
        }
        XCTAssertGreaterThan(seen.min()!, 500)
    }

    func testRoundSolids() {
        func capsule(_ x: Float) -> Contacts.Solid { Contacts.Solid(points: [[x, 1, 0], [x, -1, 0]], radius: 0.1) }
        XCTAssertTrue(Contacts.overlap(capsule(0), capsule(0.19)))
        XCTAssertFalse(Contacts.overlap(capsule(0), capsule(0.21)))
        XCTAssertTrue(Contacts.overlap(Contacts.Solid(points: [.zero], radius: 0.5), Contacts.Solid(points: [[0.3, 0.3, 0.3]], radius: 0.05)))
        XCTAssertFalse(Contacts.overlap(Contacts.Solid(points: [.zero], radius: 0.5), Contacts.Solid(points: [[0.4, 0.4, 0.4]], radius: 0.05)))
    }

    /// Two tubes in each other don't touch, although their hulls do, until one is moved aside.
    func testHollowShapesOnlyMeetAtTheirSurfaces() {
        func tube(_ radius: Float) -> Surface {
            Surface(corners: (0..<64).flatMap { i -> [SIMD3<Float>] in
                func edge(_ i: Int, _ z: Float) -> SIMD3<Float> { let turn = Float(i) / 64 * 2 * .pi; return [cos(turn) * radius, sin(turn) * radius, z] }
                return [edge(i, -1), edge(i + 1, -1), edge(i, 1), edge(i + 1, -1), edge(i + 1, 1), edge(i, 1)]
            })
        }
        let thin = tube(0.1), wide = tube(0.3)
        func shift(_ x: Float, _ angle: Float = 0) -> simd_float4x4 { var m = simd_float4x4(simd_quatf(angle: angle, axis: [0, 1, 0])); m.columns.3 = [x, 0, 0, 1]; return m }
        XCTAssertFalse(wide.crosses(thin, shift(0)))
        XCTAssertFalse(wide.crosses(thin, shift(0.19)))
        XCTAssertTrue(wide.crosses(thin, shift(0.21)))
        XCTAssertFalse(wide.crosses(thin, shift(0.41)))
        XCTAssertTrue(wide.crosses(thin, shift(0, 0.5)))
        XCTAssertTrue(thin.crosses(wide, shift(-0.21)))
    }

    /// An upper arm and a forearm on a post, with a wheel that is drawn into the post.
    @MainActor private func scene() async throws -> RobotScene {
        func link(_ name: String, _ size: String, _ place: String) -> String {
            let shape = "<origin xyz=\"\(place)\"/><geometry><box size=\"\(size)\"/></geometry>"
            return "<link name=\"\(name)\"><visual>\(shape)</visual><collision>\(shape)</collision></link>"
        }
        func joint(_ name: String, _ parent: String, _ child: String, _ place: String, _ kind: String = "continuous") -> String {
            "<joint name=\"\(name)\" type=\"\(kind)\"><parent link=\"\(parent)\"/><child link=\"\(child)\"/><origin xyz=\"\(place)\"/><axis xyz=\"0 1 0\"/></joint>"
        }
        let text = "<robot name=\"arm\">" + link("post", "0.4 0.4 1", "0 0 0.5") + link("upper", "1 0.1 0.1", "0.5 0 0") + link("fore", "0.8 0.1 0.1", "0.45 0 0") + link("tip", "0.1 0.1 0.1", "0 0 0")
            + link("wheel", "0.3 0.3 0.1", "0 0 0") + joint("shoulder", "post", "upper", "0 0 0.9") + joint("elbow", "upper", "fore", "1 0 0") + joint("mount", "fore", "tip", "0.85 0 0", "fixed")
            + joint("a", "upper", "hub", "0 0 0") + "<link name=\"hub\"/>" + joint("b", "hub", "wheel", "0 0 -0.5") + "</robot>"
        let scene = RobotScene(robot: try URDF.robot(from: Data(text.utf8)), file: URL(fileURLWithPath: "/arm.urdf"))
        await scene.prepareCollisions()
        return scene
    }

    @MainActor func testFoldedArmHitsThePost() async throws {
        let scene = try await scene(), paint = { scene.collisionShapes(of: "post")[0].geometry }, before = paint()
        scene.pose(["elbow": 2.9])
        XCTAssertEqual(scene.colliding, [], "nobody asked")
        scene.findsCollisions = true
        XCTAssertEqual(scene.colliding.map { [$0.a, $0.b] }, [["post", "fore"], ["post", "tip"]])
        XCTAssertFalse(paint() === before)
        scene.selected = "post"
        scene.pose([:])
        XCTAssertEqual(scene.colliding, [])
        XCTAssertFalse(paint() === before, "still selected")
        scene.selected = nil
        XCTAssertTrue(paint() === before)
    }
}
