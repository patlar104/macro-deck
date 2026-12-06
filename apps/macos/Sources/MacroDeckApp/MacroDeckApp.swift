import AppKit
import MacroDeckCore
import SwiftUI

@main
struct MacroDeckApp: App {
    @State private var coordinator: MacroDeckCoordinator?
    @State private var bootError: String?

    init() {
        do {
            let coord = try MacroDeckCoordinator()
            _coordinator = State(initialValue: coord)
        } catch {
            _bootError = State(initialValue: error.localizedDescription)
        }
    }

    var body: some Scene {
        MenuBarExtra("Macro Deck", systemImage: "dial.medium.fill") {
            if let coordinator {
                MenuBarPopoverView(coordinator: coordinator)
                    .task {
                        if !coordinator.isServerRunning {
                            await coordinator.start(port: 9443)
                        }
                    }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Failed to start Macro Deck", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(bootError ?? "Unknown error")
                        .font(.caption)
                    Button("Quit") { NSApplication.shared.terminate(nil) }
                }
                .padding()
                .frame(width: 280)
            }
        }
        .menuBarExtraStyle(.window)

        Window("Pair Phone", id: "pairing") {
            if let coordinator {
                PairingSheetView(coordinator: coordinator)
            }
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 440, height: 560)

        Window("Macro Deck Studio", id: "editor") {
            if let coordinator {
                DeckEditorWindow(coordinator: coordinator)
            }
        }
        .defaultSize(width: 1120, height: 740)
    }
}

struct MenuBarPopoverView: View {
    @Bindable var coordinator: MacroDeckCoordinator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "dial.medium.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Macro Deck")
                        .font(.headline)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(coordinator.isServerRunning ? Color.green : Color.red)
                            .frame(width: 7, height: 7)
                        Text(coordinator.isServerRunning
                             ? "wss:// port \(coordinator.listeningPort) • Bonjour"
                             : (coordinator.serverError ?? "Server stopped"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text("\(coordinator.connectedClients.count) online")
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }

            // Accessibility banner
            if !coordinator.isAccessibilityTrusted {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Accessibility Permission Required", systemImage: "hand.raised.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.orange)
                    Text("Needed to trigger global hotkeys and watch window titles for contextual switching.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Open Accessibility Settings") {
                            coordinator.refreshAccessibilityStatus(prompt: true)
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                        Button("Recheck") {
                            coordinator.refreshAccessibilityStatus(prompt: false)
                        }
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            Divider()

            // Active Context & Profile Switcher
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("ACTIVE CONTEXT")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if coordinator.pinnedProfileId != nil {
                        Button("Unpin") { coordinator.unpinProfile() }
                            .buttonStyle(.link)
                            .font(.caption2)
                    }
                }

                if let app = coordinator.activeApp {
                    HStack(spacing: 6) {
                        Image(systemName: "macwindow")
                            .foregroundStyle(.secondary)
                        Text(app.name)
                            .font(.callout.weight(.medium))
                        if let title = app.windowTitle, !title.isEmpty {
                            Text("— \(title)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                VStack(spacing: 4) {
                    ForEach(coordinator.profiles) { profile in
                        let isSelected = coordinator.activeProfile?.id == profile.id
                        let isPinned = coordinator.pinnedProfileId == profile.id
                        Button {
                            coordinator.selectProfile(id: profile.id, pin: isSelected ? !isPinned : true)
                        } label: {
                            HStack {
                                Image(systemName: profile.icon ?? "square.grid.2x2")
                                    .frame(width: 18)
                                Text(profile.name)
                                    .font(.callout)
                                Spacer()
                                if isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                } else if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.caption.bold())
                                        .foregroundStyle(.green)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.15) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Connected clients
            if !coordinator.connectedClients.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("CONNECTED PHONES")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                    ForEach(coordinator.connectedClients) { client in
                        HStack {
                            Image(systemName: client.platform == .ios ? "iphone" : "smartphone")
                                .foregroundStyle(.green)
                            Text(client.deviceName)
                                .font(.caption)
                            Spacer()
                            Text(client.platform.rawValue.uppercased())
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Divider()

            // Primary Actions
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Button {
                        NSApplication.shared.activate(ignoringOtherApps: true)
                        openWindow(id: "pairing")
                    } label: {
                        Label("Pair Phone", systemImage: "qrcode")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)

                    Button {
                        NSApplication.shared.activate(ignoringOtherApps: true)
                        openWindow(id: "editor")
                    } label: {
                        Label("Deck Editor", systemImage: "slider.horizontal.3")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.regular)
                }

                HStack {
                    Toggle("Allow Shell Actions", isOn: $coordinator.allowShellCommands)
                        .font(.caption)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                    Spacer()
                    Button("Profiles Folder") {
                        NSWorkspace.shared.open(coordinator.profileStore.profilesDirectory)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            Divider()

            HStack {
                Text("Host ID: \(coordinator.tlsIdentity.hostId.uuidString.prefix(8))")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Quit") {
                    Task {
                        await coordinator.stop()
                        NSApplication.shared.terminate(nil)
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 330)
    }
}
