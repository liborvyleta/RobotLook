import RobotKit
import SwiftUI

struct SideBar: View {
    let model: RobotModel
    private enum Pane: String { case joints, parts, check, settings }
    @AppStorage("pane") private var chosen = Pane.joints

    private var hasSettings: Bool { !settings.isEmpty }
    private var settings: [Xacro.Argument] {
        if case .failed(let failure) = model.state { return failure.arguments }
        return model.scene?.robot.arguments ?? []
    }
    private var pane: Pane { chosen == .settings && !hasSettings ? .joints : chosen }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: Binding { pane } set: { chosen = $0 }) {
                Text("Joints").tag(Pane.joints)
                Text("Parts").tag(Pane.parts)
                Text(model.scene.map { $0.findings.isEmpty ? "Check" : "Check (\($0.findings.count))" } ?? "Check").tag(Pane.check)
                if hasSettings { Text("Settings").tag(Pane.settings) }
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 12).padding(.vertical, 8)
            if pane == .settings {
                SettingList(model: model, settings: settings)
            } else if model.scene == nil {
                Spacer()
            } else {
                switch pane {
                case .joints, .settings: JointList(model: model)
                case .parts: PartList(model: model)
                case .check: FindingList(model: model)
                }
            }
        }
    }
}

// MARK: Joints

private struct JointList: View {
    @Bindable var model: RobotModel
    @State private var search = ""

    private var joints: [Robot.Joint] {
        let all = model.scene?.robot.controls ?? []
        return search.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $search, prompt: "Find a joint")
            list
            if model.scene?.robot.controls.isEmpty == false {
                Divider()
                Text("You can also click a part of the robot and drag it.").font(.caption).foregroundStyle(.secondary).padding(8)
            }
        }
    }

    private var list: some View {
        List(joints) { joint in
            JointRow(joint: joint, value: Binding { model.pose[joint.name] ?? joint.rest } set: { model.isPlaying = false; model.pose[joint.name] = $0 })
                .onHover { inside in
                    if inside { model.pointed = joint.name } else if model.pointed == joint.name { model.pointed = nil }
                }
                .contextMenu { Button("Reset") { model.pose[joint.name] = nil } }
        }
        .overlay {
            if model.scene != nil && joints.isEmpty {
                ContentUnavailableView(search.isEmpty ? "No Moving Joints" : "No Joint Found", systemImage: "slider.horizontal.3")
            }
        }
    }
}

private struct JointRow: View {
    let joint: Robot.Joint
    @Binding var value: Double

    private var isLength: Bool { joint.kind == .prismatic }
    private var scale: Double { isLength ? 1000 : 180 / .pi }
    private var unit: String { isLength ? " mm" : "°" }
    private func text(_ value: Double) -> String { (value * scale).formatted(.number.precision(.fractionLength(0))) + unit }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(joint.name).lineLimit(1).truncationMode(.middle).help(joint.name)
                Spacer()
                NumberField(value: Binding { value * scale } set: { value = min(max($0 / scale, joint.range.lowerBound), joint.range.upperBound) }, unit: unit)
            }
            .font(.callout)
            Slider(value: $value, in: joint.range).controlSize(.small).accessibilityLabel(joint.name).accessibilityValue(text(value))
                .help("\(text(joint.range.lowerBound)) to \(text(joint.range.upperBound))")
        }
        .padding(.vertical, 2)
    }
}

/// Shows a value and lets people type an exact one.
private struct NumberField: View {
    @Binding var value: Double
    let unit: String
    @State private var typed: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            TextField("Value", text: Binding { typed ?? value.formatted(.number.precision(.fractionLength(0)).grouping(.never)) } set: { typed = $0 })
                .textFieldStyle(.plain).labelsHidden().multilineTextAlignment(.trailing).monospacedDigit().frame(width: 48)
                .focused($isFocused)
                .onSubmit { commit() }
                .onChange(of: isFocused) { if isFocused { typed = value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) } else { commit() } }
            Text(unit)
        }
        .foregroundStyle(.secondary)
    }

    private func commit() {
        if let text = typed?.replacingOccurrences(of: ",", with: "."), let number = Double(text) { value = number }
        typed = nil
    }
}

// MARK: Parts

private struct PartList: View {
    @Bindable var model: RobotModel
    @State private var search = ""

