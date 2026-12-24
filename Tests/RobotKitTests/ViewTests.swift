import SceneKit
import XCTest
@testable import RobotKit

@MainActor final class ViewTests: XCTestCase {
    private let text = """
    <robot name="arm">
      <link name="base"><visual><geometry><box size="0.2 0.2 0.2"/></geometry></visual></link>
      <link name="arm"><visual><origin xyz="0 0.5 0"/><geometry><box size="0.1 1 0.1"/></geometry></visual></link>
      <joint name="turn" type="revolute"><parent link="base"/><child link="arm"/><axis xyz="1 0 0"/><limit lower="-3" upper="3"/></joint>
    </robot>
    """

    private func open() throws -> (RobotView, RobotScene, NSWindow) {
        let scene = RobotScene(robot: try URDF.robot(from: Data(text.utf8)), file: URL(fileURLWithPath: "/arm.urdf"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = RobotView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = view
        view.show(scene)
        return (view, scene, window)
    }

    /// Where a point of the arm is in the window.
    private func place(_ point: SIMD3<Float>, _ view: RobotView, _ scene: RobotScene) throws -> CGPoint {
        let node = try XCTUnwrap(scene.links["arm"]), p = view.projectPoint(SCNVector3(node.simdConvertPosition(point, to: nil)))
        return CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
    }

    private func event(_ type: NSEvent.EventType, _ at: CGPoint, _ window: NSWindow, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func testClickTellsThePart() throws {
        let (view, scene, window) = try open()
        var clicks: [String?] = []
        view.onSelect = { clicks.append($0) }
        let arm = try place([0, 0.9, 0], view, scene)
        for spot in [arm, CGPoint(x: 5, y: 595)] {
            view.mouseDown(with: try event(.leftMouseDown, spot, window))
            view.mouseUp(with: try event(.leftMouseUp, spot, window))
        }
        XCTAssertEqual(clicks, ["arm", nil])
    }

    func testDraggedPartStaysUnderThePointer() throws {
        let (view, scene, window) = try open()
        var value = 0.0
        view.onDrag = { joint, step in value += step; scene.pose([joint.name: value]) }
        // The front of the arm's end, which is what a click there hits.
        let held = SIMD3<Float>(0.05, 0.9, 0), from = try place(held, view, scene)
        view.mouseDown(with: try event(.leftMouseDown, from, window, .option))
        for i in 1...20 { view.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: from.x, y: from.y + CGFloat(i) * 4), window, .option)) }
        let now = try place(held, view, scene)
        view.mouseUp(with: try event(.leftMouseUp, now, window, .option))
        XCTAssertGreaterThan(value, 0.1)
        XCTAssertEqual(now.y, from.y + 80, accuracy: 12)
    }

    /// After a click a part can be dragged as it is, without a key.
    func testSelectedPartCanBeDragged() throws {
        let (view, scene, window) = try open()
        var value = 0.0, clicks: [String?] = []
        view.onDrag = { joint, step in value += step; scene.pose([joint.name: value]) }
        view.onSelect = { clicks.append($0); scene.selected = $0 }
        let held = SIMD3<Float>(0.05, 0.9, 0), from = try place(held, view, scene)
        func drag(_ steps: Int) throws {
            view.mouseDown(with: try event(.leftMouseDown, from, window))
            for i in 0..<steps { view.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: from.x, y: from.y + CGFloat(i + 1) * 4), window)) }
            view.mouseUp(with: try event(.leftMouseUp, from, window))
        }
        try drag(20)
        XCTAssertEqual(value, 0, "a part that isn't selected stays, the robot turns instead")
        view.fit()
        try drag(0)
        XCTAssertEqual(clicks, ["arm"])
        try drag(20)
        XCTAssertEqual(try place(held, view, scene).y, from.y + 80, accuracy: 12)
        XCTAssertEqual(clicks, ["arm"], "a drag isn't a click")
    }

    /// Close to the joint the same drag has to turn the arm more.
    func testPartHeldNearItsJointFollowsToo() throws {
        let (view, scene, window) = try open()
        var value = 0.0
        view.onDrag = { joint, step in value += step; scene.pose([joint.name: value]) }
        let held = SIMD3<Float>(0.05, 0.16, 0), from = try place(held, view, scene)
        view.mouseDown(with: try event(.leftMouseDown, from, window, .option))
        for i in 1...12 { view.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: from.x, y: from.y + CGFloat(i) * 2), window, .option)) }
        XCTAssertEqual(try place(held, view, scene).y, from.y + 24, accuracy: 6)
    }

    /// Seen from the end of its path, a part must not jump when it is dragged a little.
    func testPartMovingTowardsTheCameraDoesNotLeap() throws {
        let (view, scene, window) = try open()
        var value = Double.pi / 2
        scene.pose(["turn": value])
        view.onDrag = { joint, step in value += step; scene.pose([joint.name: value]) }
        let held = SIMD3<Float>(0.05, 0.9, 0), from = try place(held, view, scene)
        view.mouseDown(with: try event(.leftMouseDown, from, window, .option))
        view.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: from.x + 6, y: from.y + 6), window, .option))
        XCTAssertLessThan(abs(value - .pi / 2), 0.15)
    }

    func testDragIsNotAClick() throws {
        let (view, _, window) = try open()
        view.onSelect = { _ in XCTFail("a drag isn't a click") }
        let start = CGPoint(x: 400, y: 300)
        view.mouseDown(with: try event(.leftMouseDown, start, window))
        for i in 1...10 { view.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: start.x + CGFloat(i) * 10, y: start.y), window)) }
        view.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 500, y: 300), window))
    }
}
