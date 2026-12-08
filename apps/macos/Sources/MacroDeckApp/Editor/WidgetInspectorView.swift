import AppKit
import MacroDeckCore
import SwiftUI

struct ProfileRulesInspectorView: View {
    @Binding var profile: DeckProfile
    let activeApp: ActiveAppInfo?
    let onSave: () -> Void

    @State private var newBundleId: String = ""

    var body: some View {
        Form {
            Section("Profile Identity") {
                TextField("Name", text: $profile.name)
                TextField("SF Symbol Icon", text: Binding(
                    get: { profile.icon ?? "square.grid.2x2" },
                    set: { profile.icon = $0 }
                ))
                Toggle("Default Fallback Profile", isOn: Binding(
                    get: { profile.isDefault ?? false },
                    set: { profile.isDefault = $0 }
                ))
            }

            Section("Grid Layout") {
                Stepper("Columns: \(profile.grid.columns)", value: $profile.grid.columns, in: 2...8)
                Stepper("Rows: \(profile.grid.rows)", value: $profile.grid.rows, in: 2...10)
            }

            Section("Contextual Auto-Switch Rules") {
                let rules = profile.matchRules ?? MatchRules()
                Stepper("Priority: \(rules.priority)", value: Binding(
                    get: { profile.matchRules?.priority ?? 0 },
                    set: {
                        var r = profile.matchRules ?? MatchRules()
                        r.priority = $0
                        profile.matchRules = r
                    }
                ), in: 0...100)

                TextField("Window Title Regex (optional)", text: Binding(
                    get: { profile.matchRules?.windowTitleRegex ?? "" },
                    set: {
                        var r = profile.matchRules ?? MatchRules()
                        r.windowTitleRegex = $0.isEmpty ? nil : $0
                        profile.matchRules = r
                    }
                ))
                .font(.caption.monospaced())

                ForEach(rules.bundleIds, id: \.self) { bundle in
                    HStack {
                        Text(bundle).font(.caption.monospaced())
                        Spacer()
                        Button(role: .destructive) {
                            var r = profile.matchRules ?? MatchRules()
                            r.bundleIds.removeAll { $0 == bundle }
                            profile.matchRules = r
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack {
                    TextField("com.example.App", text: $newBundleId)
                        .font(.caption.monospaced())
                    Button("Add") {
                        let trimmed = newBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        var r = profile.matchRules ?? MatchRules()
                        if !r.bundleIds.contains(trimmed) { r.bundleIds.append(trimmed) }
                        profile.matchRules = r
                        newBundleId = ""
                    }
                    .controlSize(.small)
                }

                Menu("Add Running App…") {
                    let apps = NSWorkspace.shared.runningApplications
                        .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
                        .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
                    ForEach(apps, id: \.processIdentifier) { app in
                        if let bundleId = app.bundleIdentifier {
                            Button("\(app.localizedName ?? bundleId) (\(bundleId))") {
                                var r = profile.matchRules ?? MatchRules()
                                if !r.bundleIds.contains(bundleId) { r.bundleIds.append(bundleId) }
                                profile.matchRules = r
                            }
                        }
                    }
                }
                .controlSize(.small)
            }
        }
        .formStyle(.grouped)
    }
}

struct WidgetInspectorView: View {
    @Binding var widget: DeckWidget
    let grid: DeckGridSpec
    let allProfiles: [DeckProfile]
    let onTestHaptic: (HapticProfile, Double) -> Void
    let onDelete: () -> Void

    private let accentSwatches = ["#F59E0B", "#10B981", "#38BDF8", "#A78BFA", "#FB7185", "#EF4444", "#F97316", "#94A3B8"]

    var body: some View {
        Form {
            Section("Appearance") {
                TextField("Label", text: $widget.style.label)
                TextField("Sublabel", text: Binding(
                    get: { widget.style.sublabel ?? "" },
                    set: { widget.style.sublabel = $0.isEmpty ? nil : $0 }
                ))
                TextField("Icon Token", text: Binding(
                    get: { widget.style.icon ?? "" },
                    set: { widget.style.icon = $0.isEmpty ? nil : $0 }
                ))
                Picker("Material", selection: $widget.style.material) {
                    ForEach(WidgetMaterial.allCases, id: \.self) { mat in
                        Text(mat.rawValue.capitalized).tag(mat)
                    }
                }
                HStack(spacing: 6) {
                    ForEach(accentSwatches, id: \.self) { hex in
                        Circle()
                            .fill(Color(hex: hex) ?? .orange)
                            .frame(width: 18, height: 18)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white, lineWidth: widget.style.accentColor.caseInsensitiveCompare(hex) == .orderedSame ? 2 : 0)
                            )
                            .onTapGesture { widget.style.accentColor = hex }
                    }
                }
            }

            Section("Geometry") {
                Stepper("Col: \(widget.col)", value: $widget.col, in: 0...max(0, grid.columns - widget.colSpan))
                Stepper("Row: \(widget.row)", value: $widget.row, in: 0...max(0, grid.rows - widget.rowSpan))
                Stepper("Width (Cols): \(widget.colSpan)", value: $widget.colSpan, in: 1...max(1, grid.columns - widget.col))
                Stepper("Height (Rows): \(widget.rowSpan)", value: $widget.rowSpan, in: 1...max(1, grid.rows - widget.row))
            }

            Section("Tactile Haptics") {
                Picker("Feel Preset", selection: $widget.haptic.profile) {
                    ForEach(HapticProfile.allCases, id: \.self) { hp in
                        Text(hp.rawValue.replacingOccurrences(of: "_", with: " ").capitalized).tag(hp)
                    }
                }
                HStack {
                    Text("Intensity")
                    Slider(value: Binding(
                        get: { widget.haptic.intensity ?? 0.85 },
                        set: { widget.haptic.intensity = $0 }
                    ), in: 0.1...1.0)
                }
                Button {
                    onTestHaptic(widget.haptic.profile, widget.haptic.intensity ?? 0.9)
                } label: {
                    Label("Test Haptic on Phone", systemImage: "iphone.radiowaves.left.and.right")
                }
                .controlSize(.small)
            }

            if widget.type == .rotaryDial {
                Section("Rotary Encoder") {
                    Stepper("Detents / Rev: \(widget.config?.detentsPerRevolution ?? 24)", value: Binding(
                        get: { widget.config?.detentsPerRevolution ?? 24 },
                        set: {
                            var cfg = widget.config ?? WidgetConfig()
                            cfg.detentsPerRevolution = $0
                            widget.config = cfg
                        }
                    ), in: 6...72, step: 2)
                    Toggle("Center Push Button", isOn: Binding(
                        get: { widget.config?.hasCenterButton ?? true },
                        set: {
                            var cfg = widget.config ?? WidgetConfig()
                            cfg.hasCenterButton = $0
                            widget.config = cfg
                        }
                    ))
                }
            }

            if widget.type == .slider {
                Section("Fader Config") {
                    Picker("Orientation", selection: Binding(
                        get: { widget.config?.orientation ?? .vertical },
                        set: {
                            var cfg = widget.config ?? WidgetConfig()
                            cfg.orientation = $0
                            widget.config = cfg
                        }
                    )) {
                        Text("Vertical").tag(SliderOrientation.vertical)
                        Text("Horizontal").tag(SliderOrientation.horizontal)
                    }
                    Toggle("Center Detent (50%)", isOn: Binding(
                        get: { widget.config?.centerDetent ?? false },
                        set: {
                            var cfg = widget.config ?? WidgetConfig()
                            cfg.centerDetent = $0
                            widget.config = cfg
                        }
                    ))
                    Picker("Live State Source", selection: Binding(
                        get: { widget.config?.stateSource ?? "" },
                        set: {
                            var cfg = widget.config ?? WidgetConfig()
                            cfg.stateSource = $0.isEmpty ? nil : $0
                            widget.config = cfg
                        }
                    )) {
                        Text("None").tag("")
                        Text("System Output Volume").tag("system.volume")
                    }
                }
            }

            if widget.type == .button || widget.type == .toggle {
                Section("Live Feedback") {
                    Picker("Live State Source", selection: Binding(
                        get: { widget.config?.stateSource ?? "" },
                        set: {
                            var cfg = widget.config ?? WidgetConfig()
                            cfg.stateSource = $0.isEmpty ? nil : $0
                            widget.config = cfg
                        }
                    )) {
                        Text("None").tag("")
                        Text("System Mute").tag("system.mute")
                        Text("Watcher Status").tag("watcher.status")
                        Text("Watcher Kill Switch").tag("watcher.emergencyStop")
                        Text("Watcher Last Action").tag("watcher.lastAction")
                        Text("Watcher Speed").tag("watcher.speed")
                        Text("Watcher Mute").tag("watcher.mute")
                    }
                }
            }

            Section("Server-Side Action Bindings") {
                ForEach(bindingKeys(for: widget.type), id: \.self) { eventKey in
                    ActionBindingEditor(
                        title: eventKey,
                        action: bindingForAction(eventKey: eventKey),
                        allProfiles: allProfiles
                    )
                }
            }

            Section {
                Button("Delete Widget", role: .destructive, action: onDelete)
            }
        }
        .formStyle(.grouped)
    }

    private func bindingKeys(for type: WidgetType) -> [String] {
        switch type {
        case .button, .toggle: return ["press"]
        case .rotaryDial: return ["turnCW", "turnCCW", "centerPress"]
        case .slider: return ["valueChange"]
        case .unknown: return []
        }
    }

    private func bindingForAction(eventKey: String) -> Binding<DeckAction?> {
        Binding(
            get: { widget.bindings?[eventKey] },
            set: { newAction in
                var map = widget.bindings ?? [:]
                map[eventKey] = newAction
                widget.bindings = map
            }
        )
    }
}

private struct ActionBindingEditor: View {
    let title: String
    @Binding var action: DeckAction?
    let allProfiles: [DeckProfile]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.caption.bold().monospaced())
                Spacer()
                Picker("", selection: Binding(
                    get: { action?.type.rawValue ?? "none" },
                    set: { raw in
                        if raw == "none" {
                            action = nil
                        } else if let t = ActionType(rawValue: raw), t != .unknown {
                            if t == .watcherControl {
                                action = DeckAction(type: .watcherControl, watcherCommand: .togglePause)
                            } else {
                                action = DeckAction(type: t)
                            }
                        }
                    }
                )) {
                    Text("None").tag("none")
                    if action?.type == .unknown {
                        Text(action?.rawType ?? "unknown").tag(ActionType.unknown.rawValue)
                    }
                    ForEach(ActionType.editableCases, id: \.self) { t in
                        Text(t.rawValue).tag(t.rawValue)
                    }
                }
                .labelsHidden()
                .frame(width: 140)
            }

            if let current = action {
                switch current.type {
                case .hotkey:
                    HStack {
                        TextField("Key (e.g. space, r, ], f6)", text: Binding(
                            get: { action?.key ?? "" },
                            set: { action?.key = $0 }
                        ))
                        .font(.caption.monospaced())
                    }
                    HStack(spacing: 6) {
                        ForEach([KeyModifier.cmd, .shift, .opt, .ctrl], id: \.self) { mod in
                            let on = (action?.modifiers ?? []).contains(mod)
                            Button(mod.rawValue.uppercased()) {
                                var mods = action?.modifiers ?? []
                                if on { mods.removeAll { $0 == mod } } else { mods.append(mod) }
                                action?.modifiers = mods
                            }
                            .buttonStyle(.bordered)
                            .tint(on ? .orange : .secondary)
                            .controlSize(.mini)
                        }
                    }

                case .modifierHold:
                    HStack(spacing: 6) {
                        ForEach([KeyModifier.shift, .cmd, .opt, .ctrl], id: \.self) { mod in
                            let on = (action?.modifiers ?? []).contains(mod)
                            Button(mod.rawValue.uppercased()) {
                                var mods = action?.modifiers ?? []
                                if on { mods.removeAll { $0 == mod } } else { mods.append(mod) }
                                action?.modifiers = mods
                            }
                            .buttonStyle(.bordered)
                            .tint(on ? .purple : .secondary)
                            .controlSize(.mini)
                        }
                    }

                case .mediaKey:
                    Picker("Media Key", selection: Binding(
                        get: { action?.mediaKey ?? .playPause },
                        set: { action?.mediaKey = $0 }
                    )) {
                        ForEach(MediaKeyType.allCases, id: \.self) { mk in
                            Text(mk.rawValue).tag(mk)
                        }
                    }
                    .controlSize(.small)

                case .systemVolume:
                    Picker("Mode", selection: Binding(
                        get: { action?.volumeMode ?? .set },
                        set: { action?.volumeMode = $0 }
                    )) {
                        ForEach(VolumeMode.allCases, id: \.self) { vm in
                            Text(vm.rawValue).tag(vm)
                        }
                    }
                    .controlSize(.small)

                case .launchApp:
                    TextField("Bundle ID (e.g. com.apple.Safari)", text: Binding(
                        get: { action?.bundleId ?? "" },
                        set: { action?.bundleId = $0 }
                    ))
                    .font(.caption.monospaced())

                case .switchProfile:
                    Picker("Target Profile", selection: Binding(
                        get: { action?.profileId ?? allProfiles.first?.id ?? "" },
                        set: { action?.profileId = $0 }
                    )) {
                        ForEach(allProfiles) { p in
                            Text(p.name).tag(p.id)
                        }
                    }
                    .controlSize(.small)

                case .shellCommand:
                    TextField("Local zsh command (opt-in)", text: Binding(
                        get: { action?.command ?? "" },
                        set: { action?.command = $0 }
                    ))
                    .font(.caption.monospaced())

                case .watcherControl:
                    Picker("Command", selection: Binding(
                        get: { action?.watcherCommand ?? .togglePause },
                        set: { cmd in
                            action?.watcherCommand = cmd
                            if cmd == .speedSet, action?.playbackRate == nil {
                                action?.playbackRate = 2.0
                            } else if cmd != .speedSet {
                                action?.playbackRate = nil
                            }
                        }
                    )) {
                        ForEach(WatcherCommand.allCases, id: \.self) { cmd in
                            Text(cmd.rawValue).tag(cmd)
                        }
                    }
                    .controlSize(.small)

                    if (action?.watcherCommand ?? .togglePause) == .speedSet {
                        Stepper(
                            "Playback Rate: \(String(format: "%.2gx", action?.playbackRate ?? 2.0))",
                            value: Binding(
                                get: { action?.playbackRate ?? 2.0 },
                                set: { action?.playbackRate = min(max($0, 0.25), 16.0) }
                            ),
                            in: 0.25...16.0,
                            step: 0.25
                        )
                        .controlSize(.small)
                    }

                case .unknown:
                    Text("Unsupported action type (\(current.rawType ?? "unknown"))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
