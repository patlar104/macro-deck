import AppKit
import MacroDeckCore
import SwiftUI

@MainActor
final class MacroDeckAppDelegate: NSObject, NSApplicationDelegate {
    var coordinator: MacroDeckCoordinator?
    var listenPort: UInt16 = MacroDeckEnvironment.production.defaultPort
    private var isStopping = false
    private var hasStopped = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let coordinator else { return }
        let port = listenPort
        Task { @MainActor in
            await coordinator.start(port: port)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let coordinator, !hasStopped else {
            return .terminateNow
        }
        if !isStopping {
            isStopping = true
            Task { @MainActor in
                await coordinator.stop()
                self.hasStopped = true
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Safety invariant: release held modifier keys synchronously before process exit
        coordinator?.actionRouter.hotkeyExecutor.releaseAllHeldKeys()
    }
}

@main
struct MacroDeckApp: App {
    @NSApplicationDelegateAdaptor(MacroDeckAppDelegate.self) private var appDelegate

    private let environment: MacroDeckEnvironment
    private let listenPort: UInt16
    @State private var coordinator: MacroDeckCoordinator?
    @State private var launchAtLogin = LaunchAtLoginManager()
    @State private var bootError: String?

    init() {
        let env = MacroDeckEnvironment.current()
        let port = env.resolvedPort()
        self.environment = env
        self.listenPort = port

        do {
            let coord = try MacroDeckCoordinator(environment: env, startBackgroundWatchers: true)
            _coordinator = State(initialValue: coord)
            appDelegate.coordinator = coord
            appDelegate.listenPort = port
        } catch {
            _bootError = State(initialValue: error.localizedDescription)
        }
    }

    var body: some Scene {
        MenuBarExtra(environment.displayName, systemImage: environment.menuBarSymbolName) {
            if let coordinator {
                ScrollView {
                    MenuBarPopoverView(
                        coordinator: coordinator,
                        launchAtLogin: launchAtLogin,
                        listenPort: listenPort
                    )
                }
                .frame(width: 360)
                .frame(maxHeight: 640)
                .task {
                    launchAtLogin.refresh()
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Failed to start \(environment.displayName)", systemImage: "exclamationmark.triangle.fill")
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

        Window(environment.windowTitle("Pair Phone"), id: "pairing") {
            if let coordinator {
                PairingSheetView(coordinator: coordinator)
            }
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 440, height: 560)

        Window(environment.windowTitle("Macro Deck Studio"), id: "editor") {
            if let coordinator {
                DeckEditorWindow(coordinator: coordinator)
            }
        }
        .defaultSize(width: 1120, height: 740)
    }
}

struct MenuBarPopoverView: View {
    @Bindable var coordinator: MacroDeckCoordinator
    @Bindable var launchAtLogin: LaunchAtLoginManager
    let listenPort: UInt16
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: coordinator.environment.menuBarSymbolName)
                    .font(.title2)
                    .foregroundStyle(coordinator.environment.isDebug ? .cyan : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(coordinator.environment.displayName)
                            .font(.headline)
                        if coordinator.environment.isDebug {
                            Text("DEBUG")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(.cyan)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.cyan.opacity(0.16), in: Capsule())
                        }
                    }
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

            // Recent action warning/error banner (host-only diagnostics)
            if let diagnostic = coordinator.lastActionDiagnostic {
                let tint: Color = diagnostic.severity == .error ? .red : .orange
                let iconName = diagnostic.severity == .error ? "exclamationmark.triangle.fill" : "info.circle.fill"
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Label(
                            diagnostic.severity == .error ? "Action Error" : "Action Warning",
                            systemImage: iconName
                        )
                        .font(.caption.bold())
                        .foregroundStyle(tint)
                        Spacer()
                        if coordinator.recentActionDiagnostics.count > 1 {
                            Text("\(coordinator.recentActionDiagnostics.count) recent")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Button("Dismiss") {
                            coordinator.dismissActionDiagnostics()
                        }
                        .buttonStyle(.link)
                        .font(.caption2)
                    }
                    Text(diagnostic.message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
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

            Divider()

            WatcherStatusPanelView(coordinator: coordinator)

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

                HStack {
                    Toggle(
                        "Launch at Login",
                        isOn: Binding(
                            get: { launchAtLogin.isEnabled },
                            set: { launchAtLogin.setEnabled($0) }
                        )
                    )
                    .font(.caption)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(!launchAtLogin.isSupported)

                    Spacer()

                    if launchAtLogin.requiresApproval {
                        Button("Approve in Settings") {
                            launchAtLogin.openLoginItemsSettings()
                        }
                        .buttonStyle(.link)
                        .font(.caption2)
                    } else if !launchAtLogin.isSupported {
                        Text("Requires .app bundle")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                if let error = launchAtLogin.lastError {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Divider()

            HStack {
                Text("Host ID: \(coordinator.tlsIdentity.hostId.uuidString.prefix(8)) • :\(coordinator.listeningPort > 0 ? coordinator.listeningPort : listenPort)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 350)
    }
}
