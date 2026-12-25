import AppKit
import SceneKit
import SceneKit.ModelIO
import simd

/// A robot as SceneKit nodes: one per link, moved by its joints.
public final class RobotScene: @unchecked Sendable {
    public let robot: Robot
    public let scene = SCNScene()
    /// Files the robot names that aren't there or can't be read, each once.
    public private(set) var missing: [String] = []
    /// The box around the robot in SceneKit's axes, where Y is up.
    public private(set) var bounds: (min: SIMD3<Float>, max: SIMD3<Float>) = (.zero, .zero)
    public private(set) var triangles = 0
    /// The corners of the boxes around all parts, for framing the picture.
    private(set) var outline: [SIMD3<Float>] = []

    let world = SCNNode()
    let floorNode = SCNNode()
    private var frames: [String: SCNNode] = [:]
    private var visuals: [SCNNode] = [], collisions: [SCNNode] = []
    private(set) var links: [String: SCNNode] = [:]
    /// The joint each link hangs on. A broken file can give it several.
    private var holder: [String: String] = [:]
    /// Where each mesh was found.
    public private(set) var meshFiles: [String: URL] = [:]
    /// Whether the robot's glTF files break the rule that Y is up.
    private(set) var filesHaveZUp = false
    let overlays = Overlays()

    /// Reads the meshes too, so call it away from the main thread.
    public init(robot: Robot, file: URL) {
        self.robot = robot
        // Robots have Z up, SceneKit has Y up.
        world.simdOrientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        scene.rootNode.addChildNode(world)
        assemble()
        load(MeshFinder(robotFile: file))
        pose([:])
        measure()
        light()
    }

    /// The description's mistakes together with those that only show once the parts are read.
    public private(set) lazy var findings: [Finding] = {
        let files = missing.map { Finding(.wrong, "Can’t find or read \($0)", link: link(using: $0)) }
        let omissions = robot.omissions.map { Finding(.wrong, $0) }
        let sizes = robot.links.compactMap { link -> Finding? in
            let size = extent(of: link.name)
            func meters(_ size: Float) -> String { "\(size.formatted(.number.precision(.significantDigits(1...2)))) m" }
            if size > 30 {
                return Finding(.unclear, "“\(link.name)” is \(meters(size)) large. Its mesh is probably in millimeters and needs scale=\"0.001 0.001 0.001\".", link: link.name)
            }
            // The two rarely differ more than three times in real robots.
            guard size > 0, let box = link.inertia?.box, case let ratio = Float(box.max()) / size, ratio > 10 || ratio < 0.02 else { return nil }
            return Finding(.unclear, "The inertia of “\(link.name)” matches an object \(meters(Float(box.max()))) across, but the part is \(meters(size)). Check its units.", link: link.name)
        }
        let axes = filesHaveZUp ? [Finding(.unclear, "The glTF files have Z up. The format wants Y up, so RViz and others may turn the parts.")] : []
        return (files + omissions + sizes + axes + robot.findings).sorted { $0.weight.rawValue < $1.weight.rawValue }
    }()

    private func link(using file: String) -> String? {
        robot.links.first { link in
            (link.visuals + link.collisions).contains { if case .mesh(file, _) = $0.geometry { true } else { false } }
        }?.name
    }

    // MARK: Moving

    public func pose(_ pose: [String: Double]) {
        let values = robot.values(for: pose)
        for joint in robot.joints {
            guard let node = links[joint.child], holder[joint.child] ?? joint.name == joint.name else { continue }
            node.simdTransform = joint.origin * joint.motion(at: values[joint.name] ?? 0)
        }
        overlays.follow(self)
        if findsCollisions { checkCollisions() }
    }

    /// The link whose shapes include this node.
    func link(holding node: SCNNode) -> String? {
        var next: SCNNode? = node
        while let current = next {
            if let name = current.name, links[name] === current { return name }
            next = current.parent
        }
        return nil
    }

    /// The nearest joint that a person can move and that moves this link too.
    public func control(moving link: String) -> Robot.Joint? {
        var name = link, steps = 0
        while let joint = robot.joints.first(where: { $0.child == name }), steps < robot.joints.count {
            if joint.moves { return joint.mimic == nil ? joint : robot.controls.first { $0.name == joint.mimic?.joint } }
            name = joint.parent; steps += 1
        }
        return nil
    }

    /// Where a point of the robot goes in the world when the joint turns by one radian or slides by one meter.
    func drift(of point: SIMD3<Float>, by joint: Robot.Joint) -> SIMD3<Float> {
        guard let node = links[joint.child] else { return .zero }
        let world = node.simdWorldTransform, a = world * SIMD4(joint.axis, 0), axis = SIMD3(a.x, a.y, a.z)
        if joint.kind == .prismatic { return axis }
        return simd_cross(axis, point - SIMD3(world.columns.3.x, world.columns.3.y, world.columns.3.z))
    }

