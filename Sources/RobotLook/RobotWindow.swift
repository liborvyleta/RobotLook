import RobotKit
import SwiftUI

struct RobotWindow: View {
    @State private var model: RobotModel
    @AppStorage("showsSide") private var showsSide = true

    init(url: URL) { self.init(model: RobotModel(url: url)) }
    init(model: RobotModel) { _model = State(initialValue: model) }

    var body: some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) { UpdateNotice(updates: .shared) }
            .frame(minWidth: 420, minHeight: 360)
            .inspector(isPresented: $showsSide) {
                SideBar(model: model).inspectorColumnWidth(min: 260, ideal: 300, max: 440)
            }
            .toolbar {
                Button("Show Whole Robot", systemImage: "arrow.up.left.and.down.right.magnifyingglass") { model.fit() }
                    .help("Show the whole robot (⌘0)").disabled(model.scene == nil)
                Toggle("Move All Joints", systemImage: model.isPlaying ? "pause.fill" : "play.fill", isOn: $model.isPlaying)
                    .help("Move all joints within their limits (⌥⌘M)").disabled(model.scene == nil)
                Button("Reset Joints", systemImage: "arrow.counterclockwise") { model.reset() }
                    .help("Reset all joints (⌘R)").disabled(model.scene == nil || model.pose.isEmpty)
                Menu("Show", systemImage: "eye") { ShowToggles(model: model) }
                    .help("Show collision shapes, axes, masses and inertia").disabled(model.scene == nil)
                Button("Save Picture", systemImage: "square.and.arrow.down") { model.savePicture() }
                    .help("Save a picture (⌘S)").disabled(model.scene == nil)
                Toggle("Details", systemImage: "sidebar.trailing", isOn: $showsSide).help("Show joints, parts and mistakes")
            }
            .focusedSceneValue(\.robot, model)
            .task { await model.follow() }
            .onDisappear { model.isPlaying = false }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let failure): FailureView(model: model, failure: failure)
        case .ready(let scene):
            RobotCanvas(model: model, scene: scene)
                .ignoresSafeArea(edges: [.bottom, .leading])
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 10) {
                        if let link = scene.robot.links.first(where: { $0.name == model.selected }) { PartCard(model: model, scene: scene, link: link) }
                        footer(scene)
                    }
                    .padding(14)
                }
        }
    }

    private func footer(_ scene: RobotScene) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(scene.summary)
            if let first = model.colliding.first {
                let more = model.colliding.count - 1
                Label("\(first.a) hits \(first.b)" + (more > 0 ? " and \(more) more" : ""), systemImage: "exclamationmark.octagon")
                    .foregroundStyle(.red).help(model.colliding.map { "\($0.a) – \($0.b)" }.joined(separator: "\n"))
            }
            if let warning = model.trouble ?? scene.warning {
                Label(warning, systemImage: "exclamationmark.triangle").help(scene.missing.joined(separator: "\n"))
            }
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}

/// Says that there is a newer version, until someone closes it.
struct UpdateNotice: View {
    let updates: UpdateChecker
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let version = updates.notice {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
                Text("RobotLook \(version.description) is available").lineLimit(1)
                Button("Download") { openURL(UpdateChecker.page) }.controlSize(.small)
                Spacer(minLength: 0)
                Button("Close", systemImage: "xmark") { updates.closeNotice() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Hide until the next version")
            }
            .font(.callout)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
        }
    }
}

/// Why there is no robot. When a template only needs to know which one, the names are there to pick from.
private struct FailureView: View {
    let model: RobotModel
    let failure: RobotModel.Failure
    @Environment(\.openDocument) private var openDocument

    /// Buttons of one size that fit the longest name.
    private func width(for names: [String]) -> CGFloat { min(CGFloat(names.map(\.count).max() ?? 0) * 8 + 40, 260) }

    var body: some View {
        if let choice = failure.choice {
            VStack(spacing: 8) {
                Image(systemName: "square.grid.2x2").font(.system(size: 40)).foregroundStyle(.tertiary)
                Text("Which Robot?").font(.title2.bold())
                Text("This template describes several robots. Choose a value for “\(choice.argument)”.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: width(for: choice.values)), spacing: 8)], spacing: 8) {
                        ForEach(choice.values, id: \.self) { value in
                            Button { model.arguments[choice.argument] = value } label: { Text(value).lineLimit(1).frame(maxWidth: .infinity) }.controlSize(.large)
                        }
                    }
                    .padding(4)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxWidth: 520, maxHeight: 300)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label(failure.explanation.title, systemImage: failure.explanation.robots.isEmpty ? "exclamationmark.triangle" : "puzzlepiece")
            } description: {
                Text(failure.explanation.text).textSelection(.enabled)
            } actions: {
                ForEach(failure.explanation.robots, id: \.self) { file in
                    Button("Open \(file.lastPathComponent)") { Task { try? await openDocument(at: file) } }
                }
            }
        }
    }
}

struct RobotCanvas: NSViewRepresentable {
    let model: RobotModel
    let scene: RobotScene

    func makeNSView(context: Context) -> RobotView {
        let view = RobotView(frame: .zero)
        view.onSelect = { model.selected = $0 }
        view.onDrag = { joint, step in model.isPlaying = false; model.move(joint, by: step) }
        model.view = view
        return view
    }

    func updateNSView(_ view: RobotView, context: Context) {
        if view.robot !== scene { view.show(scene, keepsView: view.robot != nil) }
    }
}

/// What is known about the clicked part.
private struct PartCard: View {
    let model: RobotModel
    let scene: RobotScene
    let link: Robot.Link

    private var joint: Robot.Joint? { scene.robot.joints.first { $0.child == link.name } }
    private var files: [URL] {
        var result: [URL] = []
        for shape in model.showsCollisions ? link.collisions : link.visuals {
            if case .mesh(let name, _) = shape.geometry, let file = scene.meshFiles[name], !result.contains(file) { result.append(file) }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(link.name).font(.headline).textSelection(.enabled)
                Spacer(minLength: 24)
                Button("Close", systemImage: "xmark.circle.fill") { model.selected = nil }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(.cancelAction)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                if let mass = link.mass { row("Mass", Robot.weight(mass)) }
                if let joint {
                    row("Parent", joint.parent)
                    row("Joint", "\(joint.name), \(joint.kind.rawValue)")
                }
                row("Triangles", scene.triangles(of: link.name).formatted())
                ForEach(files, id: \.self) { file in
                    GridRow {
                        Text(file == files.first ? "File" : "").foregroundStyle(.secondary)
                        Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: { Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle) }
                            .buttonStyle(.link).help("Show in Finder")
                    }
                }
            }
            .font(.callout)
            if scene.control(moving: link.name) != nil { Text("Drag the part to move it.").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(12)
        .frame(maxWidth: 340, alignment: .leading)
        .fixedSize(horizontal: true, vertical: true)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
    }
}
