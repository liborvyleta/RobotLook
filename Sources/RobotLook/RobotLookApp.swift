import SwiftUI
import UniformTypeIdentifiers

@main
struct RobotLookApp: App {
    init() { Task { await UpdateChecker.shared.run() } }

    var body: some Scene {
        DocumentGroup(viewing: RobotFile.self) { file in
            if let url = file.fileURL { RobotWindow(url: url) }
        }
        .defaultSize(width: 1160, height: 780)
        .commands { RobotCommands() }
    }
}

/// Only opens the window. The robot is read from its place on the disk, because its parts are files next to it.
struct RobotFile: FileDocument {
    static let readableContentTypes = [UTType(importedAs: "org.ros.urdf"), UTType(importedAs: "org.ros.xacro")]
    init(configuration: ReadConfiguration) throws {}
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { throw CocoaError(.featureUnsupported) }
}

/// Lets the menus reach the robot in the front window.
struct ModelKey: FocusedValueKey { typealias Value = RobotModel }
extension FocusedValues {
    var robot: RobotModel? { get { self[ModelKey.self] } set { self[ModelKey.self] = newValue } }
}

struct RobotCommands: Commands {
    @FocusedValue(\.robot) private var model

    var body: some Commands {
        CommandGroup(after: .appInfo) { UpdateMenu(updates: .shared) }
        CommandGroup(replacing: .saveItem) {
            Button("Save Picture…") { model?.savePicture() }.keyboardShortcut("s").disabled(model?.scene == nil)
            Button("Export as URDF…") { model?.exportURDF() }.keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model?.scene?.robot.plainText.isEmpty != false)
        }
        CommandGroup(after: .pasteboard) {
            Button("Copy Picture") { model?.copyPicture() }.keyboardShortcut("c", modifiers: [.command, .option]).disabled(model?.scene == nil)
        }
        CommandGroup(before: .toolbar) {
            Group {
                Button("Show Whole Robot") { model?.fit() }.keyboardShortcut("0")
                if let model { ShowToggles(model: model) }
                Divider()
            }
            .disabled(model?.scene == nil)
        }
        CommandMenu("Robot") {
            Group {
                Button(model?.isPlaying == true ? "Stop Moving" : "Move All Joints") { model?.isPlaying.toggle() }.keyboardShortcut("m", modifiers: [.command, .option])
                Button("Random Pose") { model?.randomPose() }.keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Reset Joints") { model?.reset() }.keyboardShortcut("r")
            }
            .disabled(model?.scene == nil)
        }
        CommandGroup(replacing: .help) {
            Link("RobotLook on GitHub", destination: URL(string: "https://github.com/liborvyleta/RobotLook")!)
        }
    }
}

/// The way to a newer version and the switch for looking for it.
struct UpdateMenu: View {
    @Bindable var updates: UpdateChecker

    var body: some View {
        if let version = updates.available {
            Link("Download RobotLook \(version.description)…", destination: UpdateChecker.page)
        }
        Toggle("Check for Updates Once a Day", isOn: $updates.isEnabled)
    }
}

/// The same switches in the menu bar and in the toolbar.
struct ShowToggles: View {
    @Bindable var model: RobotModel

    var body: some View {
        Toggle("Collision Shapes", isOn: $model.showsCollisions).keyboardShortcut("k")
        Toggle("Collisions in Red", isOn: $model.findsCollisions).keyboardShortcut("k", modifiers: [.command, .shift])
        Toggle("Axes of Links", isOn: $model.marks.has(.axes)).keyboardShortcut("1", modifiers: [.command, .option])
        Toggle("Center of Mass", isOn: $model.marks.has(.mass)).keyboardShortcut("2", modifiers: [.command, .option])
        Toggle("Inertia", isOn: $model.marks.has(.inertia)).keyboardShortcut("3", modifiers: [.command, .option])
    }
}
