import AppKit
import SceneKit

/// Shows a robot. Drag to turn it, scroll or pinch to come closer. A selected part moves when it is dragged.
public final class RobotView: SCNView {
    public private(set) var robot: RobotScene?
    /// Called with the link under a click, or nil for the space around the robot.
    public var onSelect: ((String?) -> Void)?
    /// Called while the selected part is dragged, or any part with ⌥, with its joint and how far to move it.
    public var onDrag: ((Robot.Joint, Double) -> Void)?

    public override init(frame: NSRect, options: [String: Any]? = nil) {
        super.init(frame: frame, options: options)
        antialiasingMode = .multisampling4X
        allowsCameraControl = true
        defaultCameraController.interactionMode = .orbitTurntable
        defaultCameraController.inertiaEnabled = true
        setAccessibilityRole(.image)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// `keepsView` leaves the camera where it is, for a file that only changed a little.
    public func show(_ robot: RobotScene, keepsView: Bool = false) {
        let old = keepsView ? pointOfView : nil
        self.robot = robot
        scene = robot.scene
        paintBackdrop()
        setAccessibilityLabel("3D model of \(robot.robot.name)")
        if let old { pointOfView = old; aim() } else { fit() }
    }

    /// Puts the whole robot back in the picture.
    public func fit() {
        guard let robot else { return }
        let aspect = bounds.height > 0 ? Float(bounds.width / bounds.height) : 1.5
        fitted = true
        pointOfView = robot.camera(aspect: aspect)
        aim()
    }

    private func aim() {
        guard let robot else { return }
        defaultCameraController.pointOfView = pointOfView
        defaultCameraController.target = SCNVector3(robot.center)
    }

    /// True until the person turns the robot, so a resized window keeps all of it visible.
    private var fitted = true

    public override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if fitted, robot != nil, size.width > 1, size.height > 1 { fit() }
    }

    private struct Grip { var link: String, joint: Robot.Joint, point: SIMD4<Float>, last: CGPoint }
    private var grip: Grip?
    private var pressed: CGPoint?

    public override func mouseDown(with event: NSEvent) {
        let place = convert(event.locationInWindow, from: nil), isQuick = event.modifierFlags.contains(.option)
        pressed = nil
        if event.clickCount == 2, !isQuick { return fit() }
        if let grip = handle(at: place, isQuick: isQuick) {
            self.grip = grip
            NSCursor.closedHand.set()
            if isQuick { onSelect?(grip.link) } else { pressed = place }
            return
        }
        pressed = place
        super.mouseDown(with: event)
    }

    /// The part to hold at a place: the selected one with all that is fixed to it, or any when `isQuick`.
    private func handle(at place: CGPoint, isQuick: Bool) -> Grip? {
        guard onDrag != nil, let robot else { return nil }
        let chosen = robot.selected.flatMap { robot.control(moving: $0) }
        guard isQuick || chosen != nil, let hit = part(at: place), let joint = robot.control(moving: hit.link), let node = robot.links[hit.link],
              isQuick || joint.name == chosen?.name else { return nil }
        // Remembers the point in the link's own axes, so it goes along with the link.
        return Grip(link: hit.link, joint: joint, point: node.simdWorldTransform.inverse * SIMD4(hit.point, 1), last: place)
    }

