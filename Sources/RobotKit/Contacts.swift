import SceneKit
import simd

/// Finds links that run into each other. Boxes, balls and cylinders are compared as solids, meshes by their surfaces.
final class Contacts: Sendable {
    typealias Pair = RobotScene.Collision

    /// A convex solid: the hull of some points, with a layer around it for round shapes.
    struct Solid {
        var points: [SIMD3<Float>]
        var radius: Float = 0
        private(set) var center = SIMD3<Float>.zero, reach: Float = 0

        init(points: [SIMD3<Float>], radius: Float = 0) {
            self.points = points
            self.radius = radius
            guard let first = points.first else { return }
            let box = points.reduce((first, first)) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
            center = (box.0 + box.1) / 2
            reach = points.reduce(0) { max($0, simd_distance($1, center)) } + radius
        }

        func moved(by m: simd_float4x4) -> Solid {
            var solid = self
            solid.points = points.map { m.place($0) }
            solid.center = m.place(center)
            return solid
        }

        /// The farthest point in a direction.
        func support(_ d: SIMD3<Float>) -> SIMD3<Float> {
            var best = points[0], far = simd_dot(best, d)
            for p in points.dropFirst() { let x = simd_dot(p, d); if x > far { (best, far) = (p, x) } }
            return radius > 0 ? best + simd_normalize(d) * radius : best
        }
    }

    /// What has to be read from the scene, which is quick. The rest can happen elsewhere.
    struct Plan: @unchecked Sendable {
        fileprivate var shapes: [(link: String, body: Int, rest: simd_float4x4, pieces: [(geometry: SCNGeometry, place: simd_float4x4)])] = []
        fileprivate var neighbors: Set<SIMD2<Int>> = []

        init(_ scene: RobotScene) {
            let robot = scene.robot, values = robot.values(for: [:])
            // Links that are fixed together are one body, and bodies that share a joint always touch there.
            var body = Dictionary(robot.links.enumerated().map { ($1.name, $0) }, uniquingKeysWith: { a, _ in a })
            for joint in robot.joints where !joint.moves {
                guard let old = body[joint.child], let new = body[joint.parent] else { continue }
                for (name, number) in body where number == old { body[name] = new }
            }
            for joint in robot.joints where joint.moves {
                guard let a = body[joint.parent], let b = body[joint.child] else { continue }
                neighbors.insert([min(a, b), max(a, b)])
            }
            let holders = Dictionary(robot.joints.map { ($0.child, $0) }, uniquingKeysWith: { a, _ in a })
            func rest(_ node: SCNNode) -> simd_float4x4 {
                guard let parent = node.parent, let name = node.name, let joint = holders[name] else { return matrix_identity_float4x4 }
                return rest(parent) * joint.origin * joint.motion(at: values[joint.name] ?? 0)
            }
            for link in robot.links {
                var pieces: [(SCNGeometry, simd_float4x4)] = []
                for shape in scene.collisionShapes(of: link.name) {
                    shape.enumerateHierarchy { node, _ in
                        if let geometry = node.geometry { pieces.append((geometry, node.simdConvertTransform(matrix_identity_float4x4, to: shape.parent))) }
                    }
                }
                if !pieces.isEmpty, let node = scene.links[link.name], let number = body[link.name] { shapes.append((link.name, number, rest(node), pieces)) }
            }
        }
    }

    private struct Piece { var hull: Solid, surface: Surface, isSolid: Bool }
    private struct Part { var link: String, pieces: [Piece] }
    private let parts: [Part]
    /// Pairs worth watching, as places in `parts`.
    private let pairs: [(Int, Int)]

    init(_ plan: Plan) {
        let all = plan.shapes.flatMap { shape in shape.pieces }
        var read = [Piece?](repeating: nil, count: all.count)
        read.withUnsafeMutableBufferPointer { slots in
            nonisolated(unsafe) let slots = slots, all = all
            DispatchQueue.concurrentPerform(iterations: all.count) { i in slots[i] = Self.piece(all[i].geometry, all[i].place) }
        }
        var next = 0
        let parts = plan.shapes.map { shape in
            defer { next += shape.pieces.count }
            return Part(link: shape.link, pieces: read[next..<(next + shape.pieces.count)].compactMap { $0 })
        }
        self.parts = parts
        pairs = parts.indices.flatMap { i in
            parts.indices.dropFirst(i + 1).compactMap { j in
                let a = plan.shapes[i], b = plan.shapes[j]
                guard a.body != b.body, !plan.neighbors.contains([min(a.body, b.body), max(a.body, b.body)]) else { return nil }
                // What overlaps already at rest is how the robot was drawn, not a crash.
                return Self.overlap(parts[i], parts[j], a.rest.inverse * b.rest) ? nil : (i, j)
            }
        }
    }

