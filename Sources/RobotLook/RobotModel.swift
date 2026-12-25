import AppKit
import Observation
import RobotKit
import SceneKit
import SwiftUI
import UniformTypeIdentifiers

/// One open robot: its scene, the values of its joints and what is shown.
@MainActor @Observable
final class RobotModel {
    struct Failure { var explanation: Explanation, choice: Xacro.Choice?, arguments: [Xacro.Argument] }
    enum State { case loading, ready(RobotScene), failed(Failure) }

    let url: URL
    private(set) var state = State.loading
    /// Why the newest version of the file can't be shown, while the last good one still is.
    private(set) var trouble: String?
    var pose: [String: Double] = [:] { didSet { apply() } }
    var showsCollisions = false { didSet { scene?.showsCollisions = showsCollisions } }
    /// Whether links that run into each other turn red.
    var findsCollisions = true { didSet { withoutAnimation { scene?.findsCollisions = findsCollisions }; colliding = scene?.colliding ?? [] } }
    private(set) var colliding: [RobotScene.Collision] = []
    var marks: Marks = [] { didSet { withoutAnimation { scene?.show(marks) } } }
    /// The link that was clicked.
    var selected: String? { didSet { if selected != oldValue { withoutAnimation { scene?.selected = selected } } } }
    /// The joint under the pointer in the list.
    var pointed: String? { didSet { if pointed != oldValue { withoutAnimation { scene?.showAxis(of: pointed) } } } }
    /// Settings of a template that the person changed.
    var arguments: [String: String] = [:] { didSet { if arguments != oldValue { needsReading = true } } }
    /// Names that the template has files for, by setting.
    private(set) var choices: [String: [String]] = [:]

    @ObservationIgnored weak var view: RobotView?
    private var needsReading = true

    var scene: RobotScene? { if case .ready(let scene) = state { scene } else { nil } }

    init(url: URL) { self.url = url }

    func fit() { view?.fit() }

    // MARK: Reading

    /// Reads the file now and again each time it or one of its parts is saved.
    func follow() async {
        var last: [URL: Date?] = [:], absent = 0
        while !Task.isCancelled {
            let files = [url] + (scene.map { $0.robot.files + $0.meshFiles.values } ?? [])
            let now = await Task.detached { Self.dates(of: files) }.value
            let changed = now.filter { file, date in last[file].map { $0 != date } ?? false }
            // Some programs remove a file for a moment while saving it. Keep the robot until it is back, but not forever.
            absent = changed.values.contains(nil) ? absent + 1 : 0
            if needsReading || !changed.isEmpty && (absent == 0 || absent > 3) {
                needsReading = false
                absent = 0
                // The dates from before the reading, so that a change during it counts too.
                last = now
                await read()
            } else {
                last.merge(now) { old, _ in old }
            }
            try? await Task.sleep(for: .milliseconds(needsReading ? 0 : 500))
        }
    }

