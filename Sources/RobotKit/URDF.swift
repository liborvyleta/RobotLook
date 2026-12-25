import Foundation
import simd

/// Reads URDF files.
public enum URDF {
    public enum Problem: LocalizedError, Equatable {
        case notXML(line: Int?)
        case notARobot(root: String)
        case onlyMacros
        case empty

        public var errorDescription: String? {
            switch self {
            case .notXML(let line?): return "The file isn’t valid XML. The first mistake is near line \(line)."
            case .notXML(nil): return "The file isn’t valid XML."
            case .notARobot(let root): return "The file describes a “\(root)”, not a robot."
            case .onlyMacros: return "This template only holds building blocks for other files. Open the one that puts the robot together."
            case .empty: return "The robot in this file has no links."
            }
        }
    }

    /// For the Finder preview, where nobody can answer: takes the first name that works when a template needs one.
    public static func anyRobot(at url: URL) throws -> Robot {
        var arguments: [String: String] = [:]
        while true {
            do { return try robot(at: url, arguments: arguments) } catch let problem as Xacro.Problem {
                guard let choice = problem.choice, arguments[choice.argument] == nil else { throw problem }
                arguments[choice.argument] = choice.values[0]
            }
        }
    }

    /// `arguments` are the settings of a xacro template that differ from its own.
    public static func robot(at url: URL, arguments: [String: String] = [:]) throws -> Robot {
        try robot(from: Data(contentsOf: url), file: url, arguments: arguments)
    }

    public static func robot(from data: Data, file: URL? = nil, arguments: [String: String] = [:]) throws -> Robot {
        let document: XMLDocument
        do { document = try xml(data) }
        catch { throw Problem.notXML(line: line(in: error)) }
        guard var root = document.rootElement() else { throw Problem.notXML(line: nil) }
        guard root.name == "robot" else { throw Problem.notARobot(root: root.name ?? "?") }
        var template: Xacro.Result?
        if data.range(of: Data("<xacro:".utf8)) != nil || file?.pathExtension.lowercased() == "xacro" {
            template = try Xacro.expand(root, file: file ?? URL(fileURLWithPath: "/robot.xacro"), arguments: arguments)
            root = template!.root
        }

        var palette: [String: SIMD4<Float>] = [:]
        // A material can be defined anywhere and used by its name anywhere else.
        for material in (try? root.nodes(forXPath: ".//material")) ?? [] {
            guard let material = material as? XMLElement, let name = material["name"], let color = color(of: material) else { continue }
            if palette[name] == nil || material.parent === root { palette[name] = color }
        }

        let links = root.elements(forName: "link").map { link in
            Robot.Link(
                name: link["name"] ?? "",
                visuals: link.elements(forName: "visual").compactMap { shape($0, palette) },
                collisions: link.elements(forName: "collision").compactMap { shape($0, palette) },
                inertia: link.first("inertial").flatMap(inertia))
        }
        guard !links.isEmpty else { throw template == nil ? Problem.empty : .onlyMacros }
        // Joints also appear inside <transmission> and the like. Only those right in the robot hold links.
        let joints = root.elements(forName: "joint")
        var robot = Robot(name: root["name"] ?? "", links: links, joints: joints.compactMap(joint))
        robot.remarks = joints.compactMap(remark)
        if ((try? root.nodes(forXPath: ".//color")) ?? []).contains(where: { ($0 as? XMLElement)?["rgba"].map(numbers)?.prefix(3).max() ?? 0 > 1 }) {
            robot.remarks.append(Finding(.unclear, "Some colors go up to 255. URDF counts them from 0 to 1, so others may show white."))
        }
        robot.arguments = template?.arguments ?? []
        robot.omissions = template?.warnings ?? []
        robot.files = template?.files ?? [file].compactMap { $0 }
        if template != nil { robot.plainText = "<?xml version=\"1.0\"?>\n" + root.xmlString(options: .nodePrettyPrint) + "\n" }
        return robot
    }