    /// The pairs of links that run into each other where the links are now.
    func overlapping(_ place: (String) -> simd_float4x4?) -> [Pair] {
        let places = parts.map { place($0.link) ?? matrix_identity_float4x4 }, back = places.map(\.inverse)
        return pairs.compactMap { i, j in
            Self.overlap(parts[i], parts[j], back[i] * places[j]) ? Pair(a: parts[i].link, b: parts[j].link) : nil
        }
    }

    /// `m` takes points of the second part to the first.
    private static func overlap(_ a: Part, _ b: Part, _ m: simd_float4x4) -> Bool {
        b.pieces.contains { y in
            let center = m.place(y.hull.center), near = a.pieces.filter { simd_distance($0.hull.center, center) < $0.hull.reach + y.hull.reach }
            guard !near.isEmpty else { return false }
            let hull = y.hull.moved(by: m)
            return near.contains { x in overlap(x.hull, hull) && (x.isSolid && y.isSolid || x.surface.crosses(y.surface, m)) }
        }
    }

    // MARK: Shapes

    private static func piece(_ geometry: SCNGeometry, _ place: simd_float4x4) -> Piece? {
        let corners = triangles(of: geometry).map { place.place($0) }, surface = Surface(corners: corners)
        var hull: Solid
        switch geometry {
        case let ball as SCNSphere: hull = Solid(points: [.zero], radius: Float(ball.radius))
        case let capsule as SCNCapsule:
            let half = Float(capsule.height / 2 - capsule.capRadius)
            hull = Solid(points: [[0, half, 0], [0, -half, 0]], radius: Float(capsule.capRadius))
        case let cylinder as SCNCylinder:
            let ring = (0..<32).map { Float($0) / 32 * 2 * .pi }, r = Float(cylinder.radius), half = Float(cylinder.height / 2)
            hull = Solid(points: ring.flatMap { [SIMD3(cos($0) * r, half, sin($0) * r), SIMD3(cos($0) * r, -half, sin($0) * r)] })
        case let box as SCNBox:
            let half = SIMD3(Float(box.width), Float(box.height), Float(box.length)) / 2
            hull = Solid(points: (0..<8).map { half * SIMD3($0 & 1 == 0 ? 1 : -1, $0 & 2 == 0 ? 1 : -1, $0 & 4 == 0 ? 1 : -1) })
        default:
            let points = outermost(corners)
            guard !points.isEmpty else { return nil }
            // The layer makes up for what lies between the chosen directions.
            hull = Solid(points: points)
            hull = Solid(points: points, radius: hull.reach * 0.015)
            return Piece(hull: hull, surface: surface, isSolid: false)
        }
        return Piece(hull: hull.moved(by: place), surface: surface, isSolid: true)
    }

