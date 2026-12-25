import AppKit
import SceneKit
import SceneKit.ModelIO
import simd

enum MeshLoader {
    /// Marks a node whose file brings its own colors.
    static let colored = "colored"
    /// The node inside one that stands a glTF file up.
    static let standing = "standing"

    static func node(at url: URL, scale: SIMD3<Float>) -> SCNNode? {
        let folder = url.deletingLastPathComponent()
        func read(_ name: String) -> Data? {
            [name.removingPercentEncoding ?? name, name].lazy.map { folder.appendingPathComponent($0).standardizedFileURL }
                .first { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
        }
        switch url.pathExtension.lowercased() {
        case "stl":
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let mesh = STL.mesh(from: data, scale: scale) else { return nil }
            return SCNNode(geometry: geometry(mesh))
        case "dae":
            guard let data = try? Data(contentsOf: url), let file = Collada(data) else { return nil }
            // ROS uses the file's unit, and ignores which axis it calls up.
            return node(file.parts, folder: folder, scale: scale * file.unit)
        case "obj":
            guard let data = try? Data(contentsOf: url), let file = OBJ(data, read: read) else { return nil }
            return node(file.parts, folder: folder, scale: scale)
        case "gltf", "glb":
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let file = GLTF(data, read: read) else { return nil }
            let node = node(file.parts, folder: folder, scale: scale)
            // RobotScene turns it back when that fits the robot better.
            node.childNodes[0].childNodes[0].name = standing
            node.childNodes[0].childNodes[0].simdOrientation = UpAxis.turn
            return node
        case "ply", "usdz", "usd", "usdc", "usda":
            return scene(at: url, scale: scale)
        default:
            return nil
        }
    }

    private static func geometry(_ mesh: Mesh) -> SCNGeometry {
        let element = SCNGeometryElement(data: mesh.indices.withUnsafeBytes { Data($0) }, primitiveType: .triangles,
                                         primitiveCount: mesh.indices.count / 3, bytesPerIndex: 4)
        return SCNGeometry(sources: [source(mesh.positions, .vertex, 3), source(mesh.normals, .normal, 3)], elements: [element])
    }

    private static func source<Vector>(_ values: [Vector], _ semantic: SCNGeometrySource.Semantic, _ components: Int) -> SCNGeometrySource {
        SCNGeometrySource(data: values.withUnsafeBytes { Data($0) }, semantic: semantic, vectorCount: values.count, usesFloatComponents: true,
                          componentsPerVector: components, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<Vector>.stride)
    }

    private static func node(_ parts: [MeshPart], folder: URL, scale: SIMD3<Float>) -> SCNNode {
        let holder = SCNNode(), axes = SCNNode(), result = SCNNode()
        var pictures: [MeshPart.Picture: NSImage?] = [:]
        for part in parts {
            let indices = part.indices.isEmpty ? Array(0..<UInt32(part.positions.count)) : part.indices
            var sources = [source(part.positions, .vertex, 3), source(part.normals, .normal, 3)]
            if !part.coordinates.isEmpty { sources.append(source(part.coordinates, .texcoord, 2)) }
            let geometry = SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            let material = Look.material(part.paint.color ?? Look.gray)
            if let source = part.paint.picture, !part.coordinates.isEmpty {
                if pictures[source] == nil { pictures[source] = .some(picture(source, folder)) }
            }
            if let picture = part.paint.picture.flatMap({ pictures[$0] ?? nil }), !part.coordinates.isEmpty {
                if part.paint.dyes { material.multiply.contents = material.diffuse.contents }
                material.diffuse.contents = picture
                material.diffuse.wrapS = .repeat; material.diffuse.wrapT = .repeat
            }
            material.isDoubleSided = true
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry)
            node.simdTransform = part.transform
            axes.addChildNode(node)
        }
        holder.simdScale = scale
        holder.addChildNode(axes)
        result.name = colored
        result.addChildNode(holder)
        return result
    }

    private static func picture(_ source: MeshPart.Picture, _ folder: URL) -> NSImage? {
        guard case .file(let name) = source else {
            if case .inside(let data) = source { return NSImage(data: data) }
            return nil
        }
        let path = name.hasPrefix("file://") ? String(name.dropFirst(7)) : name
        let clean = (path.removingPercentEncoding ?? path).replacingOccurrences(of: "\\", with: "/"), last = (clean as NSString).lastPathComponent
        // Files often keep the path from their author's computer.
        var places = [clean, last, "../materials/textures/" + last, "textures/" + last]
        // Blender leaves out the ending of a picture kept inside its own file.
        if (last as NSString).pathExtension.isEmpty { places += [last + ".png", last + ".jpg"] }
        return places.lazy.compactMap { NSImage(contentsOf: folder.appendingPathComponent($0).standardizedFileURL) }.first
    }

    private static func scene(at url: URL, scale: SIMD3<Float>) -> SCNNode? {
        guard let source = SCNSceneSource(url: url), let scene = source.scene(options: [.checkConsistency: false]) else { return nil }
        let holder = SCNNode()
        for child in scene.rootNode.childNodes { holder.addChildNode(child) }
        var shapes = 0
        holder.enumerateHierarchy { node, _ in
            // Files saved from a modeling app can bring lights and cameras along.
            node.light = nil; node.camera = nil
            guard let geometry = node.geometry else { return }
            shapes += 1
            for material in geometry.materials {
                material.lightingModel = .physicallyBased
                material.roughness.contents = 0.6
                material.metalness.contents = 0.0
                material.emission.contents = NSColor.black
                material.isDoubleSided = true
            }
        }
        guard shapes > 0 else { return nil }
        holder.simdScale = scale
        let result = SCNNode()
        result.name = colored
        result.addChildNode(holder)
        return result
    }
}
