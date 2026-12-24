import AppKit
import SceneKit
import simd

/// What can be drawn over a robot: the axes of its links, where its weight is and the boxes that match its inertia.
public struct Marks: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let axes = Marks(rawValue: 1), mass = Marks(rawValue: 2), inertia = Marks(rawValue: 4)
}

final class Overlays {
    /// Keeps clicks from landing on marks and on the floor.
    static let category = 2

    private var nodes: [Marks.RawValue: [SCNNode]] = [:]
    private var whole: SCNNode?, plumb: SCNNode?

    /// Draws each kind when it is wanted for the first time.
    func show(_ marks: Marks, on robot: RobotScene) {
        for kind in [Marks.axes, .mass, .inertia] {
            if marks.contains(kind), nodes[kind.rawValue] == nil {
                nodes[kind.rawValue] = kind == .axes ? axes(robot) : kind == .mass ? masses(robot) : boxes(robot)
                follow(robot)
            }
            nodes[kind.rawValue]?.forEach { $0.isHidden = !marks.contains(kind) }
        }
    }

    /// The center of the whole robot moves with every joint.
    func follow(_ robot: RobotScene) {
        guard let whole, let plumb, let center = robot.centerOfMass else { return }
        whole.simdPosition = center
        let floor = robot.bounds.min.y, height = max(center.y - floor, 0)
        plumb.simdPosition = [center.x, floor + height / 2, center.z]
        (plumb.geometry as? SCNCylinder)?.height = CGFloat(height)
    }

    private func axes(_ robot: RobotScene) -> [SCNNode] {
        let length = CGFloat(robot.radius) * 0.13, colors: [NSColor] = [.systemRed, .systemGreen, .systemBlue]
        let geometry = colors.map { color in
            let cylinder = SCNCylinder(radius: length * 0.035, height: length)
            cylinder.materials = [paint(color)]
            return cylinder
        }
        return robot.links.values.map { link in
            let frame = SCNNode()
            for (i, direction) in [SIMD3<Float>(1, 0, 0), [0, 1, 0], [0, 0, 1]].enumerated() {
                let axis = SCNNode(geometry: geometry[i])
                axis.simdOrientation = simd_quatf(from: [0, 1, 0], to: direction)
                axis.simdPosition = direction * Float(length / 2)
                finish(axis)
                frame.addChildNode(axis)
            }
            link.addChildNode(frame)
            return frame
        }
    }

    /// A ball at the center of mass of each link, larger for heavier ones, and one for the whole robot above its place on the floor.
    private func masses(_ robot: RobotScene) -> [SCNNode] {
        let total = robot.robot.mass, material = paint(NSColor.systemYellow.withAlphaComponent(0.75))
        guard total > 0 else { return [] }
        var result: [SCNNode] = []
        for link in robot.robot.links {
            guard let inertia = link.inertia, inertia.mass > 0, let node = robot.links[link.name] else { continue }
            let ball = SCNSphere(radius: CGFloat(robot.radius) * 0.1 * CGFloat(cbrt(inertia.mass / total)))
            ball.segmentCount = 24
            ball.materials = [material]
            let mark = SCNNode(geometry: ball)
            mark.simdPosition = SIMD3(inertia.origin.columns.3.x, inertia.origin.columns.3.y, inertia.origin.columns.3.z)
            finish(mark)
            node.addChildNode(mark)
            result.append(mark)
        }
        let ball = SCNNode(geometry: SCNSphere(radius: CGFloat(robot.radius) * 0.035)), line = SCNNode(geometry: SCNCylinder(radius: CGFloat(robot.radius) * 0.005, height: 1))
        for node in [ball, line] {
            node.geometry?.materials = [paint(.systemPink)]
            finish(node)
            node.renderingOrder = 102
            robot.scene.rootNode.addChildNode(node)
        }
        (whole, plumb) = (ball, line)
        return result + [ball, line]
    }

    private func boxes(_ robot: RobotScene) -> [SCNNode] {
        let material = paint(NSColor.systemPurple.withAlphaComponent(0.4))
        return robot.robot.links.compactMap { link in
            guard let inertia = link.inertia, let size = inertia.box, let node = robot.links[link.name] else { return nil }
            let box = SCNBox(width: size.x, height: size.y, length: size.z, chamferRadius: 0)
            box.materials = [material]
            let mark = SCNNode(geometry: box)
            var axes = inertia.principal.axes
            // A mirrored set of axes isn't a rotation.
            if axes.determinant < 0 { axes[2] = -axes[2] }
            let turn = simd_float3x3(SIMD3<Float>(axes[0]), SIMD3<Float>(axes[1]), SIMD3<Float>(axes[2]))
            mark.simdTransform = inertia.origin * simd_float4x4(simd_quatf(turn))
            finish(mark)
            node.addChildNode(mark)
            return mark
        }
    }

    private func paint(_ color: NSColor) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = color.withAlphaComponent(1)
        material.transparency = color.alphaComponent
        material.readsFromDepthBuffer = false
        material.writesToDepthBuffer = false
        return material
    }

    private func finish(_ node: SCNNode) {
        node.renderingOrder = 101
        node.castsShadow = false
        node.categoryBitMask = Self.category
    }
}

extension RobotScene {
    public func show(_ marks: Marks) { overlays.show(marks, on: self) }

    /// The center of mass of the whole robot in its present pose.
    public var centerOfMass: SIMD3<Float>? {
        var sum = SIMD3<Float>.zero, total: Float = 0
        for link in robot.links {
            guard let inertia = link.inertia, inertia.mass > 0, let node = links[link.name] else { continue }
            let place = (node.simdWorldTransform * inertia.origin).columns.3, mass = Float(inertia.mass)
            sum += SIMD3(place.x, place.y, place.z) * mass
            total += mass
        }
        return total > 0 ? sum / total : nil
    }
}
