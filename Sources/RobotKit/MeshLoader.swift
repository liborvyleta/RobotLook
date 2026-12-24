import AppKit
import SceneKit
import SceneKit.ModelIO
import simd

enum MeshLoader {
    /// Marks a node whose file brings its own colors.
    static let colored = "colored"

    static func node(at url: URL, scale: SIMD3<Float>) -> SCNNode? {
        switch url.pathExtension.lowercased() {
        case "stl":
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let mesh = STL.mesh(from: data, scale: scale) else { return nil }
            return SCNNode(geometry: geometry(mesh))
        case "dae":
            guard let data = try? Data(contentsOf: url), let file = Collada(data) else { return nil }
            return node(file, folder: url.deletingLastPathComponent(), scale: scale)
        case "obj", "ply", "usdz", "usd", "usdc", "usda":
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

    private static func node(_ file: Collada, folder: URL, scale: SIMD3<Float>) -> SCNNode {
        let holder = SCNNode(), result = SCNNode()
        for part in file.parts {
            let indices = (0..<UInt32(part.positions.count)).map { $0 }
            var sources = [source(part.positions, .vertex, 3), source(part.normals, .normal, 3)]
            if !part.coordinates.isEmpty { sources.append(source(part.coordinates, .texcoord, 2)) }
            let geometry = SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            let material = Look.material(part.paint.color ?? Look.gray)
            if let name = part.paint.picture, !part.coordinates.isEmpty, let picture = picture(name, folder) {
                material.diffuse.contents = picture
                material.diffuse.wrapS = .repeat; material.diffuse.wrapT = .repeat
            }
            material.isDoubleSided = true
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry)
            node.simdTransform = part.transform
            holder.addChildNode(node)
        }
        // ROS uses the file's unit, and ignores which axis it calls up.
        holder.simdScale = scale * file.unit
        result.name = colored
        result.addChildNode(holder)
        return result
    }

    private static func picture(_ name: String, _ folder: URL) -> NSImage? {
        let path = name.hasPrefix("file://") ? String(name.dropFirst(7)) : name
        let clean = (path.removingPercentEncoding ?? path).replacingOccurrences(of: "\\", with: "/"), last = (clean as NSString).lastPathComponent
        // Files often keep the path from their author's computer.
        let places = [folder.appendingPathComponent(clean), folder.appendingPathComponent(last), folder.appendingPathComponent("../materials/textures/" + last), folder.appendingPathComponent("textures/" + last)]
        return places.lazy.compactMap { NSImage(contentsOf: $0.standardizedFileURL) }.first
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
