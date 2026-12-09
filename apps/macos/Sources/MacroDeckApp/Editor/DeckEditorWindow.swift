import AppKit
import MacroDeckCore
import SwiftUI

struct DeckEditorWindow: View {
    @Bindable var coordinator: MacroDeckCoordinator

    @State private var selectedProfileId: String?
    @State private var selectedWidgetId: String?
    @State private var editingProfile: DeckProfile?
    @State private var statusBanner: String?

    var body: some View {
        NavigationSplitView {
            profileSidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 245, max: 300)
        } content: {
            if let profile = editingProfile {
                deckCanvas(profile: profile)
            } else {
                ContentUnavailableView("Select a Profile", systemImage: "square.grid.2x2")
            }
        } detail: {
            if let profile = editingProfile,
               let widgetId = selectedWidgetId,
               let widgetIndex = profile.widgets.firstIndex(where: { $0.id == widgetId }) {
                WidgetInspectorView(
                    widget: bindingForWidget(at: widgetIndex),
                    grid: profile.grid,
                    allProfiles: coordinator.profiles,
                    onTestHaptic: { hapticProfile, intensity in
                        coordinator.sendHapticPreview(profile: hapticProfile, intensity: intensity)
                    },
                    onDelete: {
                        removeWidget(id: widgetId)
                    }
                )
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
            } else if editingProfile != nil {
                ProfileRulesInspectorView(
                    profile: bindingForProfile(),
                    activeApp: coordinator.activeApp,
                    onSave: { commitEdit() }
                )
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
            } else {
                ContentUnavailableView("Inspector", systemImage: "slider.horizontal.3")
            }
        }
        .onAppear {
            if selectedProfileId == nil {
                selectProfile(coordinator.activeProfile ?? coordinator.profiles.first)
            }
        }
        .onChange(of: selectedProfileId) { _, newId in
            if let id = newId, let found = coordinator.profiles.first(where: { $0.id == id }) {
                if editingProfile?.id != found.id {
                    editingProfile = found
                    selectedWidgetId = found.widgets.first?.id
                }
            }
        }
    }

    // MARK: - Sidebar

    private var profileSidebar: some View {
        VStack(spacing: 0) {
            List(selection: $selectedProfileId) {
                Section("Profiles") {
                    ForEach(coordinator.profiles) { profile in
                        HStack {
                            Image(systemName: profile.icon ?? "square.grid.2x2")
                                .foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.name).font(.callout.weight(.medium))
                                if let bundles = profile.matchRules?.bundleIds, !bundles.isEmpty {
                                    Text(bundles.joined(separator: ", "))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                } else if profile.isDefault == true {
                                    Text("Default Fallback")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if coordinator.activeProfile?.id == profile.id {
                                Circle().fill(.green).frame(width: 7, height: 7)
                            }
                        }
                        .tag(profile.id)
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()

            HStack {
                Button {
                    createNewProfile()
                } label: {
                    Label("New", systemImage: "plus")
                }
                .controlSize(.small)

                Button {
                    duplicateCurrentProfile()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .help("Duplicate Profile")
                .controlSize(.small)
                .disabled(editingProfile == nil)

                Spacer()

                Button(role: .destructive) {
                    deleteCurrentProfile()
                } label: {
                    Image(systemName: "trash")
                }
                .help("Delete Profile")
                .controlSize(.small)
                .disabled(editingProfile == nil || coordinator.profiles.count <= 1)
            }
            .padding(10)
        }
    }

    // MARK: - Center Phone Grid Canvas

    private func deckCanvas(profile: DeckProfile) -> some View {
        VStack(spacing: 12) {
            // Widget Palette Toolbar
            HStack(spacing: 8) {
                Text("Add Control:")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)

                Button("+ Button") { addWidget(type: .button, colSpan: 1, rowSpan: 1) }
                Button("+ Toggle") { addWidget(type: .toggle, colSpan: 1, rowSpan: 1) }
                Button("+ Rotary Dial") { addWidget(type: .rotaryDial, colSpan: 2, rowSpan: 2) }
                Button("+ V-Fader") { addWidget(type: .slider, colSpan: 1, rowSpan: 3, orientation: .vertical) }
                Button("+ H-Fader") { addWidget(type: .slider, colSpan: 3, rowSpan: 1, orientation: .horizontal) }

                Spacer()

                Button("Profile Rules") {
                    selectedWidgetId = nil
                }
                .controlSize(.small)

                Button("Push to Phone") {
                    coordinator.selectProfile(id: profile.id, pin: false)
                    flashStatus("Synced \"\(profile.name)\" to connected phones")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .controlSize(.small)
            .padding(.horizontal, 16)
            .padding(.top, 12)

            if let statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundStyle(.green)
            }

            // Proportional Phone Bezel
            GeometryReader { geo in
                let cols = max(profile.grid.columns, 2)
                let rows = max(profile.grid.rows, 2)
                let aspect = CGFloat(cols) / CGFloat(rows)
                let maxH = max(geo.size.height - 32, 240)
                let maxW = max(geo.size.width - 32, 200)
                let phoneW = min(maxW, maxH * aspect)
                let phoneH = phoneW / aspect
                let spacing: CGFloat = 8
                let padding: CGFloat = 14
                let cellW = (phoneW - padding * 2 - spacing * CGFloat(cols - 1)) / CGFloat(cols)
                let cellH = (phoneH - padding * 2 - spacing * CGFloat(rows - 1)) / CGFloat(rows)

                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 28)
                        .fill(Color(red: 0.08, green: 0.09, blue: 0.11))
                        .overlay(
                            RoundedRectangle(cornerRadius: 28)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 2)
                        )
                        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)

                    // Empty Grid Cell Targets (click to move selected widget or clear selection)
                    ForEach(0..<rows, id: \.self) { r in
                        ForEach(0..<cols, id: \.self) { c in
                            let x = padding + CGFloat(c) * (cellW + spacing)
                            let y = padding + CGFloat(r) * (cellH + spacing)
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(Color.white.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                                .frame(width: cellW, height: cellH)
                                .offset(x: x, y: y)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if let selId = selectedWidgetId {
                                        tryMoveWidget(id: selId, toCol: c, toRow: r)
                                    }
                                }
                        }
                    }

                    // Positioned Widgets
                    ForEach(profile.widgets) { widget in
                        let w = CGFloat(widget.colSpan) * cellW + CGFloat(widget.colSpan - 1) * spacing
                        let h = CGFloat(widget.rowSpan) * cellH + CGFloat(widget.rowSpan - 1) * spacing
                        let x = padding + CGFloat(widget.col) * (cellW + spacing)
                        let y = padding + CGFloat(widget.row) * (cellH + spacing)
                        let isSelected = selectedWidgetId == widget.id

                        EditorWidgetTileView(widget: widget, isSelected: isSelected)
                            .frame(width: max(w, 20), height: max(h, 20))
                            .offset(x: x, y: y)
                            .onTapGesture {
                                selectedWidgetId = widget.id
                            }
                    }
                }
                .frame(width: phoneW, height: phoneH)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }

            Text("Tip: Select a widget to edit its haptics & bindings on the right, or click an empty grid cell to reposition it.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.bottom, 10)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Editing Helpers

    private func selectProfile(_ profile: DeckProfile?) {
        selectedProfileId = profile?.id
        editingProfile = profile
        selectedWidgetId = profile?.widgets.first?.id
    }

    private func bindingForProfile() -> Binding<DeckProfile> {
        Binding(
            get: { editingProfile ?? ProfileStore.embeddedDefaultProfile() },
            set: { updated in
                editingProfile = updated
                commitEdit()
            }
        )
    }

    private func bindingForWidget(at index: Int) -> Binding<DeckWidget> {
        Binding(
            get: {
                guard let profile = editingProfile, profile.widgets.indices.contains(index) else {
                    return DeckWidget(id: "fallback", type: .button, col: 0, row: 0, style: WidgetStyle(label: ""), haptic: HapticSpec(profile: .mechanicalClick))
                }
                return profile.widgets[index]
            },
            set: { updated in
                guard var profile = editingProfile, profile.widgets.indices.contains(index) else { return }
                profile.widgets[index] = updated
                editingProfile = profile
                commitEdit()
            }
        )
    }

    private func commitEdit() {
        guard let profile = editingProfile else { return }
        do {
            try coordinator.saveProfileFromEditor(profile)
        } catch {
            flashStatus("Save error: \(error.localizedDescription)")
        }
    }

    private func createNewProfile() {
        let id = "custom-\(UUID().uuidString.prefix(6).lowercased())"
        let profile = DeckProfile(
            id: id,
            name: "New Deck",
            icon: "square.grid.2x2",
            isDefault: false,
            matchRules: MatchRules(bundleIds: [], priority: 10),
            grid: DeckGridSpec(columns: 4, rows: 6, orientation: .portrait),
            widgets: []
        )
        editingProfile = profile
        selectedProfileId = profile.id
        selectedWidgetId = nil
        commitEdit()
    }

    private func duplicateCurrentProfile() {
        guard var copy = editingProfile else { return }
        copy.id = "\(copy.id)-copy-\(UUID().uuidString.prefix(4).lowercased())"
        copy.name = "\(copy.name) Copy"
        copy.isDefault = false
        editingProfile = copy
        selectedProfileId = copy.id
        commitEdit()
    }

    private func deleteCurrentProfile() {
        guard let profile = editingProfile else { return }
        try? coordinator.deleteProfile(id: profile.id)
        selectProfile(coordinator.profiles.first)
    }

    private func addWidget(type: WidgetType, colSpan: Int, rowSpan: Int, orientation: SliderOrientation? = nil) {
        guard var profile = editingProfile else { return }
        guard let slot = findFirstOpenSlot(in: profile, colSpan: colSpan, rowSpan: rowSpan) else {
            flashStatus("No free \(colSpan)×\(rowSpan) space on the grid.")
            return
        }

        let widgetId = "\(type.rawValue)-\(UUID().uuidString.prefix(5).lowercased())"
        let defaultHaptic: HapticProfile
        let defaultLabel: String
        let defaultIcon: String
        var config: WidgetConfig?

        switch type {
        case .button:
            defaultHaptic = .mechanicalClick
            defaultLabel = "MACRO"
            defaultIcon = "command"
        case .toggle:
            defaultHaptic = .mechanicalClick
            defaultLabel = "TOGGLE"
            defaultIcon = "power"
        case .rotaryDial:
            defaultHaptic = .heavyDetent
            defaultLabel = "DIAL"
            defaultIcon = "dial.medium"
            config = WidgetConfig(detentsPerRevolution: 24, hasCenterButton: true, continuous: false)
        case .slider:
            defaultHaptic = .rubberFader
            defaultLabel = "FADER"
            defaultIcon = "slider.vertical.3"
            config = WidgetConfig(orientation: orientation ?? .vertical, min: 0, max: 1, stepCount: 20, centerDetent: false)
        case .unknown:
            return
        }

        let newWidget = DeckWidget(
            id: widgetId,
            type: type,
            col: slot.col,
            row: slot.row,
            colSpan: colSpan,
            rowSpan: rowSpan,
            style: WidgetStyle(label: defaultLabel, icon: defaultIcon, accentColor: "#F59E0B", material: .anodized),
            haptic: HapticSpec(profile: defaultHaptic, intensity: 0.9),
            config: config,
            bindings: [:]
        )

        profile.widgets.append(newWidget)
        editingProfile = profile
        selectedWidgetId = newWidget.id
        commitEdit()
    }

    private func removeWidget(id: String) {
        guard var profile = editingProfile else { return }
        profile.widgets.removeAll { $0.id == id }
        editingProfile = profile
        selectedWidgetId = nil
        commitEdit()
    }

    private func tryMoveWidget(id: String, toCol: Int, toRow: Int) {
        guard var profile = editingProfile,
              let idx = profile.widgets.firstIndex(where: { $0.id == id }) else { return }
        var widget = profile.widgets[idx]
        guard toCol >= 0, toRow >= 0,
              toCol + widget.colSpan <= profile.grid.columns,
              toRow + widget.rowSpan <= profile.grid.rows else { return }

        let others = profile.widgets.filter { $0.id != id }
        let collides = others.contains { other in
            rectOverlaps(
                c1: toCol, r1: toRow, w1: widget.colSpan, h1: widget.rowSpan,
                c2: other.col, r2: other.row, w2: other.colSpan, h2: other.rowSpan
            )
        }
        guard !collides else {
            flashStatus("Target cells overlap another widget.")
            return
        }

        widget.col = toCol
        widget.row = toRow
        profile.widgets[idx] = widget
        editingProfile = profile
        commitEdit()
    }

    private func findFirstOpenSlot(in profile: DeckProfile, colSpan: Int, rowSpan: Int) -> (col: Int, row: Int)? {
        for r in 0...(max(0, profile.grid.rows - rowSpan)) {
            for c in 0...(max(0, profile.grid.columns - colSpan)) {
                let blocked = profile.widgets.contains { w in
                    rectOverlaps(c1: c, r1: r, w1: colSpan, h1: rowSpan, c2: w.col, r2: w.row, w2: w.colSpan, h2: w.rowSpan)
                }
                if !blocked { return (c, r) }
            }
        }
        return nil
    }

    private func rectOverlaps(c1: Int, r1: Int, w1: Int, h1: Int, c2: Int, r2: Int, w2: Int, h2: Int) -> Bool {
        c1 < (c2 + w2) && (c1 + w1) > c2 && r1 < (r2 + h2) && (r1 + h1) > r2
    }

    private func flashStatus(_ text: String) {
        statusBanner = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if statusBanner == text { statusBanner = nil }
        }
    }
}

// MARK: - Canvas Tile Preview

private struct EditorWidgetTileView: View {
    let widget: DeckWidget
    let isSelected: Bool

    var body: some View {
        let accent = Color(hex: widget.style.accentColor) ?? .orange
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(red: 0.14, green: 0.15, blue: 0.18))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(isSelected ? accent : Color.white.opacity(0.12), lineWidth: isSelected ? 2.5 : 1)
                )

            switch widget.type {
            case .rotaryDial:
                VStack(spacing: 4) {
                    ZStack {
                        Circle()
                            .strokeBorder(accent.opacity(0.6), lineWidth: 2)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                            .frame(width: 56, height: 56)
                        Circle()
                            .fill(accent)
                            .frame(width: 6, height: 6)
                            .offset(y: -18)
                    }
                    Text(widget.style.label)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                }
            case .slider:
                VStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.black.opacity(0.5))
                        .overlay(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(accent.opacity(0.75))
                                .frame(height: 30)
                        }
                        .frame(width: widget.config?.orientation == .horizontal ? 72 : 14,
                               height: widget.config?.orientation == .horizontal ? 14 : 64)
                    Text(widget.style.label)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                }
            case .button, .toggle:
                VStack(spacing: 4) {
                    Capsule()
                        .fill(accent)
                        .frame(width: 22, height: 3)
                    if let icon = widget.style.icon {
                        Image(systemName: icon)
                            .font(.system(size: 15))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    Text(widget.style.label)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let sub = widget.style.sublabel, !sub.isEmpty {
                        Text(sub)
                            .font(.system(size: 8, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(6)
            case .unknown:
                VStack(spacing: 4) {
                    Image(systemName: "questionmark.square.dashed")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                    Text(widget.rawType ?? "unsupported")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(6)
            }
        }
    }
}

extension Color {
    init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let intVal = UInt64(cleaned, radix: 16) else { return nil }
        let r = Double((intVal >> 16) & 0xFF) / 255.0
        let g = Double((intVal >> 8) & 0xFF) / 255.0
        let b = Double(intVal & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
