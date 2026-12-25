import Foundation
import simd

/// A piece of a mesh file that has one look.
struct MeshPart {
    var transform: simd_float4x4
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var coordinates: [SIMD2<Float>] = []
    /// The corners of the triangles. Empty when the lists above already hold three corners per triangle.
    var indices: [UInt32] = []
    var paint = Paint()

    struct Paint: Equatable {
        var color: SIMD4<Float>?
        var picture: Picture?
        /// Whether the color dyes the picture. Otherwise it stands in when the picture isn't there.
        var dyes = false
    }

    enum Picture: Hashable {
        /// Its file name as the mesh file gives it.
        case file(String)
        case inside(Data)
    }

    /// Works out how light falls on it, for files that don't say.
    mutating func smoothen() {
        if !indices.isEmpty {
            positions = indices.map { positions[Int($0)] }
            if !coordinates.isEmpty { coordinates = indices.map { coordinates[Int($0)] } }
            indices = []
        }
        let smooth = STL.smooth(positions)
        normals = smooth.indices.map { smooth.normals[Int($0)] }
    }
}