    // A hand shows what can be dragged.
    private var showsHand = false

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        // Something else may lie over the robot, like the card of a part.
        let isOnTop = window?.contentView?.hitTest(event.locationInWindow)?.isDescendant(of: self) == true
        let holds = isOnTop && handle(at: convert(event.locationInWindow, from: nil), isQuick: event.modifierFlags.contains(.option)) != nil
        if holds { NSCursor.openHand.set() } else if showsHand { NSCursor.arrow.set() }
        showsHand = holds
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if showsHand, grip == nil { NSCursor.arrow.set(); showsHand = false }
    }

    public override func mouseDragged(with event: NSEvent) {
        guard var grip else {
            let place = convert(event.locationInWindow, from: nil)
            if let from = pressed, hypot(place.x - from.x, place.y - from.y) > 3 { pressed = nil; fitted = false }
            return super.mouseDragged(with: event)
        }
        guard let robot, let node = robot.links[grip.link] else { return }
        let place = convert(event.locationInWindow, from: nil)
        // A click with a slightly shaking hand moves nothing.
        if let from = pressed { if hypot(place.x - from.x, place.y - from.y) > 3 { pressed = nil } else { return } }
        let p = node.simdWorldTransform * grip.point, point = SIMD3(p.x, p.y, p.z)
        // How far the held point goes on the screen for a small step of the joint, and from that the step that keeps it under the pointer.
        let step: Float = 0.01, a = projectPoint(SCNVector3(point)), b = projectPoint(SCNVector3(point + robot.drift(of: point, by: grip.joint) * step))
        let way = SIMD2(Double(b.x - a.x), Double(b.y - a.y)) / Double(step), length = simd_length_squared(way)
        let moved = SIMD2(place.x - grip.last.x, place.y - grip.last.y)
        grip.last = place
        self.grip = grip
        // Seen along its path the point hardly moves on the screen, which would turn a small drag into a leap.
        // So it counts as moving at least at a third of the speed it would have when seen from the side.
        let side = pointOfView?.simdWorldRight ?? [1, 0, 0], c = projectPoint(SCNVector3(point + side * step))
        let scale = hypot(Double(c.x - a.x), Double(c.y - a.y)) / Double(step), full = Double(simd_length(robot.drift(of: point, by: grip.joint))) * scale
        let steady = pow(max(full / 3, 16), 2)
        if length > 0 { onDrag?(grip.joint, simd_dot(moved, way) / max(length, steady)) }
    }

    public override func mouseUp(with event: NSEvent) {
        if let place = pressed { onSelect?(part(at: place)?.link) }
        pressed = nil
        if grip != nil { grip = nil; showsHand = true; return NSCursor.openHand.set() }
        super.mouseUp(with: event)
    }

    private func part(at place: CGPoint) -> (link: String, point: SIMD3<Float>)? {
        let options: [SCNHitTestOption: Any] = [.searchMode: SCNHitTestSearchMode.closest.rawValue, .categoryBitMask: 1, .backFaceCulling: false]
        guard let robot, let hit = hitTest(place, options: options).first, let link = robot.link(holding: hit.node) else { return nil }
        return (link, hit.simdWorldCoordinates)
    }

    public override func scrollWheel(with event: NSEvent) { fitted = false; super.scrollWheel(with: event) }
    public override func magnify(with event: NSEvent) { fitted = false; super.magnify(with: event) }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paintBackdrop()
    }

    private func paintBackdrop() {
        scene?.background.contents = Look.backdrop(dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
    }
}

extension Robot {
    /// "43 moving joints · 53 links · 34.1 kg"
    public var summary: String {
        func count(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }
        var parts = [count(controls.count, "moving joint"), count(links.count, "link")]
        if mass > 0 { parts.append(Self.weight(mass)) }
        return parts.joined(separator: " · ")
    }

    /// "34.1 kg", "0.60 kg" or "74 g"
    public static func weight(_ mass: Double) -> String {
        if mass != 0, abs(mass) < 0.1 { return (mass * 1000).formatted(.number.precision(.significantDigits(1...3))) + " g" }
        return mass.formatted(.number.precision(.fractionLength(abs(mass) < 10 ? 2 : 1))) + " kg"
    }
}

extension RobotScene {
    /// The robot's numbers and how tall it stands.
    public var summary: String {
        let height = bounds.max.y - bounds.min.y
        let tall = height < 1 ? (height * 100).formatted(.number.precision(.significantDigits(1...3))) + " cm" : height.formatted(.number.precision(.fractionLength(2))) + " m"
        return robot.summary + " · \(tall) tall"
    }

    /// What to tell the person about parts that couldn't be drawn. Nil when all are there.
    public var warning: String? {
        guard let first = missing.first else { return robot.omissions.first }
        let name = (first as NSString).lastPathComponent
        return missing.count == 1 ? "Can’t find or read \(name)" : "Can’t find or read \(missing.count) parts, such as \(name)"
    }

    /// The settings that were filled in for the person, because the template has none of its own.
    public var assumption: String? {
        let changed = robot.arguments.filter { $0.value != $0.standard }
        return changed.isEmpty ? nil : "Shown with " + changed.map { "\($0.name) = \($0.value)" }.joined(separator: ", ") + ". Open it to choose another."
    }
}
