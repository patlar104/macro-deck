import Foundation

public protocol AppleScriptExecuting: Sendable {
    func runAppleScript(_ script: String, timeout: TimeInterval) async throws -> String
}

public protocol ChromiumBridging: Sendable {
    func evaluateDOMWatcherTick(
        bundleId: String,
        preferredWindowTitle: String?,
        config: WatcherConfiguration
    ) async throws -> ChromiumDOMScanResult

    func executePlaybackScript(
        bundleId: String,
        preferredWindowTitle: String?,
        script: String
    ) async throws -> ChromiumDOMScanResult
}

public enum ChromiumBridgeError: Error, Sendable, Equatable, LocalizedError {
    case automationDenied(String)
    case jsFromAppleEventsDisabled(String)
    case noActiveTab(String)
    case scriptError(String)

    public var status: ChromiumBridgeStatus {
        switch self {
        case .automationDenied:
            return .automationDenied
        case .jsFromAppleEventsDisabled:
            return .jsFromAppleEventsDisabled
        case .noActiveTab:
            return .noActiveTab
        case .scriptError:
            return .scriptError
        }
    }

    public var errorDescription: String? {
        switch self {
        case .automationDenied(let msg),
             .jsFromAppleEventsDisabled(let msg),
             .noActiveTab(let msg),
             .scriptError(let msg):
            return msg
        }
    }

    public static func classify(message: String) -> ChromiumBridgeError {
        let lower = message.lowercased()
        if lower.contains("-1743") || lower.contains("not authorized") {
            return .automationDenied(message)
        }
        if lower.contains("-1728")
            || lower.contains("allow javascript from apple events")
            || lower.contains("turned off") {
            return .jsFromAppleEventsDisabled(message)
        }
        if lower.contains("__macrodeck_no_tab__")
            || lower.contains("no active tab")
            || lower.contains("can't get active tab")
            || lower.contains("can't get window")
            || lower.contains("missing window")
            || lower.contains("no window")
            || lower.contains("missing value") {
            return .noActiveTab(message)
        }
        return .scriptError(message)
    }
}

public struct ChromiumWindowInfo: Sendable, Equatable {
    public let index: Int
    public let name: String
    public let visible: Bool
    public let minimized: Bool
    public let hasActiveTabURL: Bool

    public init(
        index: Int,
        name: String,
        visible: Bool,
        minimized: Bool,
        hasActiveTabURL: Bool
    ) {
        self.index = index
        self.name = name
        self.visible = visible
        self.minimized = minimized
        self.hasActiveTabURL = hasActiveTabURL
    }

    public var isAuxiliaryOrLittleArc: Bool {
        if !hasActiveTabURL {
            return true
        }
        let lower = name.lowercased()
        return lower.contains("little arc")
            || lower.contains("picture-in-picture")
            || lower.contains("picture in picture")
            || lower.contains("devtools")
            || lower.contains("developer tools")
    }
}

public final class ProcessAppleScriptExecutor: AppleScriptExecuting, Sendable {
    public init() {}

    public func runAppleScript(_ script: String, timeout: TimeInterval) async throws -> String {
        let clampedTimeout = max(timeout, 0.1)
        let state = ProcessExecutionState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", script]

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe
                state.attach(process: process)

                let readGroup = DispatchGroup()
                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    state.setStdout(data)
                    readGroup.leave()
                }

                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    state.setStderr(data)
                    readGroup.leave()
                }

                let timeoutItem = DispatchWorkItem {
                    if state.markCompleted() {
                        state.terminateIfRunning()
                        continuation.resume(throwing: ChromiumBridgeError.scriptError("AppleScript execution timed out after \(clampedTimeout)s"))
                    }
                }
                state.attachTimeout(timeoutItem)
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + clampedTimeout, execute: timeoutItem)

                process.terminationHandler = { proc in
                    readGroup.notify(queue: DispatchQueue.global(qos: .utility)) {
                        state.cancelTimeout()
                        guard state.markCompleted() else { return }

                        let stdoutString = String(data: state.stdoutData, encoding: .utf8) ?? ""
                        let stderrString = (String(data: state.stderrData, encoding: .utf8) ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)

                        if proc.terminationStatus == 0 {
                            continuation.resume(returning: stdoutString.trimmingCharacters(in: .whitespacesAndNewlines))
                        } else {
                            let message = stderrString.isEmpty
                                ? "osascript exited with status \(proc.terminationStatus)"
                                : stderrString
                            continuation.resume(throwing: ChromiumBridgeError.classify(message: message))
                        }
                    }
                }

                do {
                    try process.run()
                } catch {
                    state.cancelTimeout()
                    if state.markCompleted() {
                        continuation.resume(throwing: ChromiumBridgeError.scriptError("Failed to launch osascript: \(error.localizedDescription)"))
                    }
                }
            }
        } onCancel: {
            state.cancelTimeout()
            state.terminateIfRunning()
        }
    }
}