    // MARK: Showing one link

    /// Colors one link, so it stands out.
    public var selected: String? { didSet { if selected != oldValue { repaint() } } }

    /// Two links that run into each other.
    public struct Collision: Hashable, Sendable { public var a: String, b: String }
    /// Links that run into each other in the present pose. They are red. Always empty unless `findsCollisions`.
    public private(set) var colliding: [Collision] = []
    public var findsCollisions = false {
        didSet {
            guard findsCollisions != oldValue else { return }
            checkCollisions()
        }
    }
    private var contacts: Contacts?

    /// Reads the shapes for `findsCollisions` in the background, because large meshes take a moment.
    @MainActor public func prepareCollisions() async {
        let plan = Contacts.Plan(self)
        contacts = await Task.detached(priority: .utility) { Contacts(plan) }.value
        checkCollisions()
    }

    private func checkCollisions() {
        let now = findsCollisions ? contacts?.overlapping { links[$0]?.simdWorldTransform } ?? [] : []
        guard now != colliding else { return }
        colliding = now
        repaint()
    }

    private enum Tint { case selected, colliding }
    private var painted: [String: (tint: Tint, nodes: [(SCNNode, SCNGeometry)])] = [:]

    private func repaint() {
        var wanted: [String: Tint] = [:]
        if let selected { wanted[selected] = .selected }
        for pair in colliding { wanted[pair.a] = .colliding; wanted[pair.b] = .colliding }
        for (link, old) in painted where wanted[link] != old.tint {
            for (node, geometry) in old.nodes { node.geometry = geometry }
            painted[link] = nil
        }
        for (link, tint) in wanted where painted[link] == nil {
            var nodes: [(SCNNode, SCNGeometry)] = []
            for shape in shapes(of: link) {
                shape.enumerateHierarchy { node, _ in
                    guard let original = node.geometry, let copy = original.copy() as? SCNGeometry else { return }
                    nodes.append((node, original))
                    copy.materials = original.materials.map { material in
                        let tinted = material.copy() as! SCNMaterial
                        tinted.multiply.contents = tint == .selected ? NSColor(srgbRed: 0.55, green: 0.75, blue: 1, alpha: 1) : NSColor(srgbRed: 1, green: 0.55, blue: 0.5, alpha: 1)
                        tinted.emission.contents = tint == .selected ? NSColor(srgbRed: 0.02, green: 0.16, blue: 0.45, alpha: 1) : NSColor(srgbRed: 0.5, green: 0.03, blue: 0.02, alpha: 1)
                        return tinted
                    }
                    node.geometry = copy
                }
            }
            painted[link] = (tint, nodes)
        }
    }

    func collisionShapes(of link: String) -> [SCNNode] { shapes(of: link).filter { child in collisions.contains { $0 === child } } }

    private func shapes(of link: String) -> [SCNNode] {
        guard let node = links[link] else { return [] }
        return node.childNodes.filter { child in visuals.contains { $0 === child } || collisions.contains { $0 === child } }
    }

    public func triangles(of link: String) -> Int {
        var count = 0
        for shape in shapes(of: link) where !shape.isHidden {
            shape.enumerateHierarchy { node, _ in count += node.geometry?.elements.reduce(0) { $0 + $1.primitiveCount } ?? 0 }
        }
        return count
    }

    /// The longest side of the box around a link's shapes.
    func extent(of link: String) -> Float {
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for shape in shapes(of: link) {
            shape.enumerateHierarchy { node, _ in
                guard let box = node.geometry?.boundingBox else { return }
                let t = node.simdConvertTransform(matrix_identity_float4x4, to: shape.parent)
                for i in 0..<8 {
                    let p = t * SIMD4(Float(i & 1 == 0 ? box.min.x : box.max.x), Float(i & 2 == 0 ? box.min.y : box.max.y), Float(i & 4 == 0 ? box.min.z : box.max.z), 1)
                    low = simd_min(low, SIMD3(p.x, p.y, p.z)); high = simd_max(high, SIMD3(p.x, p.y, p.z))
                }
            }
        }
        return low.x.isFinite ? (high - low).max() : 0
    }

    public var showsCollisions = false {
        didSet {
            visuals.forEach { $0.isHidden = showsCollisions }
            collisions.forEach { $0.isHidden = !showsCollisions }
        }
    }

