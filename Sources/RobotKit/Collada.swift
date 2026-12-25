import Foundation
import simd

/// Reads the still parts of Collada (.dae) files: triangles, colors and pictures on them.
///
/// SceneKit can read these files too, but hands them to a helper process that a Finder extension isn't allowed to use.
final class Collada {
    /// Meters per unit in the file.
    private(set) var unit: Float = 1
    private(set) var parts: [MeshPart] = []

    /// By name and id. Ids should be unique, but some exporters give a node and the scene around it the same one.
    private var ids: [String: XMLElement] = [:]
    /// The same for the mesh being read. Some files use the same ids again in every mesh.
    private var own: [String: XMLElement] = [:]
    private var sources: [String: Source] = [:]

    fileprivate struct Source { var values: [Float], stride: Int, offset: Int, count: Int }

    init?(_ data: Data) {
        guard let root = (try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]))?.rootElement(), root.name == "COLLADA" else { return nil }
        collect(root)
        if let meters = root.first("asset")?.first("unit")?["meter"].flatMap(Float.init), meters > 0 { unit = meters }
        let scene = root.first("scene")?.first("instance_visual_scene")?["url"].flatMap { element("visual_scene", $0) }
            ?? root.first("library_visual_scenes")?.first("visual_scene")
        for node in scene?.elements(forName: "node") ?? [] { add(node, under: matrix_identity_float4x4, depth: 0) }
        guard !parts.isEmpty else { return nil }
    }

    private func collect(_ element: XMLElement) {
        if let id = element["id"], let name = element.name { ids[name + "#" + id] = element }
        for case let child as XMLElement in element.children ?? [] where child.name != "float_array" || child["id"] != nil { collect(child) }
    }

    private func element(_ name: String, _ url: String) -> XMLElement? { url.hasPrefix("#") ? own[name + url] ?? ids[name + url] : nil }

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
            case "instance_node": if let node = child["url"].flatMap({ element("node", $0) }) { add(node, under: transform, depth: depth + 1) }
            case "instance_geometry": if let geometry = child["url"].flatMap({ element("geometry", $0) }) { add(geometry, paintedBy: child, transform) }
            case "instance_controller":
                // A mesh bound to a skeleton. Shown as it was modeled.
                guard let skin = child["url"].flatMap({ element("controller", $0) })?.first("skin"), let geometry = skin["source"].flatMap({ element("geometry", $0) }) else { continue }
                add(geometry, paintedBy: child, transform)
            default: break
            }
        }
    }

    // MARK: Triangles

    private func add(_ geometry: XMLElement, paintedBy instance: XMLElement, _ transform: simd_float4x4) {
        guard let mesh = geometry.first("mesh") else { return }
        own = [:]
        for case let child as XMLElement in mesh.children ?? [] { if let id = child["id"], let name = child.name { own[name + "#" + id] = child } }
        defer { own = [:] }
        let mark = geometry["id"] ?? ""
        var paints: [String: String] = [:]
        for material in instance.first("bind_material")?.first("technique_common")?.elements(forName: "instance_material") ?? [] {
            if let symbol = material["symbol"], let target = material["target"] { paints[symbol] = target }
        }
        for case let primitive as XMLElement in mesh.children ?? [] {
            guard let kind = primitive.name, ["triangles", "polylist", "polygons", "tristrips", "trifans"].contains(kind) else { continue }
            var part = MeshPart(transform: transform)
            if let symbol = primitive["material"] { part.paint = paint(paints[symbol] ?? "#" + symbol) }
            fill(&part, from: primitive, kind, mark)
            if !part.positions.isEmpty { parts.append(part) }
        }
    }

    private func fill(_ part: inout MeshPart, from primitive: XMLElement, _ kind: String, _ mesh: String) {
        func source(_ url: String) -> Source? { self.source(url, in: mesh) }
        var position: (Source, Int)?, normal: (Source, Int)?, coordinate: (Source, Int)?, width = 1
        for input in primitive.elements(forName: "input") {
            // Real files have a handful of lists. A damaged one can say anything.
            guard case let offset = input["offset"].flatMap(Int.init) ?? 0, (0..<100).contains(offset) else { continue }
            width = max(width, offset + 1)
            switch input["semantic"] {
            case "VERTEX":
                for inner in input["source"].flatMap({ element("vertices", $0) })?.elements(forName: "input") ?? [] {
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
            func face(_ first: Int, _ n: Int) {
                let known = (first..<first + n).compactMap { points.vector(run[$0 * width + pointOffset]) }
                order += (known.count == n ? Face.triangles(known) : n > 2 ? (1..<n - 1).flatMap { [0, $0, $0 + 1] } : []).map { first + $0 }
            }
            switch kind {
            case "triangles": order = Array(0..<count - count % 3)
            case "polylist":
                var first = 0
                for n in primitive.first("vcount")?.integers ?? [] where n >= 0 && n <= count - first { face(first, n); first += n }
            case "tristrips": if count > 2 { for i in 0..<count - 2 { order += i % 2 == 0 ? [i, i + 1, i + 2] : [i + 1, i, i + 2] } }
            case "trifans": if count > 2 { for i in 1..<count - 1 { order += [0, i, i + 1] } }
            default: face(0, count)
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
        if !hasNormals { part.smoothen() }
        if !hasCoordinates { part.coordinates = [] }
    }

    private func source(_ url: String, in mesh: String) -> Source? {
        if let known = sources[mesh + url] { return known }
        guard let element = element("source", url), let array = element.first("float_array") else { return nil }
        let accessor = element.first("technique_common")?.first("accessor")
        let values = array.floats, stride = max(accessor?["stride"].flatMap(Int.init) ?? 3, 1), offset = max(accessor?["offset"].flatMap(Int.init) ?? 0, 0)
        let source = Source(values: values, stride: stride, offset: offset, count: max(0, (values.count - offset) / stride))
        sources[mesh + url] = source
        return source
    }

    // MARK: Colors

    private func paint(_ target: String) -> MeshPart.Paint {
        guard let effect = element("material", target)?.first("instance_effect")?["url"].flatMap({ element("effect", $0) }), let profile = effect.first("profile_COMMON"),
              let technique = profile.first("technique") else { return MeshPart.Paint() }
        let shading = ["phong", "lambert", "blinn", "constant"].lazy.compactMap { technique.first($0) }.first
        let color = shading?.first(shading?.name == "constant" ? "emission" : "diffuse")
        if let name = color?.first("texture")?["texture"] { return MeshPart.Paint(picture: picture(name, profile).map(MeshPart.Picture.file)) }
        guard let n = color?.first("color")?.floats, n.count >= 3 else { return MeshPart.Paint() }
        return MeshPart.Paint(color: [n[0], n[1], n[2], 1])
    }

    /// A texture names a sampler, which names a surface, which names an image, which names a file.
    private func picture(_ name: String, _ profile: XMLElement) -> String? {
        func parameter(_ sid: String) -> XMLElement? { profile.elements(forName: "newparam").first { $0["sid"] == sid } }
        var image = name
        if let sampler = parameter(name)?.first("sampler2D") {
            if let url = sampler.first("instance_image")?["url"] { image = String(url.dropFirst()) }
            else if let surface = sampler.first("source")?.stringValue { image = parameter(surface)?.first("surface")?.first("init_from")?.stringValue ?? image }
        }
        image = image.trimmingCharacters(in: .whitespacesAndNewlines)
        // Blender forgets to list some pictures. Their name is all there is then.
        guard let from = ids["image#" + image]?.first("init_from") else { return image.isEmpty ? nil : image }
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