private final class ProcessExecutionState: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private var process: Process?
    private var timeoutItem: DispatchWorkItem?
    private var _stdout = Data()
    private var _stderr = Data()

    var stdoutData: Data { lock.withLock { _stdout } }
    var stderrData: Data { lock.withLock { _stderr } }

    func attach(process: Process) {
        lock.withLock {
            self.process = process
        }
    }

    func attachTimeout(_ item: DispatchWorkItem) {
        lock.withLock {
            self.timeoutItem = item
        }
    }

    func cancelTimeout() {
        let item = lock.withLock { () -> DispatchWorkItem? in
            let current = self.timeoutItem
            self.timeoutItem = nil
            return current
        }
        item?.cancel()
    }

    func setStdout(_ data: Data) {
        lock.withLock {
            _stdout = data
        }
    }

    func setStderr(_ data: Data) {
        lock.withLock {
            _stderr = data
        }
    }

    func markCompleted() -> Bool {
        lock.withLock {
            if completed { return false }
            completed = true
            return true
        }
    }

    func terminateIfRunning() {
        let proc = lock.withLock { process }
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }
}

public final class ChromiumBridge: ChromiumBridging, @unchecked Sendable {
    public static let arcBundleId = "company.thebrowser.Browser"
    private static let noTabSentinel = "__MACRODECK_NO_TAB__"
    private static let columnDelimiter = "<<<MD_COL>>>"
    private static let rowDelimiter = "<<<MD_ROW>>>"

    private let appleScriptExecutor: any AppleScriptExecuting
    private let timeout: TimeInterval

    public init(
        appleScriptExecutor: any AppleScriptExecuting = ProcessAppleScriptExecutor(),
        timeout: TimeInterval = 2.5
    ) {
        self.appleScriptExecutor = appleScriptExecutor
        self.timeout = max(timeout, 0.25)
    }

    public func evaluateDOMWatcherTick(
        bundleId: String,
        preferredWindowTitle: String? = nil,
        config: WatcherConfiguration = WatcherConfiguration()
    ) async throws -> ChromiumDOMScanResult {
        let script = ChromiumDOMScripts.ensureObserverAndScanScript(config: config)
        return try await executePlaybackScript(
            bundleId: bundleId,
            preferredWindowTitle: preferredWindowTitle,
            script: script
        )
    }

    public func executePlaybackScript(
        bundleId: String,
        preferredWindowTitle: String? = nil,
        script: String
    ) async throws -> ChromiumDOMScanResult {
        let normalizedTitle = preferredWindowTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPreferredTitle = normalizedTitle.map { !$0.isEmpty } ?? false

        if bundleId == Self.arcBundleId || hasPreferredTitle {
            return try await executeWithWindowHierarchy(
                bundleId: bundleId,
                preferredWindowTitle: normalizedTitle,
                javascript: script
            )
        }

        let frontScript = Self.makeFrontWindowExecuteScript(bundleId: bundleId, javascript: script)
        do {
            let output = try await runClassifiedAppleScript(frontScript)
            if output.trimmingCharacters(in: .whitespacesAndNewlines) == Self.noTabSentinel {
                return try await executeWithWindowHierarchy(
                    bundleId: bundleId,
                    preferredWindowTitle: nil,
                    javascript: script
                )
            }
            return try decodeScanResult(from: output)
        } catch let error as ChromiumBridgeError {
            switch error {
            case .automationDenied, .jsFromAppleEventsDisabled:
                throw error
            case .noActiveTab, .scriptError:
                return try await executeWithWindowHierarchy(
                    bundleId: bundleId,
                    preferredWindowTitle: nil,
                    javascript: script
                )
            }
        }
    }

