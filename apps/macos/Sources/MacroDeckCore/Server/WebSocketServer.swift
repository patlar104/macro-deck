import Foundation
import Network

public struct ConnectedClientInfo: Sendable, Equatable, Identifiable {
    public let id: String // clientId
    public let deviceName: String
    public let platform: ClientPlatform
    public let connectedAt: Date
    public var lastActivityAt: Date

    public init(id: String, deviceName: String, platform: ClientPlatform, connectedAt: Date, lastActivityAt: Date) {
        self.id = id
        self.deviceName = deviceName
        self.platform = platform
        self.connectedAt = connectedAt
        self.lastActivityAt = lastActivityAt
    }
}

public protocol WebSocketServerDelegate: AnyObject, Sendable {
    func server(_ server: WebSocketServer, didAuthenticateClient client: ConnectedClientInfo) async
    func server(_ server: WebSocketServer, didDisconnectClientId clientId: String) async
    func server(_ server: WebSocketServer, didReceiveControlEvent event: ControlEventMessage, from clientId: String) async
    func server(_ server: WebSocketServer, didSelectProfile request: ProfileSelectMessage, from clientId: String) async
}

/// Encrypted TLS (`wss://`) WebSocket server built on Apple's `Network.framework`.
/// Advertises Bonjour `_macrodeck._tcp` with TXT `id=<hostId>` and enforces
/// per-device token auth, unauthenticated timeout, and heartbeat timeout cleanup.
public actor WebSocketServer {
    public nonisolated let hostName: String
    public nonisolated let tlsIdentity: TLSIdentityManager
    public nonisolated let pairingManager: PairingManager

    public private(set) var listeningPort: UInt16 = 0
    public private(set) var isRunning: Bool = false

    private weak var delegate: WebSocketServerDelegate?
    private let networkQueue = DispatchQueue(label: "com.macrodeck.ws.network", qos: .userInteractive)
    private var listener: NWListener?
    private var sessions: [UUID: ClientSession] = [:]
    private var heartbeatTask: Task<Void, Never>?
    private let authTimeoutSeconds: TimeInterval
    private let heartbeatTimeoutSeconds: TimeInterval

    private struct ClientSession {
        let connectionId: UUID
        let connection: NWConnection
        var clientInfo: ConnectedClientInfo?
        let connectedAt: Date
        var lastActivityAt: Date
    }

    public init(
        hostName: String = Host.current().localizedName ?? "Macro Deck Host",
        tlsIdentity: TLSIdentityManager,
        pairingManager: PairingManager,
        authTimeoutSeconds: TimeInterval = 5.0,
        heartbeatTimeoutSeconds: TimeInterval = 20.0
    ) {
        self.hostName = hostName
        self.tlsIdentity = tlsIdentity
        self.pairingManager = pairingManager
        self.authTimeoutSeconds = authTimeoutSeconds
        self.heartbeatTimeoutSeconds = heartbeatTimeoutSeconds
    }

    public func setDelegate(_ delegate: WebSocketServerDelegate?) {
        self.delegate = delegate
    }

    /// Starts listening on `requestedPort` (pass `0` for an ephemeral OS-assigned port, ideal for tests).
    public func start(port requestedPort: UInt16 = 0, advertiseBonjour: Bool = true) async throws -> UInt16 {
        stop()

        let nwIdentity = try tlsIdentity.makeNWIdentity()
        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, nwIdentity)
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)

        let parameters = NWParameters(tls: tlsOptions)
        parameters.allowLocalEndpointReuse = true

        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

        let listener: NWListener
        if requestedPort == 0 {
            listener = try NWListener(using: parameters)
        } else if let nwPort = NWEndpoint.Port(rawValue: requestedPort) {
            listener = try NWListener(using: parameters, on: nwPort)
        } else {
            listener = try NWListener(using: parameters)
        }

        if advertiseBonjour {
            var txt = NWTXTRecord()
            txt["id"] = tlsIdentity.hostId.uuidString
            txt["v"] = "1"
            txt["fp"] = String(tlsIdentity.fingerprintHex.prefix(16))
            listener.service = NWListener.Service(
                name: hostName,
                type: "_macrodeck._tcp",
                txtRecord: txt
            )
        }

        self.listener = listener

        let boundPort: UInt16
        do {
            boundPort = try await withCheckedThrowingContinuation { continuation in
                let resumed = LockedFlag()
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if resumed.setOnce() {
                            let actualPort = listener.port?.rawValue ?? requestedPort
                            continuation.resume(returning: actualPort)
                        }
                    case .failed(let err):
                        if resumed.setOnce() {
                            continuation.resume(throwing: err)
                        }
                    case .cancelled:
                        if resumed.setOnce() {
                            continuation.resume(throwing: CancellationError())
                        }
                    default:
                        break
                    }
                }

                listener.newConnectionHandler = { [weak self] connection in
                    guard let self else { return }
                    Task {
                        await self.accept(connection: connection)
                    }
                }

                listener.start(queue: networkQueue)
            }
        } catch {
            listener.cancel()
            if self.listener === listener {
                self.listener = nil
            }
            throw error
        }

        self.listeningPort = boundPort
        self.isRunning = true
        startHeartbeatSweep()
        return boundPort
    }

    public func stop() {
        heartbeatTask?.cancel()
        heartbeatTask = nil

        listener?.cancel()
        listener = nil

        let activeSessions = Array(sessions.values)
        sessions.removeAll()
        for session in activeSessions {
            session.connection.cancel()
        }

        isRunning = false
        listeningPort = 0
    }

    public func connectedClients() -> [ConnectedClientInfo] {
        sessions.values.compactMap(\.clientInfo)
    }

    public func disconnectClient(clientId: String) async {
        let matching = sessions.filter { $0.value.clientInfo?.id == clientId }.map(\.key)
        for connId in matching {
            await closeSession(connectionId: connId)
        }
    }

    public func broadcast<T: Encodable & Sendable>(_ message: T) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        for session in sessions.values where session.clientInfo != nil {
            sendRawText(data, over: session.connection)
        }
    }

    public func send<T: Encodable & Sendable>(_ message: T, toClientId clientId: String) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        for session in sessions.values where session.clientInfo?.id == clientId {
            sendRawText(data, over: session.connection)
        }
    }

    // MARK: - Connection Lifecycle

    private func accept(connection: NWConnection) {
        let connId = UUID()
        let now = Date()
        sessions[connId] = ClientSession(
            connectionId: connId,
            connection: connection,
            clientInfo: nil,
            connectedAt: now,
            lastActivityAt: now
        )

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                Task { await self.receiveNext(connectionId: connId) }
            case .failed, .cancelled:
                Task { await self.closeSession(connectionId: connId) }
            default:
                break
            }
        }

        connection.start(queue: networkQueue)

        // Enforce unauthenticated handshake timeout
        let timeoutNs = UInt64(authTimeoutSeconds * 1_000_000_000)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNs)
            await self?.enforceAuthTimeout(connectionId: connId)
        }
    }

    private func enforceAuthTimeout(connectionId: UUID) async {
        guard let session = sessions[connectionId], session.clientInfo == nil else { return }
        sendErrorAndClose(.unauthenticated, message: "Authentication handshake timed out.", connectionId: connectionId, over: session.connection)
    }

    private func startHeartbeatSweep() {
        heartbeatTask?.cancel()
        let intervalNs = UInt64(max(heartbeatTimeoutSeconds / 2, 1.0) * 1_000_000_000)
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNs)
                await self?.sweepStaleSessions()
            }
        }
    }

    private func sweepStaleSessions() async {
        let now = Date()
        var staleIds: [UUID] = []
        for (connId, session) in sessions {
            if session.clientInfo != nil, now.timeIntervalSince(session.lastActivityAt) > heartbeatTimeoutSeconds {
                staleIds.append(connId)
            }
        }
        for connId in staleIds {
            await closeSession(connectionId: connId)
        }
    }

    private func receiveNext(connectionId: UUID) {
        guard let session = sessions[connectionId] else { return }
        session.connection.receiveMessage { [weak self] data, context, isComplete, error in
            guard let self else { return }
            Task {
                if let error {
                    _ = error
                    await self.closeSession(connectionId: connectionId)
                    return
                }

                if let wsMeta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata,
                   wsMeta.opcode == .close {
                    await self.closeSession(connectionId: connectionId)
                    return
                }

                if let data, !data.isEmpty, isComplete {
                    await self.handleIncomingData(data, connectionId: connectionId)
                }

                await self.receiveNext(connectionId: connectionId)
            }
        }
    }

    private func handleIncomingData(_ data: Data, connectionId: UUID) async {
        guard var session = sessions[connectionId] else { return }
        session.lastActivityAt = Date()
        sessions[connectionId] = session

        let decoded: InboundClientMessage
        do {
            decoded = try InboundClientMessage.decode(from: data)
        } catch {
            sendError(.protocolError, message: error.localizedDescription, over: session.connection)
            return
        }

        switch decoded {
        case .authPair(let pairMsg):
            let result = await pairingManager.exchangePairingCode(pairMsg)
            switch result {
            case .paired(let device):
                let info = ConnectedClientInfo(
                    id: device.clientId,
                    deviceName: device.deviceName,
                    platform: device.platform,
                    connectedAt: session.connectedAt,
                    lastActivityAt: Date()
                )
                session.clientInfo = info
                sessions[connectionId] = session
                let reply = AuthPairedMessage(
                    hostId: tlsIdentity.hostId.uuidString,
                    hostName: hostName,
                    deviceToken: device.deviceToken
                )
                sendCodable(reply, over: session.connection)
                await delegate?.server(self, didAuthenticateClient: info)

            case .error(let code, let message):
                sendErrorAndClose(code, message: message, connectionId: connectionId, over: session.connection)
            }

        case .authHello(let helloMsg):
            if let device = await pairingManager.authenticate(helloMsg) {
                let info = ConnectedClientInfo(
                    id: device.clientId,
                    deviceName: device.deviceName,
                    platform: device.platform,
                    connectedAt: session.connectedAt,
                    lastActivityAt: Date()
                )
                session.clientInfo = info
                sessions[connectionId] = session
                let reply = AuthOkMessage(hostId: tlsIdentity.hostId.uuidString, hostName: hostName)
                sendCodable(reply, over: session.connection)
                await delegate?.server(self, didAuthenticateClient: info)
            } else {
                sendErrorAndClose(.invalidToken, message: "Device token is invalid or revoked.", connectionId: connectionId, over: session.connection)
            }

        case .controlEvent(let eventMsg):
            guard let clientInfo = session.clientInfo else {
                sendErrorAndClose(.unauthenticated, message: "Authenticate before sending control events.", connectionId: connectionId, over: session.connection)
                return
            }
            await delegate?.server(self, didReceiveControlEvent: eventMsg, from: clientInfo.id)

        case .profileSelect(let selectMsg):
            guard let clientInfo = session.clientInfo else {
                sendErrorAndClose(.unauthenticated, message: "Authenticate before selecting profiles.", connectionId: connectionId, over: session.connection)
                return
            }
            await delegate?.server(self, didSelectProfile: selectMsg, from: clientInfo.id)

        case .ping(let pingMsg):
            let pong = HeartbeatMessage(type: "pong", ts: pingMsg.ts)
            sendCodable(pong, over: session.connection)

        case .pong:
            break
        }
    }

    private func closeSession(connectionId: UUID) async {
        guard let removed = sessions.removeValue(forKey: connectionId) else { return }
        removed.connection.cancel()
        if let clientInfo = removed.clientInfo {
            await delegate?.server(self, didDisconnectClientId: clientInfo.id)
        }
    }

    private func sendError(_ code: AuthErrorCode, message: String, over connection: NWConnection) {
        sendCodable(AuthErrorMessage(code: code, message: message), over: connection)
    }

    private func sendErrorAndClose(
        _ code: AuthErrorCode,
        message: String,
        connectionId: UUID,
        over connection: NWConnection
    ) {
        guard let data = try? JSONEncoder().encode(AuthErrorMessage(code: code, message: message)) else {
            Task { await self.closeSession(connectionId: connectionId) }
            return
        }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "textMessage", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            Task {
                // Brief grace period for peer to read the close/error frame before cancelling
                try? await Task.sleep(nanoseconds: 50_000_000)
                await self.closeSession(connectionId: connectionId)
            }
        })
    }

    private func sendCodable<T: Encodable>(_ value: T, over connection: NWConnection) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        sendRawText(data, over: connection)
    }

    private func sendRawText(_ data: Data, over connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "textMessage", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var triggered = false

    func setOnce() -> Bool {
        lock.withLock {
            if triggered { return false }
            triggered = true
            return true
        }
    }
}