    /// Draws the axis of one joint over the robot, or none.
    public func showAxis(of name: String?) {
        axis.removeFromParentNode()
        guard let joint = robot.joints.first(where: { $0.name == name }), joint.moves, let node = links[joint.child] else { return }
        // The motion turns around the axis or slides along it, so the axis is the same in the moved link.
        axis.simdOrientation = simd_quatf(from: [0, 1, 0], to: joint.axis)
        axis.childNodes.last?.isHidden = joint.kind == .prismatic
        node.addChildNode(axis)
    }

    private lazy var axis: SCNNode = {
        let size = CGFloat(radius), node = SCNNode()
        let line = SCNNode(geometry: SCNCylinder(radius: size * 0.004, height: size * 0.36))
        let ring = SCNNode(geometry: SCNTorus(ringRadius: size * 0.08, pipeRadius: size * 0.005))
        for part in [line, ring] {
            part.geometry?.materials = [Look.axis]
            part.renderingOrder = 100
            part.castsShadow = false
            part.categoryBitMask = Overlays.category
            node.addChildNode(part)
        }
        return node
    }()

    // MARK: Building

    private func assemble() {
        for link in robot.links where links[link.name] == nil {
            let node = SCNNode()
            node.name = link.name
            links[link.name] = node
        }
        for joint in robot.joints {
            guard let parent = links[joint.parent], let child = links[joint.child], child.parent == nil, !parent.isInside(child) else { continue }
            parent.addChildNode(child)
            holder[joint.child] = joint.name
        }
        for node in links.values where node.parent == nil { world.addChildNode(node) }
    }

    private struct MeshKey: Hashable { var file: String, scale: SIMD3<Float> }

    private func load(_ finder: MeshFinder) {
        var keys: [MeshKey] = []
        for shape in robot.links.flatMap({ $0.visuals + $0.collisions }) {
            guard case .mesh(let file, let scale) = shape.geometry else { continue }
            let key = MeshKey(file: file, scale: scale)
            if !keys.contains(key) { keys.append(key) }
        }
        let files = keys.map { finder.find($0.file) }
        for (key, file) in zip(keys, files) { meshFiles[key.file] = file }
        var loaded = [SCNNode?](repeating: nil, count: keys.count)
        loaded.withUnsafeMutableBufferPointer { slots in
            nonisolated(unsafe) let slots = slots
            let keys = keys
            DispatchQueue.concurrentPerform(iterations: keys.count) { i in
                slots[i] = files[i].flatMap { MeshLoader.node(at: $0, scale: keys[i].scale) }
            }
        }
        let meshes = Dictionary(uniqueKeysWithValues: zip(keys, loaded))
        settleAxes(meshes)
        for (key, node) in zip(keys, loaded) where node == nil && !missing.contains(key.file) { missing.append(key.file) }

        for link in robot.links {
            guard let parent = links[link.name] else { continue }
            for (shapes, collision) in [(link.visuals, false), (link.collisions, true)] {
                for shape in shapes {
                    guard let node = node(for: shape, meshes, collision: collision) else { continue }
                    node.simdTransform = shape.origin * node.simdTransform
                    node.isHidden = collision
                    parent.addChildNode(node)
                    if collision { collisions.append(node) } else { visuals.append(node) }
                }
            }
        }
        // Some files only describe the shapes used for collisions.
        if visuals.isEmpty { collisions.forEach { $0.isHidden = false } }
    }

    /// Decides which axis is up in the robot's glTF files.
    private func settleAxes(_ meshes: [MeshKey: SCNNode?]) {
        var standing: [SCNNode] = [], boxes: [String: Box] = [:]
        for (key, node) in meshes {
            guard let axes = node?.childNode(withName: MeshLoader.standing, recursively: true) else { continue }
            standing.append(axes)
            boxes[key.file] = Box(around: axes, in: axes)
        }
        guard !standing.isEmpty else { return }
        filesHaveZUp = UpAxis.isZ(in: robot, boxes) { shape in
            switch shape.geometry {
            case .box(let size): return Box(half: size / 2)
            case .sphere(let radius): return Box(half: [radius, radius, radius])
            case .cylinder(let radius, let length): return Box(half: [radius, radius, length / 2])
            case .capsule(let radius, let length): return Box(half: [radius, radius, length / 2 + radius])
            case .mesh(let file, let scale): return boxes[file] == nil ? (meshes[MeshKey(file: file, scale: scale)] ?? nil).map { Box(around: $0) } : nil
            }
        }
        if filesHaveZUp { for axes in standing { axes.simdOrientation = simd_quatf(angle: 0, axis: [1, 0, 0]) } }
    }