    // MARK: - Window Hierarchy Resolution (Arc & Fallback)

    private func executeWithWindowHierarchy(
        bundleId: String,
        preferredWindowTitle: String?,
        javascript: String
    ) async throws -> ChromiumDOMScanResult {
        let probeScript = Self.makeWindowProbeScript(bundleId: bundleId)
        let probeOutput = try await runClassifiedAppleScript(probeScript)
        let trimmedProbe = probeOutput.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedProbe.isEmpty || trimmedProbe == Self.noTabSentinel {
            throw ChromiumBridgeError.noActiveTab("No open Chromium windows or active tab for \(bundleId)")
        }

        let windows = Self.parseWindowProbeOutput(trimmedProbe)
        guard !windows.isEmpty else {
            throw ChromiumBridgeError.noActiveTab("No selectable Chromium windows found for \(bundleId)")
        }

        let targetIndex = Self.selectTargetWindowIndex(from: windows, preferredWindowTitle: preferredWindowTitle)
        let indexedScript = Self.makeIndexedWindowExecuteScript(
            bundleId: bundleId,
            windowIndex: targetIndex,
            javascript: javascript
        )
        let output = try await runClassifiedAppleScript(indexedScript)
        if output.trimmingCharacters(in: .whitespacesAndNewlines) == Self.noTabSentinel {
            throw ChromiumBridgeError.noActiveTab("Target window \(targetIndex) has no active tab in \(bundleId)")
        }
        return try decodeScanResult(from: output)
    }

    private func runClassifiedAppleScript(_ script: String) async throws -> String {
        do {
            return try await appleScriptExecutor.runAppleScript(script, timeout: timeout)
        } catch let error as ChromiumBridgeError {
            throw error
        } catch {
            throw ChromiumBridgeError.classify(message: error.localizedDescription)
        }
    }

    private func decodeScanResult(from rawOutput: String) throws -> ChromiumDOMScanResult {
        let trimmed = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "missing value" || trimmed == Self.noTabSentinel {
            throw ChromiumBridgeError.noActiveTab("Empty or missing JavaScript response from active tab")
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw ChromiumBridgeError.scriptError("Non-UTF8 JavaScript response")
        }
        do {
            return try JSONDecoder().decode(ChromiumDOMScanResult.self, from: data)
        } catch {
            throw ChromiumBridgeError.scriptError("Failed to decode ChromiumDOMScanResult: \(error.localizedDescription)")
        }
    }

    // MARK: - AppleScript Builders & Parsers

    public static func escapeForAppleScript(_ raw: String) -> String {
        var escaped = raw.replacingOccurrences(of: "\\", with: "\\\\")
        escaped = escaped.replacingOccurrences(of: "\"", with: "\\\"")
        escaped = escaped.replacingOccurrences(of: "\r", with: "\\r")
        escaped = escaped.replacingOccurrences(of: "\n", with: "\\n")
        escaped = escaped.replacingOccurrences(of: "\t", with: "\\t")
        return escaped
    }

    public static func makeFrontWindowExecuteScript(bundleId: String, javascript: String) -> String {
        let escapedBundle = escapeForAppleScript(bundleId)
        let escapedJS = escapeForAppleScript(javascript)
        return """
        tell application id "\(escapedBundle)"
            if (count of windows) is 0 then return "\(noTabSentinel)"
            set targetTab to active tab of front window
            set tabURL to ""
            try
                set tabURL to (URL of targetTab as string)
            end try
            if tabURL is "" or tabURL is "about:blank" or tabURL is "missing value" then return "\(noTabSentinel)"
            return (execute targetTab javascript "\(escapedJS)")
        end tell
        """
    }

