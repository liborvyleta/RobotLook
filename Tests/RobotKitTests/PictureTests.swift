import XCTest
import simd
@testable import RobotKit

/// Draws real robots to look at. ROBOTS is a text file with one URDF path per line, PICTURES the folder for the pictures.
final class PictureTests: XCTestCase {
    func testDraw() throws {
        let env = ProcessInfo.processInfo.environment
        guard let list = env["ROBOTS"], let out = env["PICTURES"] else { throw XCTSkip("no robots given") }
        let files = try String(contentsOfFile: list, encoding: .utf8).split(separator: "\n").map(String.init)
        for (index, file) in files.enumerated() {
            autoreleasepool {
                let url = URL(fileURLWithPath: file), start = ContinuousClock.now
                do {
                    let robot = try URDF.anyRobot(at: url), scene = RobotScene(robot: robot, file: url)
                    let built = ContinuousClock.now - start
                    scene.scene.background.contents = Look.backdrop(dark: env["DARK"] != nil)
                    guard let image = scene.picture(size: CGSize(width: 640, height: 480)) else { return print("NOPICTURE\t\(file)") }
                    try NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85])!
                        .write(to: URL(fileURLWithPath: out).appendingPathComponent("\(index).jpg"))
                    let size = scene.bounds.max - scene.bounds.min
                    print("OK\t\(index)\t\(file)\tlinks \(robot.links.count) joints \(robot.controls.count) roots \(robot.roots.count) triangles \(scene.triangles) missing \(scene.missing.count) size \(size.x),\(size.y),\(size.z) time \(built)\t\(scene.missing.prefix(2).joined(separator: " "))")
                } catch { print("FAIL\t\(index)\t\(file)\t\(error.localizedDescription)") }
            }
        }
    }
}
