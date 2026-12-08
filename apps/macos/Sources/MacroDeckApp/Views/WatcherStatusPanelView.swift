import AppKit
import MacroDeckCore
import SwiftUI

struct WatcherStatusPanelView: View {
    @Bindable var coordinator: MacroDeckCoordinator

    @State private var showPermissionsAndLists: Bool = false
    @State private var newChromiumBundleId: String = ""
    @State private var newWhitelistedBundleId: String = ""
    @State private var configError: String?

    var body: some View {
        let status = coordinator.watcherStatus
        let permissions = coordinator.watcherPermissions
        let config = coordinator.watcherConfig

        VStack(alignment: .leading, spacing: 8) {
            // Header + Mode Badge
            HStack(spacing: 6) {
                Label("MEDIA WATCHER", systemImage: "eye.fill")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                modeBadge(for: status.mode)
            }

            // Target App + Whitelist Badge
            HStack(spacing: 6) {
                if let target = status.activeTarget {
                    Image(systemName: target.isChromium ? "globe" : "play.rectangle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(target.displayName)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    if target.isWhitelisted {
                        badgePill("WHITELISTED", color: .green)
                    } else {
                        badgePill("BLOCKED", color: .secondary)
                    }
                    if target.isChromium {
                        badgePill("DOM", color: .blue)
                    }
                } else {
                    Text("No active media target observed")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }

            // Recent Action Status
            HStack(spacing: 6) {
                Image(systemName: "bolt.horizontal.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if let action = status.lastAction {
                    Text(action.summary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                } else {
                    Text("No watcher actions dispatched yet")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            // Primary Safety Controls: Kill Switch + Pause / Resume
            HStack(spacing: 6) {
                Button {
                    coordinator.dispatchWatcherCommand(.emergencyStop)
                } label: {
                    Label("Kill Switch", systemImage: "exclamationmark.octagon.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)

                Button {
                    if status.mode == .emergencyStopped {
                        coordinator.dispatchWatcherCommand(.resume)
                    } else {
                        coordinator.dispatchWatcherCommand(.togglePause)
                    }
                } label: {
                    Label(
                        pauseResumeButtonTitle(for: status.mode),
                        systemImage: status.mode == .active ? "pause.fill" : "play.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(status.mode == .active ? .orange : .green)
                .controlSize(.small)
            }

            // R2 Playback Controls
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Button {
                        coordinator.dispatchWatcherCommand(.skipIntro)
                    } label: {
                        Label("Skip +\(Int(config.skipIntroSeconds))s", systemImage: "forward.frame.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                    .disabled(status.mode == .emergencyStopped)

                    Button {
                        coordinator.dispatchWatcherCommand(.nextEpisode)
                    } label: {
                        Label("Next Ep", systemImage: "forward.end.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                    .disabled(status.mode == .emergencyStopped)
                }

                // Speed Row: Step + Direct 2x/4x/8x/16x + 1x Reset
                HStack(spacing: 4) {
                    Button("\(status.formattedSpeed)x") {
                        coordinator.dispatchWatcherCommand(.speedStep)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                    .disabled(status.mode == .emergencyStopped)
                    .help("Step playback speed (1x -> 2x -> 4x -> 8x -> 16x -> 1x)")

                    ForEach([2.0, 4.0, 8.0, 16.0], id: \.self) { rate in
                        let isSelected = abs(status.playbackSpeed - rate) < 0.01
                        Button("\(Int(rate))x") {
                            coordinator.dispatchWatcherCommand(.speedSet, playbackRate: rate)
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                        .tint(isSelected ? .purple : .secondary)
                        .disabled(status.mode == .emergencyStopped)
                    }

                    Button("1x") {
                        coordinator.dispatchWatcherCommand(.speedReset)
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                    .disabled(status.mode == .emergencyStopped)
                }

                HStack(spacing: 6) {
                    Button {
                        coordinator.dispatchWatcherCommand(.toggleMute)
                    } label: {
                        Label(
                            status.isMuted ? "Unmute" : "Mute",
                            systemImage: status.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                    .tint(status.isMuted ? .red : .accentColor)
                    .disabled(status.mode == .emergencyStopped)

                    Button {
                        coordinator.dispatchWatcherCommand(.toggleFullscreen)
                    } label: {
                        Label("Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.small)
                    .disabled(status.mode == .emergencyStopped)
                }
            }

            // Permission Badges Summary Row
            HStack(spacing: 6) {
                permissionBadge("Automation", detail: automationBadgeDetail(permissions.chromiumStatus), ok: isAutomationOK(permissions.chromiumStatus))
                permissionBadge("AX", detail: permissions.accessibilityTrusted ? "OK" : "DENIED", ok: permissions.accessibilityTrusted)
                permissionBadge("Screen", detail: permissions.screenRecordingAuthorized ? "OK" : "DENIED", ok: permissions.screenRecordingAuthorized)
                Spacer()
                Button {
                    coordinator.refreshWatcherPermissions()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .help("Refresh permission health")
            }

            // Expandable Permissions Help & Editable Target Bundle IDs
            DisclosureGroup("Permissions & Target Lists", isExpanded: $showPermissionsAndLists) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        if !permissions.accessibilityTrusted {
                            Button("Accessibility Settings") {
                                openPrivacyPane("Privacy_Accessibility")
                            }
                            .controlSize(.mini)
                        }
                        if !permissions.screenRecordingAuthorized {
                            Button("Screen Recording") {
                                openPrivacyPane("Privacy_ScreenCapture")
                            }
                            .controlSize(.mini)
                        }
                        if permissions.chromiumStatus == .automationDenied {
                            Button("Automation Settings") {
                                openPrivacyPane("Privacy_Automation")
                            }
                            .controlSize(.mini)
                        }
                    }

                    bundleIdEditor(
                        title: "Chromium Browsers",
                        bundleIds: config.chromiumBundleIds,
                        draft: $newChromiumBundleId,
                        placeholder: "com.example.Browser",
                        onAdd: { bundleId in
                            var updated = config
                            if !updated.chromiumBundleIds.contains(bundleId) {
                                updated.chromiumBundleIds.append(bundleId)
                                applyConfigUpdate(updated)
                            }
                        },
                        onRemove: { bundleId in
                            var updated = config
                            updated.chromiumBundleIds.removeAll { $0 == bundleId }
                            applyConfigUpdate(updated)
                        }
                    )

                    bundleIdEditor(
                        title: "Whitelisted Targets",
                        bundleIds: config.whitelistedTargetBundleIds,
                        draft: $newWhitelistedBundleId,
                        placeholder: "com.example.Player",
                        onAdd: { bundleId in
                            var updated = config
                            if !updated.whitelistedTargetBundleIds.contains(bundleId) {
                                updated.whitelistedTargetBundleIds.append(bundleId)
                                applyConfigUpdate(updated)
                            }
                        },
                        onRemove: { bundleId in
                            var updated = config
                            updated.whitelistedTargetBundleIds.removeAll { $0 == bundleId }
                            applyConfigUpdate(updated)
                        }
                    )

                    HStack {
                        Toggle("Auto Ads", isOn: configBinding(\.autoSkipAds))
                            .font(.caption2)
                        Toggle("Intro", isOn: configBinding(\.autoSkipIntro))
                            .font(.caption2)
                        Toggle("Overlays", isOn: configBinding(\.autoDismissOverlays))
                            .font(.caption2)
                        Spacer()
                        Button("Defaults") {
                            applyConfigUpdate(WatcherConfiguration())
                        }
                        .controlSize(.mini)
                    }

                    if let configError {
                        Text(configError)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }
                .padding(.top, 4)
            }
            .font(.caption.weight(.medium))
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Helpers

    private func modeBadge(for mode: WatcherMode) -> some View {
        let color: Color
        switch mode {
        case .active: color = .green
        case .paused: color = .orange
        case .emergencyStopped: color = .red
        }
        return badgePill(mode.displayBadge, color: color)
    }

    private func badgePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
    }

    private func permissionBadge(_ title: String, detail: String, ok: Bool) -> some View {
        let color: Color = ok ? .green : .orange
        return HStack(spacing: 3) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Text("\(title): \(detail)")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(color.opacity(0.10), in: Capsule())
    }

    private func pauseResumeButtonTitle(for mode: WatcherMode) -> String {
        switch mode {
        case .active: return "Pause"
        case .paused: return "Resume"
        case .emergencyStopped: return "Resume Watcher"
        }
    }

    private func isAutomationOK(_ status: ChromiumBridgeStatus) -> Bool {
        status == .idle || status == .ready || status == .noActiveTab
    }

    private func automationBadgeDetail(_ status: ChromiumBridgeStatus) -> String {
        switch status {
        case .idle: return "IDLE"
        case .ready: return "OK"
        case .automationDenied: return "DENIED"
        case .jsFromAppleEventsDisabled: return "JS OFF"
        case .noActiveTab: return "NO TAB"
        case .scriptError: return "ERR"
        }
    }

    private func configBinding(_ keyPath: WritableKeyPath<WatcherConfiguration, Bool>) -> Binding<Bool> {
        Binding(
            get: { coordinator.watcherConfig[keyPath: keyPath] },
            set: { newValue in
                var updated = coordinator.watcherConfig
                updated[keyPath: keyPath] = newValue
                applyConfigUpdate(updated)
            }
        )
    }

    private func applyConfigUpdate(_ config: WatcherConfiguration) {
        do {
            try coordinator.updateWatcherConfiguration(config)
            configError = nil
        } catch {
            configError = error.localizedDescription
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    @ViewBuilder
    private func bundleIdEditor(
        title: String,
        bundleIds: [String],
        draft: Binding<String>,
        placeholder: String,
        onAdd: @escaping (String) -> Void,
        onRemove: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)

            ForEach(bundleIds, id: \.self) { bundleId in
                HStack(spacing: 4) {
                    Text(bundleId)
                        .font(.caption2.monospaced())
                        .lineLimit(1)
                    Spacer()
                    Button {
                        onRemove(bundleId)
                    } label: {
                        Image(systemName: "minus.circle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 4) {
                TextField(placeholder, text: draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption2.monospaced())
                Button("Add") {
                    let trimmed = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    onAdd(trimmed)
                    draft.wrappedValue = ""
                }
                .controlSize(.mini)
            }
        }
    }
}
