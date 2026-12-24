import Foundation
import simd

/// Reads the still parts of Collada (.dae) files: triangles, colors and pictures on them.
///
/// SceneKit can read these files too, but hands them to a helper process that a Finder extension isn't allowed to use.
final class Collada {
    struct Part {
        var transform: simd_float4x4
        /// One entry per corner, three corners per triangle.
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var coordinates: [SIMD2<Float>] = []
        var paint = Paint()
    }

    struct Paint: Equatable {
        var color: SIMD4<Float>?
        /// The picture's file name as the file gives it.
        var picture: String?
    }

    /// Meters per unit in the file.
    private(set) var unit: Float = 1
    private(set) var parts: [Part] = []

    private var ids: [String: XMLElement] = [:]
    private var sources: [String: Source] = [:]

    fileprivate struct Source { var values: [Float], stride: Int, offset: Int, count: Int }

    init?(_ data: Data) {
        guard let root = (try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]))?.rootElement(), root.name == "COLLADA" else { return nil }
        collect(root)
        if let meters = root.first("asset")?.first("unit")?["meter"].flatMap(Float.init), meters > 0 { unit = meters }
        let scene = root.first("scene")?.first("instance_visual_scene")?["url"].flatMap(element)
            ?? root.first("library_visual_scenes")?.first("visual_scene")
        for node in scene?.elements(forName: "node") ?? [] { add(node, under: matrix_identity_float4x4, depth: 0) }
        guard !parts.isEmpty else { return nil }
    }

    private func collect(_ element: XMLElement) {
        if let id = element["id"] { ids[id] = element }
        for case let child as XMLElement in element.children ?? [] where child.name != "float_array" || child["id"] != nil { collect(child) }
    }

    private func element(_ url: String) -> XMLElement? { url.hasPrefix("#") ? ids[String(url.dropFirst())] : nil }

    // MARK: Where things are

    private func add(_ node: XMLElement, under parent: simd_float4x4, depth: Int) {
        // Nodes can point at other nodes, by mistake even in a circle.
        guard depth < 32 else { return }
        var transform = parent
        for case let step as XMLElement in node.children ?? [] {
            let n = step.floats
            switch step.name {
            case "matrix" where n.count == 16:
                transform *= simd_float4x4(rows: (0..<4).map { SIMD4(n[$0 * 4], n[$0 * 4 + 1], n[$0 * 4 + 2], n[$0 * 4 + 3]) })
            case "translate" where n.count == 3: transform *= simd_float4x4(translation: SIMD3(n[0], n[1], n[2]))
            case "scale" where n.count == 3: transform *= simd_float4x4(diagonal: SIMD4(n[0], n[1], n[2], 1))
            case "rotate" where n.count == 4 && simd_length(SIMD3(n[0], n[1], n[2])) > 0:
                transform *= simd_float4x4(simd_quatf(angle: n[3] * .pi / 180, axis: simd_normalize(SIMD3(n[0], n[1], n[2]))))
            default: break
            }
        }
        for case let child as XMLElement in node.children ?? [] {
            switch child.name {
            case "node": add(child, under: transform, depth: depth + 1)
            case "instance_node": if let node = child["url"].flatMap(element) { add(node, under: transform, depth: depth + 1) }
            case "instance_geometry": if let geometry = child["url"].flatMap(element) { add(geometry, paintedBy: child, transform) }
            case "instance_controller":
                // A mesh bound to a skeleton. Shown as it was modeled.
                guard let skin = child["url"].flatMap(element)?.first("skin"), let geometry = skin["source"].flatMap(element) else { continue }
                add(geometry, paintedBy: child, transform)
            default: break
            }
        }
    }

    // MARK: Triangles

    private func add(_ geometry: XMLElement, paintedBy instance: XMLElement, _ transform: simd_float4x4) {
        guard let mesh = geometry.first("mesh") else { return }
        var paints: [String: String] = [:]
        for material in instance.first("bind_material")?.first("technique_common")?.elements(forName: "instance_material") ?? [] {
            if let symbol = material["symbol"], let target = material["target"] { paints[symbol] = target }
        }
        for case let primitive as XMLElement in mesh.children ?? [] {
            guard let kind = primitive.name, ["triangles", "polylist", "polygons", "tristrips", "trifans"].contains(kind) else { continue }
            var part = Part(transform: transform)
            if let symbol = primitive["material"] { part.paint = paint(paints[symbol] ?? "#" + symbol) }
            fill(&part, from: primitive, kind)
            if !part.positions.isEmpty { parts.append(part) }
        }
    }

    private func fill(_ part: inout Part, from primitive: XMLElement, _ kind: String) {
        var position: (Source, Int)?, normal: (Source, Int)?, coordinate: (Source, Int)?, width = 1
        for input in primitive.elements(forName: "input") {
            let offset = input["offset"].flatMap(Int.init) ?? 0
            width = max(width, offset + 1)
            guard let target = input["source"].flatMap(element) else { continue }
            switch input["semantic"] {
            case "VERTEX":
                for inner in target.elements(forName: "input") {
                    guard let source = inner["source"].flatMap(source) else { continue }
                    switch inner["semantic"] {
                    case "POSITION": position = (source, offset)
                    case "NORMAL": normal = normal ?? (source, offset)
                    case "TEXCOORD": coordinate = coordinate ?? (source, offset)
                    default: break
                    }
                }
            case "NORMAL": normal = input["source"].flatMap(source).map { ($0, offset) }
            case "TEXCOORD": if coordinate == nil { coordinate = input["source"].flatMap(source).map { ($0, offset) } }
            default: break
            }
        }
        guard let (points, pointOffset) = position, points.stride >= 3 else { return }

        let runs = primitive.elements(forName: "p").map(\.integers)
        // The corners of each triangle, as places in the index list.
        var corners: [[Int]] = []
        for run in runs {
            let count = run.count / width
            var order: [Int] = []
            func fan(_ first: Int, _ n: Int) { if n > 2 { for i in 1..<n - 1 { order += [first, first + i, first + i + 1] } } }
            switch kind {
            case "triangles": order = Array(0..<count - count % 3)
            case "polylist":
                var first = 0
                for n in primitive.first("vcount")?.integers ?? [] where n >= 0 && first + n <= count { fan(first, n); first += n }
            case "tristrips": if count > 2 { for i in 0..<count - 2 { order += i % 2 == 0 ? [i, i + 1, i + 2] : [i + 1, i, i + 2] } }
            default: fan(0, count)
            }
            corners.append(order)
        }

        var hasNormals = normal != nil, hasCoordinates = coordinate != nil
        for (run, order) in zip(runs, corners) {
            for t in stride(from: 0, to: order.count - 2, by: 3) {
                let places = [order[t] * width, order[t + 1] * width, order[t + 2] * width]
                let triangle = places.compactMap { points.vector(run[$0 + pointOffset]) }
                // A wrong index leaves out its triangle, not the whole file.
                guard triangle.count == 3 else { continue }
                part.positions += triangle
                if let (source, offset) = normal {
                    for place in places {
                        guard let n = source.vector(run[place + offset]), simd_length_squared(n) > 0 else { hasNormals = false; part.normals.append([0, 0, 1]); continue }
                        part.normals.append(simd_normalize(n))
                    }
                }
                if let (source, offset) = coordinate {
                    for place in places {
                        guard let uv = source.pair(run[place + offset]) else { hasCoordinates = false; part.coordinates.append(.zero); continue }
                        part.coordinates.append([uv.x, 1 - uv.y])
                    }
                }
            }
        }
        if !hasNormals {
            let smooth = STL.smooth(part.positions)
            part.normals = smooth.indices.map { smooth.normals[Int($0)] }
        }
        if !hasCoordinates { part.coordinates = [] }
    }

    private func source(_ url: String) -> Source? {
        if let known = sources[url] { return known }
        guard let element = element(url), let array = element.first("float_array") else { return nil }
        let accessor = element.first("technique_common")?.first("accessor")
        let values = array.floats, stride = max(accessor?["stride"].flatMap(Int.init) ?? 3, 1), offset = max(accessor?["offset"].flatMap(Int.init) ?? 0, 0)
        let source = Source(values: values, stride: stride, offset: offset, count: max(0, (values.count - offset) / stride))
        sources[url] = source
        return source
    }

    // MARK: Colors

    private func paint(_ target: String) -> Paint {
        guard let effect = element(target)?.first("instance_effect")?["url"].flatMap(element), let profile = effect.first("profile_COMMON"),
              let technique = profile.first("technique") else { return Paint() }
        let shading = ["phong", "lambert", "blinn", "constant"].lazy.compactMap { technique.first($0) }.first
        let color = shading?.first(shading?.name == "constant" ? "emission" : "diffuse")
        if let name = color?.first("texture")?["texture"] { return Paint(color: nil, picture: picture(name, profile)) }
        guard let n = color?.first("color")?.floats, n.count >= 3 else { return Paint() }
        return Paint(color: [n[0], n[1], n[2], 1], picture: nil)
    }

    /// A texture names a sampler, which names a surface, which names an image, which names a file.
    private func picture(_ name: String, _ profile: XMLElement) -> String? {
        func parameter(_ sid: String) -> XMLElement? { profile.elements(forName: "newparam").first { $0["sid"] == sid } }
        var image = name
        if let sampler = parameter(name)?.first("sampler2D") {
            if let url = sampler.first("instance_image")?["url"] { image = String(url.dropFirst()) }
            else if let surface = sampler.first("source")?.stringValue { image = parameter(surface)?.first("surface")?.first("init_from")?.stringValue ?? image }
        }
        guard let from = ids[image.trimmingCharacters(in: .whitespacesAndNewlines)]?.first("init_from") else { return nil }
        let file = (from.first("ref") ?? from).stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        return file?.isEmpty == false ? file : nil
    }
}