    /// When each file was saved, nil for those that aren't there.
    private nonisolated static func dates(of files: [URL]) -> [URL: Date?] {
        Dictionary(files.map { ($0, (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date) }, uniquingKeysWith: { a, _ in a })
    }

    private func read() async {
        let url = url, arguments = arguments
        do {
            let scene = try await Task.detached(priority: .userInitiated) {
                RobotScene(robot: try URDF.robot(at: url, arguments: arguments), file: url)
            }.value
            trouble = nil
            state = .ready(scene)
            scene.showsCollisions = showsCollisions
            scene.findsCollisions = findsCollisions
            withoutAnimation {
                scene.show(marks)
                if let selected, scene.robot.links.contains(where: { $0.name == selected }) { scene.selected = selected } else { selected = nil }
            }
            apply()
            Task { await scene.prepareCollisions(); if self.scene === scene { apply() } }
        } catch {
            let problem = error as? Xacro.Problem
            if let choice = problem?.choice { choices[choice.argument] = choice.values }
            // A half-finished change shouldn't take the robot away.
            if scene != nil, problem?.choice == nil { return trouble = error.localizedDescription }
            let explanation = await Task.detached(priority: .userInitiated) { Explanation(of: error, in: url) }.value
            state = .failed(Failure(explanation: explanation, choice: problem?.choice, arguments: problem?.arguments ?? []))
        }
    }

    // MARK: Moving

    func move(_ joint: Robot.Joint, by step: Double) {
        let value = (pose[joint.name] ?? joint.rest) + step
        pose[joint.name] = joint.kind == .continuous ? remainder(value, 2 * .pi) : min(max(value, joint.range.lowerBound), joint.range.upperBound)
    }

    func reset() { isPlaying = false; pose = [:] }

    func randomPose() {
        isPlaying = false
        guard let robot = scene?.robot else { return }
        pose = Dictionary(robot.controls.map { ($0.name, Double.random(in: $0.range)) }, uniquingKeysWith: { a, _ in a })
    }

    /// Swings every joint within its limits, a little out of step with the others.
    var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            playing?.cancel()
            if let swung { pose = swung; self.swung = nil }
            guard isPlaying else { return }
            let before = pose
            playing = Task { [weak self] in
                var time = 0.0, last = ContinuousClock.now, frame = 0
                while !Task.isCancelled, let self, let scene = self.scene {
                    let now = ContinuousClock.now
                    // Nobody sees a covered window, so it waits there.
                    if self.view?.window?.occlusionState.contains(.visible) == true {
                        time += min((now - last) / .seconds(1), 0.1)
                        let pose = Self.swing(scene.robot.controls, from: before, at: time)
                        // The robot moves smoothly. The sliders follow a few times a second, which is enough and far cheaper.
                        if frame % 8 == 0 { self.pose = pose } else { self.withoutAnimation { scene.pose(pose) } }
                        self.swung = pose
                        frame += 1
                    }
                    last = now
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
        }
    }
    @ObservationIgnored private var playing: Task<Void, Never>?
    /// Where the joints really are while they swing.
    @ObservationIgnored private var swung: [String: Double]?

    private static func swing(_ joints: [Robot.Joint], from before: [String: Double], at time: Double) -> [String: Double] {
        let blend = min(time / 1.5, 1), ease = blend * blend * (3 - 2 * blend)
        return Dictionary(joints.enumerated().map { index, joint in
            let from = before[joint.name] ?? joint.rest, range = joint.range
            let swing = min((range.upperBound - range.lowerBound) * 0.3, joint.kind == .prismatic ? 0.3 : 0.6)
            let middle = min(max(joint.rest, range.lowerBound + swing), range.upperBound - swing)
            return (joint.name, from + (middle + swing * sin(time * 1.3 + Double(index) * 0.8) - from) * ease)
        }, uniquingKeysWith: { a, _ in a })
    }

    private func apply() {
        withoutAnimation { scene?.pose(pose) }
        if let now = scene?.colliding, now != colliding { colliding = now }
    }

    private func withoutAnimation(_ change: () -> Void) {
        SCNTransaction.begin(); SCNTransaction.animationDuration = 0
        change()
        SCNTransaction.commit()
    }

    // MARK: Saving

    func savePicture() {
        let clear = NSButton(checkboxWithTitle: "Without background and floor", target: nil, action: nil)
        let box = NSStackView(views: [clear])
        box.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        save("png", .png, accessory: box) { [weak self] in
            self?.view?.picture(isClear: clear.state == .on)?.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:])
        }
    }

    func copyPicture() {
        guard let picture = view?.picture(isClear: false) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([picture])
    }

    /// The template with everything filled in, for programs that only read plain URDF.
    func exportURDF() {
        save("urdf", UTType(importedAs: "org.ros.urdf")) { [weak self] in self?.scene.map { Data($0.robot.plainText.utf8) } }
    }

    private func save(_ ending: String, _ type: UTType, accessory: NSView? = nil, _ content: @escaping () -> Data?) {
        guard let window = view?.window else { return }
        let panel = NSSavePanel(), name = url.lastPathComponent.split(separator: ".").first.map(String.init) ?? "robot"
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = "\(name).\(ending)"
        panel.accessoryView = accessory
        panel.beginSheetModal(for: window) { answer in
            guard answer == .OK, let file = panel.url else { return }
            do {
                guard let data = content() else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: file)
            } catch { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }
}

extension Binding where Value == Marks {
    func has(_ mark: Marks) -> Binding<Bool> {
        Binding<Bool> { wrappedValue.contains(mark) } set: { on in if on { wrappedValue.insert(mark) } else { wrappedValue.remove(mark) } }
    }
}
