import Foundation
import simd

/// Reads the still parts of glTF files, both .gltf and .glb: triangles, colors and pictures on them.
final class GLTF {
    /// In the file's own axes. glTF has Y up.
    private(set) var parts: [MeshPart] = []

    private let file: File
    /// The numbers kept inside a .glb file.
    private var inside: Data?
    private var buffers: [Int: Data] = [:]
    private var known: [Int: [SIMD3<Float>]] = [:]
    private let read: (String) -> Data?

    /// `read` gives the content of a file named by this one.
    init?(_ data: Data, read: @escaping (String) -> Data?) {
        var text = data
        if data.starts(with: Data("glTF".utf8)) {
            var chunks: [UInt32: Data] = [:], at = data.startIndex + 12
            while let length = data.number(at: at, UInt32.self), let kind = data.number(at: at + 4, UInt32.self), at + 8 + Int(length) <= data.endIndex {
                if chunks[kind] == nil { chunks[kind] = data[at + 8..<at + 8 + Int(length)] }
                at += 8 + Int(length)
            }
            guard let json = chunks[0x4E4F_534A] else { return nil }
            text = json
            inside = chunks[0x004E_4942]
        }
        guard let file = try? JSONDecoder().decode(File.self, from: text) else { return nil }
        self.file = file
        self.read = read
        let nodes = file.nodes ?? [], children = Set(nodes.flatMap { $0.children ?? [] })
        let roots = file.scenes?[safe: file.scene ?? 0]?.nodes ?? nodes.indices.filter { !children.contains($0) }
        for node in roots { add(node, under: matrix_identity_float4x4, depth: 0) }
        guard !parts.isEmpty else { return nil }
    }

    private func add(_ index: Int, under parent: simd_float4x4, depth: Int) {
        // A broken file can name its nodes in a circle.
        guard depth < 32, let node = file.nodes?[safe: index] else { return }
        let transform = parent * node.transform
        for primitive in node.mesh.flatMap({ file.meshes?[safe: $0] })?.primitives ?? [] {
            if let part = part(primitive, transform) { parts.append(part) }
        }
        for child in node.children ?? [] { add(child, under: transform, depth: depth + 1) }
    }

    // MARK: Triangles

    private func part(_ primitive: File.Primitive, _ transform: simd_float4x4) -> MeshPart? {
        guard let points = primitive.attributes["POSITION"].flatMap(vectors) else { return nil }
        var part = MeshPart(transform: transform)
        let count = points.count
        // A wrong index leaves out its triangle, not the whole file.
        let order = primitive.indices.map { integers($0) ?? [] } ?? Array(0..<UInt32(count))
        func keep(_ a: Int, _ b: Int, _ c: Int) {
            guard order[a] < count, order[b] < count, order[c] < count else { return }
            part.indices += [order[a], order[b], order[c]]
        }
        guard order.count > 2 else { return nil }
        switch primitive.mode ?? 4 {
        case 4:
            part.indices.reserveCapacity(order.count)
            for i in stride(from: 0, to: order.count - 2, by: 3) { keep(i, i + 1, i + 2) }
        case 5: for i in 0..<order.count - 2 { i % 2 == 0 ? keep(i, i + 1, i + 2) : keep(i + 1, i, i + 2) }
        case 6: for i in 1..<order.count - 1 { keep(0, i, i + 1) }
        default: return nil // Points and lines.
        }
        guard !part.indices.isEmpty else { return nil }
        // Many parts can share one long list of points. Each takes only its own.
        var used: [Int] = [], place = [UInt32](repeating: .max, count: count)
        for i in part.indices.indices {
            let point = Int(part.indices[i])
            if place[point] == .max { place[point] = UInt32(used.count); used.append(point) }
            part.indices[i] = place[point]
        }
        part.positions = used.map { points[$0] }

        let material = primitive.material.flatMap { file.materials?[safe: $0] }
        if let material {
            let base = material.pbrMetallicRoughness, factor = base?.baseColorFactor ?? [1, 1, 1, 1]
            if factor.count == 4 {
                // The file counts light, colors elsewhere are the way screens take them.
                let color = simd_clamp(SIMD4(factor[0], factor[1], factor[2], factor[3]), .zero, .one)
                func screen(_ x: Float) -> Float { x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055 }
                part.paint.color = [screen(color.x), screen(color.y), screen(color.z), material.alphaMode == "BLEND" ? color.w : 1]
            }
            if let texture = base?.baseColorTexture, let source = file.textures?[safe: texture.index]?.source, let image = file.images?[safe: source],
               let pairs = primitive.attributes["TEXCOORD_\(texture.texCoord ?? 0)"].flatMap({ floats($0, 2) }), pairs.count == count * 2 {
                part.paint.dyes = true
                part.coordinates = used.map { [pairs[$0 * 2], pairs[$0 * 2 + 1]] }
                part.paint.picture = image.uri.flatMap { $0.hasPrefix("data:") ? Self.embedded($0).map(MeshPart.Picture.inside) : .file($0) }
                    ?? image.bufferView.flatMap(view).map { .inside(Data($0.0)) }
            }
        }
        if let normals = primitive.attributes["NORMAL"].flatMap(vectors), normals.count == count { part.normals = used.map { normals[$0] } } else { part.smoothen() }
        return part
    }

