import simd

/// The triangles of a shape in a tree of boxes, so that two shapes of many thousand triangles can be compared at once.
struct Surface: Sendable {
    /// Three corners for each triangle.
    private var corners: [SIMD3<Float>] = []
    private struct Box { var low: SIMD3<Float>, high: SIMD3<Float>; /** The first triangle of a leaf, otherwise the second child. The first child is the next box. */ var next: Int32, count: Int32 }
    private var boxes: [Box] = []

    var isEmpty: Bool { boxes.isEmpty }

    init(corners given: [SIMD3<Float>]) {
        let count = given.count / 3
        guard count > 0 else { return }
        var order = Array(0..<Int32(count)), centers = [SIMD3<Float>](repeating: .zero, count: count)
        for i in 0..<count { centers[i] = (given[3 * i] + given[3 * i + 1] + given[3 * i + 2]) / 3 }
        boxes.reserveCapacity(count)
        given.withUnsafeBufferPointer { p in
            centers.withUnsafeBufferPointer { c in
                order.withUnsafeMutableBufferPointer { order in
                    func build(_ from: Int, _ to: Int) {
                        var low = SIMD3<Float>(repeating: .infinity), high = -low, near = low, far = high
                        for k in from..<to {
                            let i = Int(order[k])
                            for v in 0..<3 { low = simd_min(low, p[3 * i + v]); high = simd_max(high, p[3 * i + v]) }
                            near = simd_min(near, c[i]); far = simd_max(far, c[i])
                        }
                        let at = boxes.count
                        boxes.append(Box(low: low, high: high, next: Int32(from), count: Int32(to - from)))
                        guard to - from > 4 else { return }
                        let size = far - near, axis = size.x > size.y ? (size.x > size.z ? 0 : 2) : (size.y > size.z ? 1 : 2), half = (near[axis] + far[axis]) / 2
                        var middle = from
                        for k in from..<to where c[Int(order[k])][axis] < half { order.swapAt(k, middle); middle += 1 }
                        // Triangles in one spot can't be told apart, any half will do.
                        if middle == from || middle == to { middle = (from + to) / 2 }
                        build(from, middle)
                        boxes[at].next = Int32(boxes.count); boxes[at].count = 0
                        build(middle, to)
                    }
                    build(0, count)
                }
            }
        }
        corners.reserveCapacity(3 * count)
        for i in order { corners += given[(3 * Int(i))..<(3 * Int(i) + 3)] }
    }

    /// Whether the surfaces cross. `m` takes points of the other one to this one. Faces that only lie on each other don't count.
    func crosses(_ other: Surface, _ m: simd_float4x4) -> Bool {
        guard !isEmpty, !other.isEmpty else { return false }
        let r = simd_float3x3(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z), SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z), SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))
        let t = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z), back = r.transpose
        let size = simd_float3x3(simd_abs(r.columns.0), simd_abs(r.columns.1), simd_abs(r.columns.2)), sizeBack = size.transpose
        return boxes.withUnsafeBufferPointer { a in
            other.boxes.withUnsafeBufferPointer { b in
                corners.withUnsafeBufferPointer { p in
                    other.corners.withUnsafeBufferPointer { q in
                        var open: [(Int32, Int32)] = [(0, 0)]
                        while let (i, j) = open.popLast() {
                            let x = a[Int(i)], y = b[Int(j)]
                            let cx = (x.low + x.high) / 2, hx = (x.high - x.low) / 2, cy = (y.low + y.high) / 2, hy = (y.high - y.low) / 2
                            // The boxes are apart if a side of either one separates them.
                            let way = r * cy + t - cx
                            if any(simd_abs(way) .> hx + size * hy) || any(simd_abs(back * way) .> hy + sizeBack * hx) { continue }
                            if x.count > 0, y.count > 0 {
                                for l in Int(y.next)..<Int(y.next + y.count) {
                                    let d = r * q[3 * l] + t, e = r * q[3 * l + 1] + t, f = r * q[3 * l + 2] + t
                                    for k in Int(x.next)..<Int(x.next + x.count) where Self.cross(p[3 * k], p[3 * k + 1], p[3 * k + 2], d, e, f) { return true }
                                }
                            } else if y.count > 0 || x.count == 0 && simd_length_squared(hx) > simd_length_squared(hy) {
                                open.append((i + 1, j)); open.append((x.next, j))
                            } else {
                                open.append((i, j + 1)); open.append((i, y.next))
                            }
                        }
                        return false
                    }
                }
            }
        }
    }

    /// Two triangles cross when a side of one goes through the other.
    private static func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ e: SIMD3<Float>, _ f: SIMD3<Float>) -> Bool {
        // Most pairs end here: all corners of one lie on the same side of the other.
        let n = simd_cross(b - a, c - a), u = simd_dot(n, d - a), v = simd_dot(n, e - a), w = simd_dot(n, f - a)
        if u >= 0 && v >= 0 && w >= 0 || u <= 0 && v <= 0 && w <= 0 { return false }
        let k = simd_cross(e - d, f - d), x = simd_dot(k, a - d), y = simd_dot(k, b - d), z = simd_dot(k, c - d)
        if x >= 0 && y >= 0 && z >= 0 || x <= 0 && y <= 0 && z <= 0 { return false }
        return pierces(d, e, u, v, a, b, c, n) || pierces(e, f, v, w, a, b, c, n) || pierces(f, d, w, u, a, b, c, n)
            || pierces(a, b, x, y, d, e, f, k) || pierces(b, c, y, z, d, e, f, k) || pierces(c, a, z, x, d, e, f, k)
    }

    /// Whether the line from `s` to `e`, at these heights over the triangle's plane, goes through the triangle.
    private static func pierces(_ s: SIMD3<Float>, _ e: SIMD3<Float>, _ hs: Float, _ he: Float, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ n: SIMD3<Float>) -> Bool {
        guard hs * he < 0 else { return false }
        let p = s + (e - s) * (hs / (hs - he))
        return simd_dot(simd_cross(b - a, p - a), n) >= 0 && simd_dot(simd_cross(c - b, p - b), n) >= 0 && simd_dot(simd_cross(a - c, p - c), n) >= 0
    }
}
