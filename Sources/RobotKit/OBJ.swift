import Foundation
import simd

/// Reads Wavefront files (.obj) and the colors that belong to them (.mtl).
///
/// SceneKit can read these files too, but makes many of them glow white.
final class OBJ {
    /// Three corners per triangle, one part per material.
    private(set) var parts: [MeshPart] = []

    /// `read` gives the content of a file named by this one.
    init?(_ data: Data, read: (String) -> Data?) {
        var points: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], coordinates: [SIMD2<Float>] = []
        // A corner is the places of its point, coordinate and normal in the lists above. A missing one is -1.
        var corners: [[SIMD3<Int32>]] = [], materials: [String: Int] = [:], paints: [String: MeshPart.Paint] = [:], names: [String] = [], current = -1
        func use(_ name: String) {
            if let known = materials[name] { current = known; return }
            current = corners.count
            materials[name] = current
            names.append(name)
            corners.append([])
        }

        (data + [0]).withUnsafeBytes { bytes in
            var line = Line(at: bytes.bindMemory(to: CChar.self).baseAddress!)
            var face: [SIMD3<Int32>] = []
            repeat {
                switch line.word() {
                case "v": points.append([line.float() ?? 0, line.float() ?? 0, line.float() ?? 0])
                case "vn": normals.append([line.float() ?? 0, line.float() ?? 0, line.float() ?? 0])
                case "vt": coordinates.append([line.float() ?? 0, 1 - (line.float() ?? 0)])
                case "f":
                    face.removeAll(keepingCapacity: true)
                    // Numbers count from one, or back from the latest when negative.
                    func place(_ number: Int, _ count: Int) -> Int32 {
                        let place = number < 0 ? count + number : number - 1
                        return place >= 0 && place < count ? Int32(place) : -1
                    }
                    while let (point, coordinate, normal) = line.corner() {
                        face.append([place(point, points.count), place(coordinate, coordinates.count), place(normal, normals.count)])
                    }
                    // A face that names a point that isn't there is left out, not the whole file.
                    guard face.count > 2, !face.contains(where: { $0.x < 0 }) else { break }
                    if current < 0 { use("") }
                    corners[current] += face.count == 3 ? face : Face.triangles(face.map { points[Int($0.x)] }).map { face[$0] }
                case "usemtl": use(line.rest())
                case "mtllib":
                    let name = line.rest()
                    // Several files, or one with spaces in its name.
                    for data in read(name).map({ [$0] }) ?? name.split(separator: " ").compactMap({ read(String($0)) }) {
                        paints.merge(Self.paints(data)) { old, _ in old }
                    }
                default: break
                }
            } while line.next()
        }

        for (name, corners) in zip(names, corners) where !corners.isEmpty {
            var part = MeshPart(transform: matrix_identity_float4x4)
            part.positions = corners.map { points[Int($0.x)] }
            // Some files bring one material and forget to say that it is used.
            part.paint = paints[name] ?? (name.isEmpty && paints.count == 1 ? paints.first?.value : nil) ?? MeshPart.Paint()
            if part.paint.picture != nil, corners.allSatisfy({ $0.y >= 0 }) { part.coordinates = corners.map { coordinates[Int($0.y)] } }
            if corners.allSatisfy({ $0.z >= 0 && simd_length_squared(normals[Int($0.z)]) > 0 }) {
                part.normals = corners.map { simd_normalize(normals[Int($0.z)]) }
            } else { part.smoothen() }
            parts.append(part)
        }
        guard !parts.isEmpty else { return nil }
    }

    /// The materials in an .mtl file by name.
    static func paints(_ data: Data) -> [String: MeshPart.Paint] {
        var result: [String: MeshPart.Paint] = [:], name: String?, color: SIMD3<Float>?, alpha: Float = 1, picture: String?
        func finish() {
            guard let name else { return }
            let gray = SIMD3(Look.gray.x, Look.gray.y, Look.gray.z)
            result[name] = MeshPart.Paint(color: color == nil && alpha == 1 ? nil : SIMD4(color ?? gray, alpha), picture: picture.map(MeshPart.Picture.file))
        }
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard let end = line.firstIndex(where: \.isWhitespace) else { continue }
            let value = line[end...].trimmingCharacters(in: .whitespaces), numbers = value.split(whereSeparator: \.isWhitespace).compactMap { Float($0) }
            switch line[..<end].lowercased() {
            case "newmtl": finish(); name = value; color = nil; alpha = 1; picture = nil
            case "kd" where numbers.count == 3: color = simd_clamp(SIMD3(numbers[0], numbers[1], numbers[2]), .zero, .one)
            // Nobody draws a part that can't be seen at all. That comes from programs that count the other way.
            case "d": if let d = numbers.last, d > 0, d < 1 { alpha = d }
            case "tr": if let t = numbers.last, t > 0, t < 1, alpha == 1 { alpha = 1 - t }
            case "map_kd":
                // Options come before the name: "-s 2 2 1 wood.png".
                var words = value.split(separator: " ")
                while words.count > 1, words[0].hasPrefix("-") {
                    words.removeFirst()
                    while words.count > 1, Float(words[0]) != nil || ["on", "off"].contains(words[0]) { words.removeFirst() }
                }
                picture = words.joined(separator: " ")
            default: break
            }
        }
        finish()
        return result
    }

    /// Walks through the text without making a string of every number. The text ends with a zero.
    private struct Line {
        var at: UnsafePointer<CChar>
        init(at start: UnsafePointer<CChar>) { at = start }

        private static let newline = CChar(10), back = CChar(92), slash = CChar(47)
        private var isBlank: Bool { at.pointee == 32 || at.pointee == 9 || at.pointee == 13 }
        private var isEnd: Bool { at.pointee == 0 || at.pointee == Self.newline }

        private mutating func skip() {
            while true {
                if isBlank { at += 1 } else if at.pointee == Self.back, at[1] == Self.newline { at += 2 } else if at.pointee == Self.back, at[1] == 13, at[2] == Self.newline { at += 3 } else { return }
            }
        }

        /// Goes to the next line. False at the end of the text.
        mutating func next() -> Bool {
            while !isEnd { at += 1 }
            guard at.pointee != 0 else { return false }
            at += 1
            return true
        }

        mutating func word() -> String {
            skip()
            let start = at
            while !isEnd, !isBlank, at - start < 8 { at += 1 }
            return String(decoding: UnsafeRawBufferPointer(start: start, count: at - start), as: UTF8.self)
        }

        mutating func rest() -> String {
            skip()
            let start = at
            while !isEnd { at += 1 }
            return String(decoding: UnsafeRawBufferPointer(start: start, count: at - start), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        mutating func float() -> Float? {
            skip()
            guard !isEnd else { return nil }
            var end: UnsafeMutablePointer<CChar>?
            let number = strtof(at, &end)
            guard let end, UnsafePointer(end) != at else { return nil }
            at = UnsafePointer(end)
            return number
        }

        /// "1", "1/2", "1//3" or "1/2/3". A number that isn't there is zero.
        mutating func corner() -> (Int, Int, Int)? {
            skip()
            func number() -> Int {
                guard at.pointee == 45 || at.pointee == 43 || (48...57).contains(at.pointee) else { return 0 }
                var end: UnsafeMutablePointer<CChar>?
                let number = strtol(at, &end, 10)
                if let end { at = UnsafePointer(end) }
                return number
            }
            let start = at, point = number()
            guard at != start else { return nil }
            var others = [0, 0]
            for i in 0..<2 where at.pointee == Self.slash { at += 1; others[i] = number() }
            return (point, others[0], others[1])
        }
    }
}
