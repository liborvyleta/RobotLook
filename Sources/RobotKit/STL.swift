import Foundation
import simd

/// Triangles ready to draw.
struct Mesh {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var indices: [UInt32] = []
}

enum STL {
    /// Reads both kinds of STL. `scale` is applied here, so mirrored parts end up the right way round.
    static func mesh(from data: Data, scale: SIMD3<Float> = [1, 1, 1]) -> Mesh? {
        var corners = binary(data) ?? text(data)
        guard corners.count >= 3 else { return nil }
        if scale != [1, 1, 1] { for i in corners.indices { corners[i] *= scale } }
        if scale.x * scale.y * scale.z < 0 {
            for i in stride(from: 0, to: corners.count - 2, by: 3) { corners.swapAt(i + 1, i + 2) }
        }
        return smooth(corners)
    }

    private static func binary(_ data: Data) -> [SIMD3<Float>]? {
        guard data.count >= 84 else { return nil }
        return data.withUnsafeBytes { bytes in
            let count = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 80, as: UInt32.self)))
            // Text files can't match this by chance, and some binary ones start with the word "solid" too.
            guard count > 0, bytes.count >= 84 + count * 50, bytes.count - (84 + count * 50) < 50 || !startsWithSolid(bytes) else { return nil }
            var corners = [SIMD3<Float>]()
            corners.reserveCapacity(count * 3)
            for triangle in 0..<count {
                for corner in 0..<3 {
                    let at = 84 + triangle * 50 + 12 + corner * 12
                    corners.append(SIMD3(bytes.loadUnaligned(fromByteOffset: at, as: Float.self),
                                         bytes.loadUnaligned(fromByteOffset: at + 4, as: Float.self),
                                         bytes.loadUnaligned(fromByteOffset: at + 8, as: Float.self)))
                }
            }
            return corners
        }
    }

    private static func startsWithSolid(_ bytes: UnsafeRawBufferPointer) -> Bool { bytes.prefix(5).elementsEqual("solid".utf8) }

    private static func text(_ data: Data) -> [SIMD3<Float>] {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return [] }
        var corners: [SIMD3<Float>] = []
        for line in text.utf8.split(whereSeparator: { $0 == 10 || $0 == 13 }) {
            let words = line.split(whereSeparator: { $0 == 32 || $0 == 9 })
            guard words.count == 4, words[0].elementsEqual("vertex".utf8) else { continue }
            let n = words.dropFirst().compactMap { Float(String(Substring($0))) }
            if n.count == 3 { corners.append(SIMD3(n[0], n[1], n[2])) }
        }
        corners.removeLast(corners.count % 3)
        return corners
    }

    /// STL has separate triangles without usable normals. Joins them, and rounds edges flatter than 35°.
    static func smooth(_ corners: [SIMD3<Float>]) -> Mesh {
        var ids = [SIMD3<Float>: UInt32](minimumCapacity: corners.count / 5)
        var points: [SIMD3<Float>] = [], cornerPoint: [UInt32] = []
        cornerPoint.reserveCapacity(corners.count)
        for corner in corners {
            if let id = ids[corner] { cornerPoint.append(id); continue }
            let id = UInt32(points.count)
            ids[corner] = id; points.append(corner); cornerPoint.append(id)
        }
        let faces = corners.count / 3
        // Longer vectors for larger triangles, so they count more.
        var cross = [SIMD3<Float>](repeating: .zero, count: faces), unit = cross
        for f in 0..<faces {
            let a = corners[f * 3], n = simd_cross(corners[f * 3 + 1] - a, corners[f * 3 + 2] - a)
            let length = simd_length(n)
            guard length > 0 else { continue }
            cross[f] = n; unit[f] = n / length
        }
        // The corners at each point, one after another.
        var start = [Int](repeating: 0, count: points.count + 1)
        for id in cornerPoint { start[Int(id) + 1] += 1 }
        for i in 1..<start.count { start[i] += start[i - 1] }
        var fill = start, byPoint = [Int](repeating: 0, count: cornerPoint.count)
        for (corner, id) in cornerPoint.enumerated() { byPoint[fill[Int(id)]] = corner; fill[Int(id)] += 1 }

        var mesh = Mesh()
        mesh.indices = [UInt32](repeating: 0, count: corners.count)
        mesh.positions.reserveCapacity(points.count); mesh.normals.reserveCapacity(points.count)
        let limit = cos(Float(35) * .pi / 180)
        for point in points.indices {
            let first = mesh.positions.count
            for i in start[point]..<start[point + 1] {
                let face = byPoint[i] / 3
                var sum = SIMD3<Float>.zero
                for j in start[point]..<start[point + 1] {
                    let other = byPoint[j] / 3
                    if simd_dot(unit[face], unit[other]) >= limit { sum += cross[other] }
                }
                let normal = simd_length(sum) > 0 ? simd_normalize(sum) : unit[face]
                let same = (first..<mesh.positions.count).first { simd_distance_squared(mesh.normals[$0], normal) < 1e-6 }
                if let same { mesh.indices[byPoint[i]] = UInt32(same); continue }
                mesh.indices[byPoint[i]] = UInt32(mesh.positions.count)
                mesh.positions.append(points[point]); mesh.normals.append(normal)
            }
        }
        return mesh
    }
}
