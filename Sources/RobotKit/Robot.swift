import Foundation
import simd

/// A robot as a URDF file describes it: rigid links held together by joints. Lengths are meters, angles radians.
public struct Robot: Sendable {
    public var name: String
    public var links: [Link]
    public var joints: [Joint]
    /// What a xacro template lets people choose. Empty for a plain URDF.
    public var arguments: [Xacro.Argument] = []
    /// Parts of a template that were left out, because their files aren't there.
    public var omissions: [String] = []
    /// Mistakes noticed while reading. `findings` has these and more.
    var remarks: [Finding] = []
    /// The files the description came from, the opened one first.
    public var files: [URL] = []
    /// The description without any template commands left.
    public var plainText = ""

    public struct Link: Sendable {
        public var name: String
        public var visuals: [Shape] = []
        public var collisions: [Shape] = []
        public var inertia: Inertia?
        public var mass: Double? { inertia?.mass }
    }

    /// How heavy a link is and where. The matrix is about the center of mass, in the axes of `origin`.
    public struct Inertia: Sendable {
        public var mass: Double
        public var origin: simd_float4x4
        public var matrix: simd_double3x3
    }

    public struct Shape: Sendable {
        public var origin: simd_float4x4
        public var geometry: Geometry
        /// Red, green, blue and opacity. Nil when the file gives none, so a mesh keeps its own.
        public var color: SIMD4<Float>?
    }

    public enum Geometry: Sendable, Equatable {
        case box(SIMD3<Float>)
        case cylinder(radius: Float, length: Float)
        case capsule(radius: Float, length: Float)
        case sphere(radius: Float)
        /// The file name exactly as written, often `package://…`.
        case mesh(String, scale: SIMD3<Float>)
    }

    public struct Joint: Sendable, Identifiable {
        public enum Kind: String, Sendable { case fixed, revolute, continuous, prismatic, floating, planar }
        public var name: String
        public var kind: Kind
        public var parent: String
        public var child: String
        public var origin: simd_float4x4
        public var axis: SIMD3<Float>
        public var limits: ClosedRange<Double>?
        public var mimic: Mimic?
        public var id: String { name }

        /// Turns or slides along one axis.
        public var moves: Bool { kind == .revolute || kind == .continuous || kind == .prismatic }

        /// The values a slider offers. A joint without limits turns once around, or slides a meter each way.
        public var range: ClosedRange<Double> {
            limits ?? (kind == .prismatic ? -1...1 : -Double.pi...Double.pi)
        }

        /// Where the joint rests: zero, or the nearest value its limits allow.
        public var rest: Double { limits.map { min(max(0, $0.lowerBound), $0.upperBound) } ?? 0 }

        public func motion(at value: Double) -> simd_float4x4 {
            switch kind {
            case .revolute, .continuous: return simd_float4x4(simd_quatf(angle: Float(value), axis: axis))
            case .prismatic: return simd_float4x4(translation: axis * Float(value))
            case .fixed, .floating, .planar: return matrix_identity_float4x4
            }
        }
    }

    /// A joint that follows another one, such as the second finger of a gripper.
    public struct Mimic: Sendable {
        public var joint: String
        public var multiplier: Double
        public var offset: Double
    }

    /// The joints a person can move: those that aren't fixed and don't follow another.
    public var controls: [Joint] { joints.filter { $0.moves && $0.mimic == nil } }

    /// Links that hang on no other link. A valid file has one.
    public var roots: [String] {
        let names = Set(links.map(\.name)), held = Set(joints.filter { names.contains($0.parent) }.map(\.child))
        return links.map(\.name).filter { !held.contains($0) }
    }

    public var mass: Double { links.compactMap(\.mass).filter { $0 > 0 }.reduce(0, +) }

    /// Every joint's value once the ones that follow others are worked out.
    public func values(for pose: [String: Double]) -> [String: Double] {
        let byName = Dictionary(joints.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var result: [String: Double] = [:]
        func value(_ joint: Joint, _ depth: Int) -> Double {
            if let known = result[joint.name] { return known }
            // The depth guards against joints that follow each other in a circle.
            guard let mimic = joint.mimic, let leader = byName[mimic.joint], depth < joints.count else {
                return pose[joint.name] ?? joint.rest
            }
            return value(leader, depth + 1) * mimic.multiplier + mimic.offset
        }
        for joint in joints where joint.moves { result[joint.name] = value(joint, 0) }
        return result
    }
}

extension simd_float4x4 {
    init(translation t: SIMD3<Float>) {
        self = matrix_identity_float4x4
        columns.3 = SIMD4(t, 1)
    }

    /// URDF's `xyz` and `rpy`: roll about X, then pitch about Y, then yaw about Z, all in the parent's axes.
    init(xyz: SIMD3<Float>, rpy: SIMD3<Float>) {
        let turn = simd_quatf(angle: rpy.z, axis: [0, 0, 1]) * simd_quatf(angle: rpy.y, axis: [0, 1, 0]) * simd_quatf(angle: rpy.x, axis: [1, 0, 0])
        self = simd_float4x4(turn)
        columns.3 = SIMD4(xyz, 1)
    }
}
