import AppKit
import os
import QuickLookUI
import RobotKit

/// The preview Finder shows after a press of the space bar.
@objc(PreviewController)
final class PreviewController: NSViewController, QLPreviewingController {
    private let robotView = RobotView(frame: .zero)
    private let label = NSTextField(wrappingLabelWithString: "")

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        preferredContentSize = view.frame.size
        robotView.frame = view.bounds
        robotView.autoresizingMask = [.width, .height]
        view.addSubview(robotView)

        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -14),
            label.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
    }

    func preparePreviewOfFile(at url: URL) async throws {
        // Quick Look shows its own spinner until this returns, and the error's text if it throws.
        let scene = try await Task.detached(priority: .userInitiated) {
            RobotScene(robot: try URDF.anyRobot(at: url), file: url)
        }.value
        robotView.show(scene)
        label.stringValue = [scene.summary, scene.assumption, scene.warning].compactMap { $0 }.joined(separator: "\n")
        // Shows up in Console when someone looks for the reason why a preview is wrong.
        Logger(subsystem: "io.github.liborvyleta.robotlook", category: "preview").notice("\(scene.summary, privacy: .public), \(scene.missing.count) parts missing")
    }
}
