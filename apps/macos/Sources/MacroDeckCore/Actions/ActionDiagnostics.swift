import Foundation
import OSLog

public enum ActionDiagnosticSeverity: String, Sendable, Equatable {
    case warning
    case error
}

public enum ActionDiagnosticCode: String, Sendable, Equatable {
    case accessibilityNotTrusted
    case keyEventCreationFailed
    case unmappedKey
    case shellCommandsDisabled
    case shellCommandFailed
    case appNotFound
    case appLaunchFailed
    case profileNotFound
    case coreAudioUnavailable
    case coreAudioNotSettable
    case coreAudioOperationFailed
}

/// Host-only diagnostic emitted when an action fails or is blocked at runtime.
/// Never serialized to mobile clients.
public struct ActionDiagnostic: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let severity: ActionDiagnosticSeverity
    public let code: ActionDiagnosticCode
    public let message: String
    public let widgetId: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        severity: ActionDiagnosticSeverity,
        code: ActionDiagnosticCode,
        message: String,
        widgetId: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.severity = severity
        self.code = code
        self.message = message
        self.widgetId = widgetId
    }
}

enum ActionLog {
    static let actions = Logger(subsystem: "com.macrodeck", category: "actions")
    static let hotkeys = Logger(subsystem: "com.macrodeck", category: "hotkeys")
    static let audio = Logger(subsystem: "com.macrodeck", category: "audio")
}
