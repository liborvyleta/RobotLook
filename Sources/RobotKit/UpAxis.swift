import SceneKit
import simd

/// glTF files have Y up and robots have Z up, so RViz and Drake stand the parts of a robot up. Some robots were made for programs that leave
/// them as they are, though, NASA's Mars rovers among them. Nothing in the files says which kind it is, only one of the two fits together.
enum UpAxis {
    static let turn = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])

    /// Whether the robot only fits together with the parts left as they are in their files. `boxes` are around them, in the file's axes.
    static func isZ(in robot: Robot, _ boxes: [String: Box], others: (Robot.Shape) -> Box?) -> Bool {
        func misfit(_ turn: simd_quatf) -> Float {
            var total: Float = 0
            for link in robot.links {
                var part = Box(), rough = Box()
                for shape in link.visuals {
                    guard case .mesh(let file, let scale) = shape.geometry, let box = boxes[file] else { continue }
                    part.add(box, shape.origin * simd_float4x4(diagonal: SIMD4(scale, 1)) * simd_float4x4(turn))
                }
                guard !part.isEmpty, case let size = part.size.max(), size > 0 else { continue }
                // The shapes for collisions are around the same part.
                for shape in link.collisions { if let box = others(shape) { rough.add(box, shape.origin) } }
                if !rough.isEmpty { total += max(simd_abs(part.low - rough.low).max(), simd_abs(part.high - rough.high).max()) / size }
                // Joints are on the parts they hold together.
                var gaps = robot.joints.filter { $0.parent == link.name }.map { part.distance(to: SIMD3($0.origin.columns.3.x, $0.origin.columns.3.y, $0.origin.columns.3.z)) }
                let own = robot.joints.first { $0.child == link.name }
                if let own, own.kind == .revolute || own.kind == .continuous { gaps.append(part.distance(toLineAlong: own.axis)) } else { gaps.append(part.distance(to: .zero)) }
                total += gaps.reduce(0, +) / Float(gaps.count) / size
            }
            return total
        }
        return misfit(simd_quatf(angle: 0, axis: [1, 0, 0])) + 0.1 < misfit(turn)
    }
}

/// A box along the axes.
struct Box {
    var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
    var isEmpty: Bool { !(low.x <= high.x) }
    var size: SIMD3<Float> { high - low }

    init() {}
    init(half: SIMD3<Float>) { low = -half; high = half }

    /// Around everything in a node, in the axes the node is placed in.
    init(around node: SCNNode, in parent: SCNNode? = nil) {
        node.enumerateHierarchy { child, _ in
            guard let (a, b) = child.geometry?.boundingBox else { return }
            var box = Box()
            box.low = SIMD3(a); box.high = SIMD3(b)
            add(box, child.simdConvertTransform(matrix_identity_float4x4, to: parent))
        }
    }

    mutating func add(_ other: Box, _ transform: simd_float4x4) {
        guard !other.isEmpty else { return }
        for i in 0..<8 {
            let p = transform * SIMD4(i & 1 == 0 ? other.low.x : other.high.x, i & 2 == 0 ? other.low.y : other.high.y, i & 4 == 0 ? other.low.z : other.high.z, 1)
            low = simd_min(low, SIMD3(p.x, p.y, p.z)); high = simd_max(high, SIMD3(p.x, p.y, p.z))
        }
    }

    func distance(to point: SIMD3<Float>) -> Float { simd_length(simd_max(simd_max(low - point, point - high), .zero)) }

    /// From a line through the middle of the axes. The distance has one lowest place along it, so halving the search finds it.
    func distance(toLineAlong axis: SIMD3<Float>) -> Float {
        let reach = simd_length(simd_max(simd_abs(low), simd_abs(high)))
        var a = -reach, b = reach
        for _ in 0..<40 {
            let third = (b - a) / 3
            if distance(to: axis * (a + third)) < distance(to: axis * (b - third)) { b -= third } else { a += third }
        }
        return distance(to: axis * ((a + b) / 2))
    }
}
