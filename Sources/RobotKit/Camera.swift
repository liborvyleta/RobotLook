import AppKit
import SceneKit
import simd

extension RobotScene {
    /// Looks at the robot from the front, a little from its left and from above.
    static let view = simd_normalize(SIMD3<Float>(1, 0.34, 0.72))

    /// A camera with the whole robot in the picture.
    public func camera(aspect: Float, margin: Float = 1.12) -> SCNNode {
        let node = SCNNode(), camera = SCNCamera()
        camera.fieldOfView = 30
        camera.projectionDirection = .vertical
        camera.zNear = Double(radius) * 0.01
        camera.zFar = Double(radius) * 60
        camera.wantsHDR = false
        node.camera = camera

        // The four edges of the picture each touch the part that sticks out the most.
        let back = Self.view, right = simd_normalize(simd_cross([0, 1, 0], back)), up = simd_cross(back, right)
        let tall = tan(Float(15) * .pi / 180) / margin, wide = tall * aspect
        func fit(_ side: SIMD3<Float>, _ slope: Float) -> (middle: Float, back: Float) {
            var plus = -Float.infinity, minus = plus
            for p in outline {
                let across = simd_dot(p, side), near = simd_dot(p, back) * slope
                plus = max(plus, across + near); minus = max(minus, near - across)
            }
            return ((plus - minus) / 2, (plus + minus) / 2 / slope)
        }
        let x = fit(right, wide), y = fit(up, tall)
        node.simdPosition = right * x.middle + up * y.middle + back * max(x.back, y.back, simd_dot(center, back) + radius * 0.2)
        node.simdOrientation = simd_quatf(simd_float3x3(right, up, back))
        return node
    }

    /// A still picture, for icons and tests.
    public func picture(size: CGSize, floor showsFloor: Bool = true) -> CGImage? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let renderer = SCNRenderer(device: device)
        renderer.scene = scene
        let eye = camera(aspect: Float(size.width / size.height), margin: showsFloor ? 1.12 : 1.04)
        scene.rootNode.addChildNode(eye)
        floorNode.isHidden = !showsFloor
        defer { eye.removeFromParentNode(); floorNode.isHidden = false }
        renderer.pointOfView = eye
        return renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X).cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

extension RobotView {
    /// What the view shows, large enough for a slide or a paper.
    public func picture(isClear: Bool) -> NSImage? {
        guard let robot, let device, bounds.width > 0 else { return nil }
        let renderer = SCNRenderer(device: device), scale = max(2, 2400 / bounds.width)
        renderer.scene = robot.scene
        renderer.pointOfView = pointOfView
        let backdrop = robot.scene.background.contents
        if isClear { robot.scene.background.contents = NSColor.clear; robot.floorNode.isHidden = true }
        defer { robot.scene.background.contents = backdrop; robot.floorNode.isHidden = false }
        return renderer.snapshot(atTime: 0, with: CGSize(width: bounds.width * scale, height: bounds.height * scale), antialiasingMode: .multisampling4X)
    }
}