    // MARK: Numbers

    private func vectors(_ index: Int) -> [SIMD3<Float>]? {
        if let known = known[index] { return known }
        guard let numbers = floats(index, 3) else { return nil }
        let result = stride(from: 0, to: numbers.count - 2, by: 3).map { SIMD3(numbers[$0], numbers[$0 + 1], numbers[$0 + 2]) }
        known[index] = result
        return result
    }

    private func floats(_ index: Int, _ width: Int) -> [Float]? {
        guard let accessor = file.accessors?[safe: index], accessor.width == width else { return nil }
        let whole = accessor.normalized ?? false
        switch accessor.componentType {
        case 5126: return numbers(accessor, Float.self) { $0 }
        case 5120: return numbers(accessor, Int8.self) { whole ? max(Float($0) / 127, -1) : Float($0) }
        case 5121: return numbers(accessor, UInt8.self) { whole ? Float($0) / 255 : Float($0) }
        case 5122: return numbers(accessor, Int16.self) { whole ? max(Float($0) / 32767, -1) : Float($0) }
        case 5123: return numbers(accessor, UInt16.self) { whole ? Float($0) / 65535 : Float($0) }
        default: return nil
        }
    }

    private func integers(_ index: Int) -> [UInt32]? {
        guard let accessor = file.accessors?[safe: index], accessor.width == 1 else { return nil }
        switch accessor.componentType {
        case 5121: return numbers(accessor, UInt8.self) { UInt32($0) }
        case 5123: return numbers(accessor, UInt16.self) { UInt32($0) }
        case 5125: return numbers(accessor, UInt32.self) { $0 }
        default: return nil
        }
    }

    private func numbers<Stored, Number>(_ accessor: File.Accessor, _ type: Stored.Type, _ convert: (Stored) -> Number) -> [Number]? {
        guard accessor.sparse == nil, let (data, gap) = accessor.bufferView.flatMap(view) else { return nil }
        let size = MemoryLayout<Stored>.size, width = accessor.width, step = gap ?? size * width, start = accessor.byteOffset ?? 0, count = accessor.count
        // Sizes come from the file and can be anything.
        guard start >= 0, step >= size * width, count > 0, start <= data.count, count - 1 <= (data.count - start) / step,
              start + (count - 1) * step + size * width <= data.count else { return nil }
        return data.withUnsafeBytes { bytes in
            var result: [Number] = []
            result.reserveCapacity(count * width)
            for i in 0..<count {
                for j in 0..<width { result.append(convert(bytes.loadUnaligned(fromByteOffset: start + i * step + j * size, as: type))) }
            }
            return result
        }
    }

