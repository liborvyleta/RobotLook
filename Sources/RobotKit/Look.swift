import AppKit
import SceneKit

/// Materials, light and floor, the same in the app, the preview and the icons.
enum Look {
    static func material(_ color: SIMD4<Float>) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = NSColor(srgbRed: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1)
        material.roughness.contents = 0.5
        material.metalness.contents = 0.1
        if color.w < 1 {
            material.transparency = CGFloat(max(color.w, 0.05))
            material.writesToDepthBuffer = false
        }
        return material
    }

    /// For parts the file gives no color.
    static let gray: SIMD4<Float> = [0.72, 0.74, 0.77, 1]
    static let plain = material(gray)

    static let collision: SCNMaterial = {
        let paint = material([0.98, 0.55, 0.15, 1])
        paint.isDoubleSided = true
        return paint
    }()

    static let axis: SCNMaterial = {
        let paint = SCNMaterial()
        paint.lightingModel = .constant
        paint.diffuse.contents = NSColor.systemBlue
        paint.readsFromDepthBuffer = false
        return paint
    }()

    /// Surroundings to reflect: a bright ceiling, a soft window on each side and a darker floor.
    static let studio: NSImage = image(512, 256) { context, w, h in
        let stops: [CGFloat] = [0, 0.45, 0.55, 1]
        let grays: [CGFloat] = [0.22, 0.42, 0.62, 0.98]
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: grays.map { CGColor(srgbRed: $0, green: $0, blue: $0 * 1.02, alpha: 1) } as CFArray, locations: stops)!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: h), options: [])
        context.setShadow(offset: .zero, blur: 24, color: CGColor(gray: 1, alpha: 1))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        for x in [0.12, 0.62] { context.fill(CGRect(x: w * x, y: h * 0.55, width: w * 0.12, height: h * 0.28)) }
    }

    /// Behind the robot. Both are mid tones, so black and white parts stand out.
    static func backdrop(dark: Bool) -> NSImage {
        image(64, 512) { context, w, h in
            let colors = dark ? [CGColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1), CGColor(srgbRed: 0.27, green: 0.29, blue: 0.33, alpha: 1)]
                : [CGColor(srgbRed: 0.78, green: 0.81, blue: 0.85, alpha: 1), CGColor(srgbRed: 0.95, green: 0.96, blue: 0.98, alpha: 1)]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 0.75])!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: h), options: [.drawsAfterEndLocation])
        }
    }

    /// Catches the shadow and nothing else.
    static func shadowPlane(_ size: CGFloat) -> SCNPlane {
        let plane = SCNPlane(width: size, height: size), material = SCNMaterial()
        material.lightingModel = .shadowOnly
        material.writesToDepthBuffer = false
        plane.materials = [material]
        return plane
    }

    /// A round length whose squares look right under a robot of this size.
    static func spacing(for radius: Float) -> Float {
        [0.01, 0.05, 0.1, 0.25, 0.5, 1, 2, 5, 10].min { abs($0 - radius / 3) < abs($1 - radius / 3) }!
    }

    /// Lines that fade out before the edge, one line per `spacing` meters.
    static func grid(_ size: CGFloat, spacing: Float) -> SCNPlane {
        let plane = SCNPlane(width: size, height: size), material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = image(2048, 2048) { context, w, h in
            let step = w * CGFloat(spacing) / size
            context.setStrokeColor(CGColor(gray: 0.5, alpha: 1))
            context.setLineWidth(2.5)
            var offset: CGFloat = 0
            while offset < w / 2 {
                for at in [w / 2 + offset, w / 2 - offset] {
                    context.move(to: CGPoint(x: at, y: 0)); context.addLine(to: CGPoint(x: at, y: h))
                    context.move(to: CGPoint(x: 0, y: at)); context.addLine(to: CGPoint(x: w, y: at))
                }
                offset += step
            }
            context.strokePath()
            context.setBlendMode(.destinationIn)
            let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [CGColor(gray: 0, alpha: 0.55), CGColor(gray: 0, alpha: 0)] as CFArray, locations: [0.05, 1])!
            context.drawRadialGradient(fade, startCenter: CGPoint(x: w / 2, y: h / 2), startRadius: 0, endCenter: CGPoint(x: w / 2, y: h / 2), endRadius: w / 2, options: [.drawsAfterEndLocation])
        }
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 8
        material.writesToDepthBuffer = false
        material.isDoubleSided = true
        plane.materials = [material]
        return plane
    }

    private static func image(_ width: Int, _ height: Int, _ draw: (CGContext, CGFloat, CGFloat) -> Void) -> NSImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(context, CGFloat(width), CGFloat(height))
        return NSImage(cgImage: context.makeImage()!, size: NSSize(width: width, height: height))
    }
}