    private struct Row: Identifiable { var link: Robot.Link, depth: Int; var id: String { link.name } }

    /// Every link below the one that holds it.
    private var rows: [Row] {
        guard let robot = model.scene?.robot else { return [] }
        let links = Dictionary(robot.links.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a }), held = Dictionary(grouping: robot.joints, by: \.parent)
        var result: [Row] = [], seen: Set<String> = []
        func add(_ name: String, _ depth: Int) {
            guard let link = links[name], seen.insert(name).inserted else { return }
            result.append(Row(link: link, depth: depth))
            for joint in held[name] ?? [] { add(joint.child, depth + 1) }
        }
        for root in robot.roots { add(root, 0) }
        for link in robot.links { add(link.name, 0) }
        return search.isEmpty ? result : result.filter { $0.link.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $search, prompt: "Find a part")
            list
        }
    }

    private var list: some View {
        ScrollViewReader { scroll in
            List(rows, selection: $model.selected) { row in
                HStack {
                    Text(row.link.name).lineLimit(1).truncationMode(.middle).help(row.link.name)
                        .foregroundStyle(row.link.visuals.isEmpty && row.link.collisions.isEmpty ? .secondary : .primary)
                    Spacer()
                    if let mass = row.link.mass, mass > 0 {
                        Text(Robot.weight(mass)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .padding(.leading, search.isEmpty ? CGFloat(min(row.depth, 9)) * 9 : 0)
            }
            .onChange(of: model.selected, initial: true) { if let selected = model.selected { scroll.scrollTo(selected) } }
        }
    }
}

// MARK: Mistakes

private struct FindingList: View {
    let model: RobotModel

    var body: some View {
        let findings = model.scene?.findings ?? []
        List(findings) { finding in
            Label {
                Text(finding.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: finding.weight == .wrong ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(finding.weight == .wrong ? .red : .yellow)
            }
            .font(.callout)
            .padding(.vertical, 3)
            .contentShape(.rect)
            .onTapGesture { show(finding) }
        }
        .overlay {
            if model.scene != nil, findings.isEmpty {
                ContentUnavailableView("Nothing Wrong", systemImage: "checkmark.circle", description: Text("All files are there and the joints, limits and masses make sense."))
            }
        }
    }

    private func show(_ finding: Finding) {
        guard let robot = model.scene?.robot else { return }
        model.selected = finding.link ?? robot.joints.first { $0.name == finding.joint }?.child
    }
}

// MARK: Settings of a template

private struct SettingList: View {
    @Bindable var model: RobotModel
    let settings: [Xacro.Argument]

    var body: some View {
        Form {
            Section {
                ForEach(settings) { SettingRow(model: model, setting: $0) }
            } footer: {
                HStack {
                    Text("Only changes what you see here, not the file.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset") { model.arguments = [:] }.disabled(model.arguments.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct SettingRow: View {
    let model: RobotModel
    let setting: Xacro.Argument
    @State private var typed = ""

    private var value: Binding<String> {
        Binding { model.arguments[setting.name] ?? setting.value } set: { model.arguments[setting.name] = $0 == setting.standard ? nil : $0 }
    }

    var body: some View {
        if let names = model.choices[setting.name] {
            Picker(setting.name, selection: value) {
                if !names.contains(value.wrappedValue) { Text(value.wrappedValue).tag(value.wrappedValue) }
                ForEach(names, id: \.self) { Text($0).tag($0) }
            }
        } else if let words = [["true", "false"], ["True", "False"]].first(where: { $0.contains(setting.standard) }) {
            Toggle(setting.name, isOn: Binding { value.wrappedValue == words[0] } set: { value.wrappedValue = words[$0 ? 0 : 1] })
        } else {
            // A long path says the most at its end, and all of it when pointed at.
            LabeledContent(setting.name) {
                TextField(setting.name, text: $typed, prompt: Text("empty")).labelsHidden().multilineTextAlignment(.trailing).truncationMode(.head).lineLimit(1)
                    .frame(maxWidth: 150)
            }
                .help(value.wrappedValue)
                .onSubmit { value.wrappedValue = typed }
                .onChange(of: value.wrappedValue, initial: true) { typed = value.wrappedValue }
        }
    }
}

private struct SearchField: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain)
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 7))
        .padding(.horizontal, 12).padding(.bottom, 6)
    }
}