    static func xml(_ data: Data) throws -> XMLDocument {
        let options: XMLNode.Options = [.nodeLoadExternalEntitiesNever]
        do { return try XMLDocument(data: data, options: options) } catch {
            // Robot tools are less strict than XML. They accept a line before <?xml …?>, and names like "sensor:camera" that
            // nothing explains. Try again without both. Line breaks stay, so line numbers in messages are still true.
            guard var text = String(data: data, encoding: .utf8) else { throw error }
            if let start = text.range(of: "<?xml"), let end = text.range(of: "?>", range: start.upperBound..<text.endIndex),
               text[..<start.lowerBound].allSatisfy({ $0.isWhitespace || $0 == "\u{FEFF}" }) {
                text = text[..<end.upperBound].filter(\.isNewline) + text[end.upperBound...]
            }
            text.replace(#/(<\/?|\s)(?!xacro:|xmlns:)([A-Za-z_]\w*):(?=[A-Za-z_][\w.-]*[\s=>\/])/#) { "\($0.1)\($0.2)_" }
            if text.contains("<xacro:"), !text.contains("xmlns:xacro"), let root = text.firstRange(of: "<robot") {
                text.replaceSubrange(root, with: "<robot xmlns:xacro=\"http://www.ros.org/wiki/xacro\"")
            }
            return try XMLDocument(data: Data(text.utf8), options: options)
        }
    }

    private static func line(in error: Error) -> Int? {
        // Foundation only says it in words: "Line 12: …".
        let text = (error as NSError).localizedDescription
        guard let match = text.firstMatch(of: #/[Ll]ine (\d+)/#) else { return nil }
        return Int(match.1)
    }

    private static func joint(_ element: XMLElement) -> Robot.Joint? {
        guard let parent = element.first("parent")?["link"], let child = element.first("child")?["link"] else { return nil }
        var axis = element.first("axis")?["xyz"].flatMap(vector) ?? [1, 0, 0]
        axis = simd_length(axis) > 0 ? simd_normalize(axis) : [1, 0, 0]
        let kind = element["type"].flatMap(Robot.Joint.Kind.init) ?? .fixed
        var limits: ClosedRange<Double>?
        if kind != .continuous, let limit = element.first("limit") {
            let lower = limit["lower"].flatMap(Double.init) ?? 0, upper = limit["upper"].flatMap(Double.init) ?? 0
            if lower < upper { limits = lower...upper }
        }
        let mimic = element.first("mimic").flatMap { mimic in
            mimic["joint"].map {
                Robot.Mimic(joint: $0, multiplier: mimic["multiplier"].flatMap(Double.init) ?? 1, offset: mimic["offset"].flatMap(Double.init) ?? 0)
            }
        }
        return Robot.Joint(name: element["name"] ?? child, kind: kind, parent: parent, child: child, origin: origin(element), axis: axis, limits: limits, mimic: mimic)
    }

    /// What is wrong with a joint that can still be shown.
    private static func remark(_ element: XMLElement) -> Finding? {
        let name = element["name"] ?? "", type = element["type"]
        func says(_ text: String) -> Finding { Finding(.wrong, text, joint: name) }
        guard element.first("parent")?["link"] != nil, element.first("child")?["link"] != nil else { return says("The joint “\(name)” doesn’t say which links it holds") }
        guard let type, let kind = Robot.Joint.Kind(rawValue: type) else { return says("The joint “\(name)” has an unknown type “\(type ?? "")”") }
        guard kind == .revolute || kind == .prismatic || kind == .continuous else { return nil }
        if let axis = element.first("axis")?["xyz"], vector(axis).map(simd_length) ?? 0 == 0 { return says("The axis of “\(name)” has no direction") }
        guard kind != .continuous else { return nil }
        guard let limit = element.first("limit") else { return Finding(.unclear, "“\(name)” has no limits. URDF asks for them in this type of joint.", joint: name) }
        let lower = limit["lower"].flatMap(Double.init) ?? 0, upper = limit["upper"].flatMap(Double.init) ?? 0
        if lower > upper { return says("The lower limit of “\(name)” is above the upper one") }
        return lower == upper ? Finding(.unclear, "“\(name)” can’t move, both its limits are \(lower.formatted())", joint: name) : nil
    }

    private static func inertia(_ element: XMLElement) -> Robot.Inertia? {
        guard let mass = element.first("mass")?["value"].flatMap(Double.init) else { return nil }
        let matrix = element.first("inertia")
        func m(_ name: String) -> Double { matrix?[name].flatMap(Double.init) ?? 0 }
        return Robot.Inertia(mass: mass, origin: origin(element), matrix: simd_double3x3(rows: [
            [m("ixx"), m("ixy"), m("ixz")], [m("ixy"), m("iyy"), m("iyz")], [m("ixz"), m("iyz"), m("izz")],
        ]))
    }

    private static func shape(_ element: XMLElement, _ palette: [String: SIMD4<Float>]) -> Robot.Shape? {
        guard let geometry = element.first("geometry").flatMap(geometry) else { return nil }
        let material = element.first("material")
        let color = material.flatMap(color) ?? material?["name"].flatMap { palette[$0] }
        return Robot.Shape(origin: origin(element), geometry: geometry, color: color)
    }

    private static func geometry(_ element: XMLElement) -> Robot.Geometry? {
        func number(_ e: XMLElement, _ name: String) -> Float? { e[name].flatMap(Float.init) }
        for shape in (element.children ?? []).compactMap({ $0 as? XMLElement }) {
            switch shape.name {
            case "box": return shape["size"].flatMap(vector).map(Robot.Geometry.box)
            case "sphere": return number(shape, "radius").map { .sphere(radius: $0) }
            case "cylinder", "capsule":
                guard let radius = number(shape, "radius"), let length = number(shape, "length") else { return nil }
                return shape.name == "capsule" ? .capsule(radius: radius, length: length) : .cylinder(radius: radius, length: length)
            case "mesh":
                guard let file = shape["filename"], !file.isEmpty else { return nil }
                return .mesh(file, scale: shape["scale"].flatMap(vector) ?? [1, 1, 1])
            default: continue
            }
        }
        return nil
    }

    private static func color(of material: XMLElement) -> SIMD4<Float>? {
        guard let parts = material.first("color")?["rgba"].map(numbers), parts.count >= 3 else { return nil }
        let color = SIMD4(parts[0], parts[1], parts[2], parts.count > 3 ? parts[3] : 1)
        // Some files count up to 255 as painting programs do.
        let most: Float = max(color.x, color.y, color.z) > 1 ? 255 : 1
        return simd_clamp(SIMD4(color.x / most, color.y / most, color.z / most, color.w > 1 ? 1 : color.w), .zero, .one)
    }

    private static func origin(_ element: XMLElement) -> simd_float4x4 {
        let origin = element.first("origin")
        return simd_float4x4(xyz: origin?["xyz"].flatMap(vector) ?? .zero, rpy: origin?["rpy"].flatMap(vector) ?? .zero)
    }

    private static func numbers(_ text: String) -> [Float] {
        text.split(whereSeparator: \.isWhitespace).compactMap { Float($0) }
    }

    private static func vector(_ text: String) -> SIMD3<Float>? {
        let parts = numbers(text)
        // Some exporters write a single scale for all three axes.
        if parts.count == 1 { return SIMD3(repeating: parts[0]) }
        return parts.count == 3 ? SIMD3(parts[0], parts[1], parts[2]) : nil
    }
}