    /// Part of a buffer, and how far apart its entries are.
    private func view(_ index: Int) -> (Data, step: Int?)? {
        guard let view = file.bufferViews?[safe: index], let buffer = buffer(view.buffer) else { return nil }
        let start = view.byteOffset ?? 0
        guard start >= 0, view.byteLength >= 0, start <= buffer.count, view.byteLength <= buffer.count - start else { return nil }
        return (buffer[buffer.startIndex + start..<buffer.startIndex + start + view.byteLength], view.byteStride)
    }

    private func buffer(_ index: Int) -> Data? {
        if let known = buffers[index] { return known }
        guard let buffer = file.buffers?[safe: index] else { return nil }
        let data = buffer.uri.map { $0.hasPrefix("data:") ? Self.embedded($0) : read($0) } ?? (index == 0 ? inside : nil)
        buffers[index] = data
        return data
    }

    private static func embedded(_ uri: String) -> Data? {
        uri.firstIndex(of: ",").flatMap { Data(base64Encoded: String(uri[uri.index(after: $0)...]), options: .ignoreUnknownCharacters) }
    }
}

// MARK: The file

private struct File: Decodable {
    var scene: Int?, scenes: [Scene]?, nodes: [Node]?, meshes: [Mesh]?, materials: [Material]?, textures: [Texture]?, images: [Image]?
    var accessors: [Accessor]?, bufferViews: [View]?, buffers: [Buffer]?

    struct Scene: Decodable { var nodes: [Int]? }
    struct Mesh: Decodable { var primitives: [Primitive] }
    struct Primitive: Decodable { var attributes: [String: Int], indices: Int?, material: Int?, mode: Int? }
    struct Texture: Decodable { var source: Int? }
    struct Image: Decodable { var uri: String?, bufferView: Int? }
    struct View: Decodable { var buffer: Int, byteOffset: Int?, byteLength: Int, byteStride: Int? }
    struct Buffer: Decodable { var uri: String? }

    struct Material: Decodable {
        struct Base: Decodable { var baseColorFactor: [Float]?, baseColorTexture: Slot? }
        struct Slot: Decodable { var index: Int, texCoord: Int? }
        var pbrMetallicRoughness: Base?, alphaMode: String?
    }

    struct Accessor: Decodable {
        struct Sparse: Decodable {}
        var bufferView: Int?, byteOffset: Int?, componentType: Int, count: Int, type: String, normalized: Bool?, sparse: Sparse?
        var width: Int { ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4][type] ?? 0 }
    }

    struct Node: Decodable {
        var children: [Int]?, mesh: Int?, matrix: [Float]?, translation: [Float]?, rotation: [Float]?, scale: [Float]?

        var transform: simd_float4x4 {
            if let m = matrix, m.count == 16 { return simd_float4x4(columns: (SIMD4(m[0..<4]), SIMD4(m[4..<8]), SIMD4(m[8..<12]), SIMD4(m[12..<16]))) }
            var result = matrix_identity_float4x4
            if let t = translation, t.count == 3 { result.columns.3 = [t[0], t[1], t[2], 1] }
            if let r = rotation, r.count == 4, case let turn = simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]), turn.length > 0 { result *= simd_float4x4(turn.normalized) }
            if let s = scale, s.count == 3 { result *= simd_float4x4(diagonal: [s[0], s[1], s[2], 1]) }
            return result
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

private extension Data {
    func number<Number: FixedWidthInteger>(at index: Int, _ type: Number.Type) -> Number? {
        guard index >= startIndex, index + MemoryLayout<Number>.size <= endIndex else { return nil }
        return withUnsafeBytes { Number(littleEndian: $0.loadUnaligned(fromByteOffset: index - startIndex, as: type)) }
    }
}
