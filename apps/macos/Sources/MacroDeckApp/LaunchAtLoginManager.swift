import Foundation
import Observation
import ServiceManagement

/// Manages macOS Launch at Login registration via `SMAppService.mainApp`.
/// Only active when launched from a packaged `.app` bundle (unavailable for raw `swift run` binaries).
@MainActor
@Observable
final class LaunchAtLoginManager {
    let isSupported: Bool
    private(set) var status: SMAppService.Status = .notRegistered
    private(set) var lastError: String?

    var isEnabled: Bool {
        status == .enabled || status == .requiresApproval
    }

    var requiresApproval: Bool {
        status == .requiresApproval
    }

    init(bundleURL: URL = Bundle.main.bundleURL) {
        self.isSupported = bundleURL.pathExtension.lowercased() == "app"
        refresh()
    }

    func refresh() {
        guard isSupported else {
            status = .notFound
            return
        }
        status = SMAppService.mainApp.status
    }

    func setEnabled(_ enabled: Bool) {
        guard isSupported else {
            lastError = "Install the .app bundle to enable Launch at Login."
            return
        }
        lastError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
