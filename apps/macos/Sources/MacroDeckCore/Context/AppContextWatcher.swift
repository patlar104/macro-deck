import AppKit
import ApplicationServices
import Foundation

/// Event-driven macOS active application and window-title observer.
/// Uses `NSWorkspace` activation notifications and attaches an `AXObserver` ONLY for apps
/// whose configured profiles specify `windowTitleRegex` — zero polling.
@MainActor
public final class AppContextWatcher {
    public typealias ChangeHandler = @MainActor (ActiveAppInfo) -> Void

    private let onChange: ChangeHandler
    private let requiresWindowTitleForBundleId: @MainActor (String) -> Bool

    private var workspaceObserver: NSObjectProtocol?
    private var currentAXObserver: AXObserver?
    private var currentObservedAppElement: AXUIElement?
    private var currentObservedWindowElement: AXUIElement?
    private var currentAppInfo: ActiveAppInfo?

    public init(
        requiresWindowTitleForBundleId: @escaping @MainActor (String) -> Bool,
        onChange: @escaping ChangeHandler
    ) {
        self.requiresWindowTitleForBundleId = requiresWindowTitleForBundleId
        self.onChange = onChange
    }

    public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        // Use string literal "AXTrustedCheckOptionPrompt" to avoid Swift 6 concurrency warning on CFString global
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public func start() {
        stop()
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            Task { @MainActor [weak self] in
                self?.handleActivatedApplication(app)
            }
        }

        if let frontmost = NSWorkspace.shared.frontmostApplication {
            handleActivatedApplication(frontmost)
        }
    }

    public func stop() {
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceObserver = nil
        }
        teardownAXObserver()
    }

    /// Re-evaluates whether the currently frontmost app needs an AXObserver (e.g., after profiles reload).
    public func refreshCurrentApplication() {
        if let frontmost = NSWorkspace.shared.frontmostApplication {
            handleActivatedApplication(frontmost)
        }
    }

    private func handleActivatedApplication(_ app: NSRunningApplication) {
        teardownAXObserver()

        let bundleId = app.bundleIdentifier ?? "unknown.bundle"
        let name = app.localizedName ?? bundleId
        let pid = app.processIdentifier

        var title: String?
        if requiresWindowTitleForBundleId(bundleId), Self.isAccessibilityTrusted(prompt: false) {
            attachAXObserver(pid: pid)
            title = readFocusedWindowTitle(pid: pid)
        }

        let info = ActiveAppInfo(bundleId: bundleId, name: name, windowTitle: title)
        currentAppInfo = info
        onChange(info)
    }

    private func attachAXObserver(pid: pid_t) {
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let watcher = Unmanaged<AppContextWatcher>.fromOpaque(refcon).takeUnretainedValue()
            let notifName = notification as String
            Task { @MainActor in
                watcher.handleAXNotification(notifName)
            }
        }

        let createResult = AXObserverCreate(pid, callback, &observer)
        guard createResult == .success, let observer else { return }

        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        AXObserverAddNotification(observer, appElement, kAXFocusedWindowChangedNotification as CFString, refcon)
        AXObserverAddNotification(observer, appElement, kAXTitleChangedNotification as CFString, refcon)

        // Also attach kAXTitleChangedNotification directly to the focused window if present
        if let focusedWindow = copyFocusedWindow(appElement: appElement) {
            AXObserverAddNotification(observer, focusedWindow, kAXTitleChangedNotification as CFString, refcon)
            currentObservedWindowElement = focusedWindow
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        currentAXObserver = observer
        currentObservedAppElement = appElement
    }

    private func teardownAXObserver() {
        if let observer = currentAXObserver {
            if let winEl = currentObservedWindowElement {
                AXObserverRemoveNotification(observer, winEl, kAXTitleChangedNotification as CFString)
            }
            if let appEl = currentObservedAppElement {
                AXObserverRemoveNotification(observer, appEl, kAXFocusedWindowChangedNotification as CFString)
                AXObserverRemoveNotification(observer, appEl, kAXTitleChangedNotification as CFString)
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        currentAXObserver = nil
        currentObservedAppElement = nil
        currentObservedWindowElement = nil
    }

    private func handleAXNotification(_ notification: String) {
        guard let observer = currentAXObserver,
              let appElement = currentObservedAppElement,
              var info = currentAppInfo else {
            return
        }

        if notification == (kAXFocusedWindowChangedNotification as String) {
            if let prevWin = currentObservedWindowElement {
                AXObserverRemoveNotification(observer, prevWin, kAXTitleChangedNotification as CFString)
                currentObservedWindowElement = nil
            }
            if let focusedWin = copyFocusedWindow(appElement: appElement) {
                let refcon = Unmanaged.passUnretained(self).toOpaque()
                AXObserverAddNotification(observer, focusedWin, kAXTitleChangedNotification as CFString, refcon)
                currentObservedWindowElement = focusedWin
            }
        }

        let newTitle = readWindowTitle(from: currentObservedWindowElement ?? copyFocusedWindow(appElement: appElement))
        if newTitle != info.windowTitle {
            info.windowTitle = newTitle
            currentAppInfo = info
            onChange(info)
        }
    }

    private func copyFocusedWindow(appElement: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value)
        guard status == .success, let value else { return nil }
        return (value as! AXUIElement)
    }

    private func readFocusedWindowTitle(pid: pid_t) -> String? {
        let appElement = AXUIElementCreateApplication(pid)
        return readWindowTitle(from: copyFocusedWindow(appElement: appElement))
    }

    private func readWindowTitle(from windowElement: AXUIElement?) -> String? {
        guard let windowElement else { return nil }
        var titleValue: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(windowElement, kAXTitleAttribute as CFString, &titleValue)
        guard status == .success, let title = titleValue as? String else { return nil }
        return title
    }
}
