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
        // Quick Look shows its own spinner until this returns.
        let result = await Task.detached(priority: .userInitiated) { () -> Result<RobotScene, Failure> in
            do { return .success(RobotScene(robot: try URDF.anyRobot(at: url), file: url)) }
            catch { return .failure(Failure(explanation: Explanation(of: error, in: url))) }
        }.value
        // Shows up in Console when someone looks for the reason why a preview is wrong.
        let log = Logger(subsystem: "io.github.liborvyleta.robotlook", category: "preview")
        switch result {
        case .success(let scene):
            robotView.show(scene)
            label.stringValue = [scene.summary, scene.assumption, scene.warning].compactMap { $0 }.joined(separator: "\n")
            log.notice("\(scene.summary, privacy: .public), \(scene.missing.count) parts missing")
        case .failure(let failure):
            // Finder would only show the icon of the file if this threw the error.
            show(failure.explanation)
            log.notice("no robot: \(failure.explanation.text, privacy: .public)")
        }
    }

    private struct Failure: Error { let explanation: Explanation }

    private func show(_ explanation: Explanation) {
        robotView.removeFromSuperview()
        let title = NSTextField(labelWithString: explanation.title), text = NSTextField(wrappingLabelWithString: explanation.text)
        title.font = .systemFont(ofSize: 22, weight: .bold)
        text.font = .systemFont(ofSize: NSFont.systemFontSize)
        text.textColor = .secondaryLabelColor
        text.alignment = .center
        let stack = NSStackView(views: [title, text])
        stack.orientation = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
            text.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
        ])
    }
}
