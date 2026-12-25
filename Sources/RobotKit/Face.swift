import simd

/// Cuts a flat face with any number of corners into triangles.
enum Face {
    /// Three places in `corners` for each triangle.
    static func triangles(_ corners: [SIMD3<Float>]) -> [Int] {
        let count = corners.count
        guard count > 2 else { return [] }
        let fan = (1..<count - 1).flatMap { [0, $0, $0 + 1] }
        guard count > 3 else { return fan }
        var normal = SIMD3<Float>.zero
        for i in 1..<count - 1 { normal += simd_cross(corners[i] - corners[0], corners[i + 1] - corners[0]) }
        // Seen along the axis it faces most, the face is flat and keeps its shape.
        let size = simd_abs(normal), axis = size.x > size.y && size.x > size.z ? 0 : size.y > size.z ? 1 : 2, sign: Float = normal[axis] < 0 ? -1 : 1
        guard size.max() > 0 else { return fan }
        let flat = corners.map { SIMD2($0[(axis + 1) % 3], $0[(axis + 2) % 3]) }
        /// Twice the area, positive for a turn in the direction of the face.
        func turn(_ a: Int, _ b: Int, _ c: Int) -> Float { let u = flat[b] - flat[a], v = flat[c] - flat[a]; return sign * (u.x * v.y - u.y * v.x) }
        if (0..<count).allSatisfy({ turn($0, ($0 + 1) % count, ($0 + 2) % count) >= 0 }) { return fan }

        // Cuts off one corner after another that sticks out and has nothing else inside.
        // A damaged file can ask for so much work that nobody would wait for it.
        var left = Array(0..<count), result: [Int] = [], budget = 20_000_000
        while left.count > 3 {
            let ear = left.indices.first { i in
                let a = left[(i + left.count - 1) % left.count], b = left[i], c = left[(i + 1) % left.count]
                guard budget > 0, turn(a, b, c) > 0 else { return false }
                budget -= left.count
                return !left.contains { p in
                    // A face with a hole passes through some points twice.
                    guard flat[p] != flat[a], flat[p] != flat[b], flat[p] != flat[c] else { return false }
                    return turn(a, b, p) >= 0 && turn(b, c, p) >= 0 && turn(c, a, p) >= 0
                }
            } ?? 0
            result += [left[(ear + left.count - 1) % left.count], left[ear], left[(ear + 1) % left.count]]
            left.remove(at: ear)
        }
        return result + left
    }
}