    private func node(for shape: Robot.Shape, _ meshes: [MeshKey: SCNNode?], collision: Bool) -> SCNNode? {
        let node: SCNNode
        var ownColors = false
        switch shape.geometry {
        case .box(let size):
            node = SCNNode(geometry: SCNBox(width: CGFloat(size.x), height: CGFloat(size.y), length: CGFloat(size.z), chamferRadius: 0))
        case .sphere(let radius):
            let sphere = SCNSphere(radius: CGFloat(radius))
            sphere.segmentCount = 48
            node = SCNNode(geometry: sphere)
        case .cylinder(let radius, let length), .capsule(let radius, let length):
            if case .capsule = shape.geometry {
                node = SCNNode(geometry: SCNCapsule(capRadius: CGFloat(radius), height: CGFloat(length + 2 * radius)))
            } else {
                let cylinder = SCNCylinder(radius: CGFloat(radius), height: CGFloat(length))
                cylinder.radialSegmentCount = 48
                node = SCNNode(geometry: cylinder)
            }
            // They stand along Z in a URDF, along Y in SceneKit.
            node.simdOrientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
        case .mesh(let file, let scale):
            guard let mesh = meshes[MeshKey(file: file, scale: scale)] ?? nil else { return nil }
            node = mesh.clone()
            ownColors = mesh.name == MeshLoader.colored
        }
        let paint: SCNMaterial? = collision ? Look.collision
            : shape.color.map(Look.material) ?? (ownColors ? nil : Look.plain)
        if let paint {
            node.enumerateHierarchy { child, _ in
                // Clones share their geometry, so each gets its own copy to paint. The triangles stay shared.
                guard let geometry = child.geometry?.copy() as? SCNGeometry else { return }
                geometry.materials = [paint]
                child.geometry = geometry
            }
        }
        return node
    }

    private func measure() {
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for node in (visuals.isEmpty ? collisions : visuals) {
            node.enumerateHierarchy { child, _ in
                guard let geometry = child.geometry else { return }
                triangles += geometry.elements.reduce(0) { $0 + $1.primitiveCount }
                let (a, b) = geometry.boundingBox, transform = child.simdWorldTransform
                for corner in 0..<8 {
                    let p = SIMD4<Float>(Float(corner & 1 == 0 ? a.x : b.x), Float(corner & 2 == 0 ? a.y : b.y), Float(corner & 4 == 0 ? a.z : b.z), 1)
                    let q = transform * p
                    outline.append(SIMD3(q.x, q.y, q.z))
                    low = simd_min(low, outline.last!); high = simd_max(high, outline.last!)
                }
            }
        }
        guard low.x.isFinite else {
            // Nothing to draw, only joints: show the space around them.
            outline = [[-0.5, 0, -0.5], [0.5, 1, 0.5]]
            return bounds = (outline[0], outline[1])
        }
        bounds = (low, high)
    }

    var radius: Float { max(simd_length(bounds.max - bounds.min) / 2, 0.01) }
    var center: SIMD3<Float> { (bounds.min + bounds.max) / 2 }

    private func light() {
        scene.lightingEnvironment.contents = Look.studio
        scene.lightingEnvironment.intensity = 1.1

        let key = SCNLight()
        key.type = .directional
        key.intensity = 620
        key.castsShadow = true
        key.shadowMapSize = CGSize(width: 2048, height: 2048)
        key.shadowSampleCount = 16
        key.shadowRadius = 6
        key.shadowColor = NSColor.black.withAlphaComponent(0.35)
        key.automaticallyAdjustsShadowProjection = true
        let sun = SCNNode()
        sun.light = key
        sun.simdPosition = center + simd_normalize([0.7, 1.6, 0.9]) * radius * 4
        sun.simdLook(at: center)
        scene.rootNode.addChildNode(sun)

        let size = CGFloat(radius) * 9
        // Both are drawn before the robot and leave no depth behind, so they never cover it or each other.
        for (order, geometry) in [Look.grid(size, spacing: Look.spacing(for: radius)), Look.shadowPlane(size)].enumerated() {
            let plane = SCNNode(geometry: geometry)
            plane.simdOrientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
            plane.renderingOrder = order - 10
            plane.castsShadow = false
            plane.categoryBitMask = Overlays.category
            floorNode.addChildNode(plane)
        }
        floorNode.simdPosition = [center.x, bounds.min.y - radius * 0.002, center.z]
        scene.rootNode.addChildNode(floorNode)
    }
}

private extension SCNNode {
    func isInside(_ other: SCNNode) -> Bool {
        var node: SCNNode? = self
        while let current = node { if current === other { return true }; node = current.parent }
        return false
    }
}