    public static func makeWindowProbeScript(bundleId: String) -> String {
        let escapedBundle = escapeForAppleScript(bundleId)
        return """
        tell application id "\(escapedBundle)"
            set winCount to count of windows
            if winCount is 0 then return "\(noTabSentinel)"
            set outText to ""
            repeat with i from 1 to winCount
                set w to window i
                set wName to ""
                try
                    set wName to (name of w as string)
                end try
                set wVis to "true"
                try
                    set wVis to (visible of w as string)
                end try
                set wMin to "false"
                try
                    set wMin to (minimized of w as string)
                on error
                    try
                        set wMin to (miniaturized of w as string)
                    end try
                end try
                set hasURL to "false"
                try
                    set u to (URL of active tab of w as string)
                    if u is not "" and u is not "about:blank" and u is not "missing value" then
                        set hasURL to "true"
                    end if
                end try
                set outText to outText & (i as string) & "\(columnDelimiter)" & wName & "\(columnDelimiter)" & wVis & "\(columnDelimiter)" & wMin & "\(columnDelimiter)" & hasURL & "\(rowDelimiter)"
            end repeat
            return outText
        end tell
        """
    }

    public static func makeIndexedWindowExecuteScript(
        bundleId: String,
        windowIndex: Int,
        javascript: String
    ) -> String {
        let escapedBundle = escapeForAppleScript(bundleId)
        let escapedJS = escapeForAppleScript(javascript)
        return """
        tell application id "\(escapedBundle)"
            if (count of windows) < \(windowIndex) then return "\(noTabSentinel)"
            set targetTab to active tab of window \(windowIndex)
            set tabURL to ""
            try
                set tabURL to (URL of targetTab as string)
            end try
            if tabURL is "" or tabURL is "about:blank" or tabURL is "missing value" then return "\(noTabSentinel)"
            return (execute targetTab javascript "\(escapedJS)")
        end tell
        """
    }

    public static func parseWindowProbeOutput(_ raw: String) -> [ChromiumWindowInfo] {
        let rows = raw.components(separatedBy: rowDelimiter)
        var windows: [ChromiumWindowInfo] = []
        for row in rows {
            let trimmedRow = row.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedRow.isEmpty { continue }
            let cols = trimmedRow.components(separatedBy: columnDelimiter)
            guard cols.count >= 5, let index = Int(cols[0].trimmingCharacters(in: .whitespacesAndNewlines)) else {
                continue
            }
            let name = cols[1]
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let visible = parseBool(cols[2], defaultValue: true)
            let minimized = parseBool(cols[3], defaultValue: false)
            let hasActiveTabURL = parseBool(cols[4], defaultValue: false)
            windows.append(
                ChromiumWindowInfo(
                    index: index,
                    name: name,
                    visible: visible,
                    minimized: minimized,
                    hasActiveTabURL: hasActiveTabURL
                )
            )
        }
        return windows
    }

    public static func selectTargetWindowIndex(
        from windows: [ChromiumWindowInfo],
        preferredWindowTitle: String?
    ) -> Int {
        let trimmedPreferred = preferredWindowTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let preferred = trimmedPreferred, !preferred.isEmpty {
            if let exactNonAux = windows.first(where: {
                $0.visible && !$0.minimized && !$0.isAuxiliaryOrLittleArc
                    && $0.name.localizedCaseInsensitiveCompare(preferred) == .orderedSame
            }) {
                return exactNonAux.index
            }
            if let matchNonAux = windows.first(where: {
                $0.visible && !$0.minimized && !$0.isAuxiliaryOrLittleArc
                    && $0.name.localizedCaseInsensitiveContains(preferred)
            }) {
                return matchNonAux.index
            }
            if let matchVisible = windows.first(where: {
                $0.visible && !$0.minimized
                    && $0.name.localizedCaseInsensitiveContains(preferred)
            }) {
                return matchVisible.index
            }
        }

        if let firstMediaWindow = windows.first(where: {
            $0.visible && !$0.minimized && !$0.isAuxiliaryOrLittleArc
        }) {
            return firstMediaWindow.index
        }

        if let firstURLWindow = windows.first(where: {
            $0.visible && !$0.minimized && $0.hasActiveTabURL
        }) {
            return firstURLWindow.index
        }

        if let firstVisible = windows.first(where: { $0.visible && !$0.minimized }) {
            return firstVisible.index
        }

        return windows.first?.index ?? 1
    }

    private static func parseBool(_ raw: String, defaultValue: Bool) -> Bool {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes":
            return true
        case "false", "0", "no":
            return false
        default:
            return defaultValue
        }
    }
}