    /// Three corners for each triangle.
    private static func triangles(of geometry: SCNGeometry) -> [SIMD3<Float>] {
        guard let source = geometry.sources(for: .vertex).first, source.usesFloatComponents, source.bytesPerComponent == 4, source.componentsPerVector >= 3 else { return [] }
        let points: [SIMD3<Float>] = source.data.withUnsafeBytes { bytes in
            (0..<source.vectorCount).map { i in
                let at = source.dataOffset + i * source.dataStride
                return SIMD3(bytes.loadUnaligned(fromByteOffset: at, as: Float.self), bytes.loadUnaligned(fromByteOffset: at + 4, as: Float.self), bytes.loadUnaligned(fromByteOffset: at + 8, as: Float.self))
            }
        }
        var result: [SIMD3<Float>] = []
        for element in geometry.elements where element.primitiveType == .triangles || element.primitiveType == .triangleStrip {
            let isStrip = element.primitiveType == .triangleStrip, size = element.bytesPerIndex, count = isStrip ? element.primitiveCount + 2 : element.primitiveCount * 3
            let order: [Int] = element.data.withUnsafeBytes { bytes in
                guard size > 0 else { return Array(0..<count) }
                return (0..<min(count, bytes.count / size)).map { i in
                    size == 4 ? Int(bytes.loadUnaligned(fromByteOffset: 4 * i, as: UInt32.self)) : size == 2 ? Int(bytes.loadUnaligned(fromByteOffset: 2 * i, as: UInt16.self)) : Int(bytes[i])
                }
            }
            result.reserveCapacity(result.count + 3 * element.primitiveCount)
            for t in stride(from: 0, to: order.count - 2, by: isStrip ? 1 : 3) {
                guard max(order[t], order[t + 1], order[t + 2]) < points.count else { continue }
                let corners = [points[order[t]], points[order[t + 1]], points[order[t + 2]]]
                if corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) { result += corners }
            }
        }
        return result
    }

    /// The corners farthest out in many directions, which stand for the whole hull.
    private static func outermost(_ corners: [SIMD3<Float>]) -> [SIMD3<Float>] {
        guard corners.count > directions.count else { return corners }
        var best = [Int](repeating: 0, count: directions.count)
        corners.withUnsafeBufferPointer { corners in
            directions.withUnsafeBufferPointer { directions in
                for k in directions.indices {
                    let d = directions[k]
                    var far = -Float.infinity
                    for i in corners.indices { let x = simd_dot(corners[i], d); if x > far { far = x; best[k] = i } }
                }
            }
        }
        return Set(best).map { corners[$0] }
    }

    /// Spread evenly over a sphere.
    private static let directions: [SIMD3<Float>] = (0..<162).map { i in
        let y = 1 - 2 * (Float(i) + 0.5) / 162, r = (1 - y * y).squareRoot(), turn = Float(i) * 2.399963
        return [cos(turn) * r, y, sin(turn) * r]
    }

    // MARK: Two solids

    /// Whether two solids share some space, by the algorithm of Gilbert, Johnson and Keerthi:
    /// they do when the origin lies inside the set of all differences of their points.
    static func overlap(_ a: Solid, _ b: Solid) -> Bool {
        func difference(_ d: SIMD3<Float>) -> SIMD3<Double> { SIMD3<Double>(a.support(d)) - SIMD3<Double>(b.support(-d)) }
        var way = SIMD3<Double>(b.center - a.center)
        if simd_length_squared(way) < 1e-18 { return true }
        // From one to four corners of a simplex that closes in on the origin, the newest first.
        var corners = [difference(SIMD3<Float>(simd_normalize(way)))]
        way = -corners[0]
        for _ in 0..<48 {
            guard simd_length_squared(way) > 1e-24 else { return true }
            way = simd_normalize(way)
            let next = difference(SIMD3<Float>(way))
            // Nothing lies beyond the origin in this direction, so there is a gap.
            if simd_dot(next, way) <= 1e-7 { return false }
            corners.insert(next, at: 0)
            if closeIn(&corners, &way) { return true }
        }
        return false
    }

    /// Keeps the corners nearest to the origin and turns towards it. True once the origin is inside.
    private static func closeIn(_ c: inout [SIMD3<Double>], _ way: inout SIMD3<Double>) -> Bool {
        let a = c[0], o = -a
        func line(_ b: SIMD3<Double>) {
            let ab = b - a
            if simd_dot(ab, o) > 0 { c = [a, b]; way = simd_cross(simd_cross(ab, o), ab) } else { c = [a]; way = o }
        }
        func triangle(_ b: SIMD3<Double>, _ d: SIMD3<Double>) {
            let ab = b - a, ad = d - a, n = simd_cross(ab, ad)
            if simd_dot(simd_cross(n, ad), o) > 0 {
                if simd_dot(ad, o) > 0 { c = [a, d]; way = simd_cross(simd_cross(ad, o), ad) } else { line(b) }
            } else if simd_dot(simd_cross(ab, n), o) > 0 {
                line(b)
            } else if simd_dot(n, o) > 0 { c = [a, b, d]; way = n } else { c = [a, d, b]; way = -n }
        }
        switch c.count {
        case 2: line(c[1])
        case 3: triangle(c[1], c[2])
        default:
            let (b, d, e) = (c[1], c[2], c[3])
            // The three sides that meet at the newest corner, each looking away from the fourth.
            for (p, q, rest) in [(b, d, e), (d, e, b), (e, b, d)] {
                var n = simd_cross(p - a, q - a)
                let flipped = simd_dot(n, rest - a) > 0
                if flipped { n = -n }
                if simd_dot(n, o) > 0 { flipped ? triangle(q, p) : triangle(p, q); return false }
            }
            return true
        }
        return false
    }
}

private extension simd_float4x4 {
    func place(_ p: SIMD3<Float>) -> SIMD3<Float> { let q = self * SIMD4(p, 1); return SIMD3(q.x, q.y, q.z) }
}
