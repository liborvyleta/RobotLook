import Foundation
import simd

/// Something in a robot file that its author will want to know.
public struct Finding: Sendable, Identifiable, Equatable {
    public enum Weight: Int, Sendable { case wrong, unclear }
    public var weight: Weight
    public var text: String
    /// What it is about, to show it in the picture.
    public var link: String?, joint: String?
    public var id: String { text }

    init(_ weight: Weight, _ text: String, link: String? = nil, joint: String? = nil) {
        self.weight = weight; self.text = text; self.link = link; self.joint = joint
    }
}

extension Robot {
    /// Everything that looks wrong in the description, the worst first. It says nothing about files, those are the scene's business.
    public var findings: [Finding] {
        var result = remarks
        let names = Set(links.map(\.name)), jointNames = Set(joints.map(\.name))
        for name in repeated(links.map(\.name)) { result.append(Finding(.wrong, "Several links are called “\(name)”", link: name)) }
        for name in repeated(joints.map(\.name)) { result.append(Finding(.wrong, "Several joints are called “\(name)”", joint: name)) }
        for joint in joints {
            for link in [joint.parent, joint.child] where !names.contains(link) {
                result.append(Finding(.wrong, "“\(joint.name)” connects the link “\(link)”, which doesn’t exist", joint: joint.name))
            }
            if let leader = joint.mimic?.joint, !jointNames.contains(leader) {
                result.append(Finding(.wrong, "“\(joint.name)” follows the joint “\(leader)”, which doesn’t exist", joint: joint.name))
            }
        }
        for name in repeated(joints.map(\.child)) { result.append(Finding(.wrong, "The link “\(name)” has several parent joints", link: name)) }
        if roots.isEmpty { result.append(Finding(.wrong, "The joints form a circle, so no link is the base")) }
        if roots.count > 1 {
            let some = roots.prefix(3).map { "“\($0)”" }.joined(separator: ", ")
            result.append(Finding(.wrong, "The robot is in \(roots.count) separate pieces, which start with \(some)\(roots.count > 3 ? "…" : "")", link: roots[1]))
        }

        let moved = Set(joints.filter { $0.kind != .fixed }.map(\.child))
        // A model made only for looking at has no masses at all. That is fine.
        if links.contains(where: { $0.inertia != nil }) {
            for link in links where moved.contains(link.name) && link.inertia == nil {
                result.append(Finding(.unclear, "“\(link.name)” moves but has no mass. Simulators can refuse that.", link: link.name))
            }
        }
        for link in links {
            guard let inertia = link.inertia else { continue }
            if inertia.mass < 0 || !inertia.mass.isFinite { result.append(Finding(.wrong, "The mass of “\(link.name)” is \(inertia.mass.formatted()) kg", link: link.name)) }
            else if inertia.mass == 0, moved.contains(link.name) { result.append(Finding(.unclear, "“\(link.name)” moves but weighs nothing. Simulators can refuse that.", link: link.name)) }
            // Points that only mark a place, such as the tip of a tool, are often written like this. They don't move by themselves.
            else if inertia.isNothing, !moved.contains(link.name) { continue }
            else if inertia.mass > 0, let reason = inertia.impossible { result.append(Finding(.wrong, "No real object has the inertia of “\(link.name)”: \(reason)", link: link.name)) }
        }
        return result.sorted { $0.weight.rawValue < $1.weight.rawValue }
    }

    private func repeated(_ names: [String]) -> [String] {
        var seen: Set<String> = [], twice: [String] = []
        for name in names where !seen.insert(name).inserted && !twice.contains(name) { twice.append(name) }
        return twice
    }
}

extension Robot.Inertia {
    /// The moments about the three axes that suit the object best, and those axes.
    var principal: (moments: SIMD3<Double>, axes: simd_double3x3) {
        // Jacobi's method: turns away the largest number beside the diagonal until none is left.
        var a = matrix, axes = matrix_identity_double3x3
        for _ in 0..<40 {
            let sides = [(0, 1), (0, 2), (1, 2)], (p, q) = sides.max { abs(a[$0.1][$0.0]) < abs(a[$1.1][$1.0]) }!
            guard abs(a[q][p]) > 1e-14 * (abs(a[0][0]) + abs(a[1][1]) + abs(a[2][2])) else { break }
            let angle = 0.5 * atan2(2 * a[q][p], a[q][q] - a[p][p])
            var turn = matrix_identity_double3x3
            turn[p][p] = cos(angle); turn[q][q] = cos(angle)
            turn[q][p] = sin(angle); turn[p][q] = -sin(angle)
            a = turn.transpose * a * turn
            axes = axes * turn
        }
        return ([a[0][0], a[1][1], a[2][2]], axes)
    }

    /// Next to no mass and no inertia at all.
    var isNothing: Bool { mass < 1e-3 && matrix == simd_double3x3() }

    /// Why no object can have this inertia, or nil when one can.
    var impossible: String? {
        let m = principal.moments, sorted = [m.x, m.y, m.z].sorted()
        guard sorted.allSatisfy(\.isFinite) else { return "it isn’t a number" }
        if sorted[2] == 0 { return "it is zero" }
        if sorted[0] <= 0 { return "it has to be above zero in every direction" }
        // Files are rounded, so a hair over the edge is fine.
        return sorted[0] + sorted[1] < sorted[2] * 0.98 ? "one moment is larger than the other two together" : nil
    }

    /// The sides of a box with the same mass and inertia.
    var box: SIMD3<Double>? {
        guard mass > 0, impossible == nil else { return nil }
        let m = principal.moments, k = 6 / mass
        return [max(k * (m.y + m.z - m.x), 0).squareRoot(), max(k * (m.x + m.z - m.y), 0).squareRoot(), max(k * (m.x + m.y - m.z), 0).squareRoot()]
    }
}