private extension Collada.Source {
    func vector(_ index: Int) -> SIMD3<Float>? {
        guard index >= 0, index < count, stride >= 3 else { return nil }
        let at = offset + index * stride
        return SIMD3(values[at], values[at + 1], values[at + 2])
    }

    func pair(_ index: Int) -> SIMD2<Float>? {
        guard index >= 0, index < count, stride >= 2 else { return nil }
        let at = offset + index * stride
        return SIMD2(values[at], values[at + 1])
    }
}

extension XMLElement {
    subscript(name: String) -> String? { attribute(forName: name)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
    func first(_ name: String) -> XMLElement? { elements(forName: name).first }

    /// The numbers in the element's text. These lists have millions of entries, so this avoids making a string of each.
    var floats: [Float] {
        scan { start, end in strtof(start, end) }
    }

    var integers: [Int] {
        scan { start, end in strtol(start, end, 10) }
    }

    private func scan<Number>(_ read: (UnsafePointer<CChar>, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Number) -> [Number] {
        guard childCount > 0, let text = stringValue else { return [] }
        return text.withCString { start in
            var numbers: [Number] = [], at = start
            while true {
                var end: UnsafeMutablePointer<CChar>?
                let number = read(at, &end)
                guard let end, UnsafePointer(end) != at else { return numbers }
                numbers.append(number)
                at = UnsafePointer(end)
            }
        }
    }
}
