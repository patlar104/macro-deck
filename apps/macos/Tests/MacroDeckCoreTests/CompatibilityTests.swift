import Foundation
import MacroDeckCore
import Security
import XCTest

final class CompatibilityTests: XCTestCase {

    private func compatFixturesDir() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // MacroDeckCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // apps
            .deletingLastPathComponent() // macro-deck
            .appendingPathComponent("protocol/fixtures/compat", isDirectory: true)
    }

    private func mainFixturesDir() -> URL {
        compatFixturesDir().deletingLastPathComponent()
    }

    // MARK: - 1. Compatibility Fixtures & Tolerant Decoding

    func testCompatFixturesDecodeAndClientSanitize() throws {
        let dir = compatFixturesDir()
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        // 1. future-unknown-widget-profile.json
        let profileData = try Data(contentsOf: dir.appendingPathComponent("future-unknown-widget-profile.json"))
        let profile = try decoder.decode(DeckProfile.self, from: profileData)
        XCTAssertEqual(profile.schemaVersion, "2.0")
        XCTAssertEqual(profile.id, "compat-future-profile")
        XCTAssertEqual(profile.widgets.count, 3)

        let knownBtn = profile.widgets[0]
        XCTAssertEqual(knownBtn.type, .button)
        XCTAssertNil(knownBtn.rawType)
        XCTAssertEqual(knownBtn.bindings?["press"]?.modifiers, [.cmd]) // "future_hyper" skipped

        let unknownWidget = profile.widgets[1]
        XCTAssertEqual(unknownWidget.id, "unknown-xy-pad")
        XCTAssertEqual(unknownWidget.type, .unknown)
        XCTAssertEqual(unknownWidget.rawType, "xy_pad")
        XCTAssertEqual(unknownWidget.col, 1)
        XCTAssertEqual(unknownWidget.row, 0)
        XCTAssertEqual(unknownWidget.colSpan, 2)
        XCTAssertEqual(unknownWidget.rowSpan, 2)
        XCTAssertEqual(unknownWidget.style.material, .matte) // "carbon_fiber" -> .matte
        XCTAssertEqual(unknownWidget.haptic.profile, .mechanicalClick) // "ultrasonic_pulse" -> .mechanicalClick
        XCTAssertEqual(unknownWidget.bindings?["xyChange"]?.type, .unknown)
        XCTAssertEqual(unknownWidget.bindings?["xyChange"]?.rawType, "oscSend")

        // Round-trip unknown widget preserves wire "type": "xy_pad" without emitting a "rawType" JSON key
        let widgetData = try encoder.encode(unknownWidget)
        let widgetJson = try XCTUnwrap(try JSONSerialization.jsonObject(with: widgetData) as? [String: Any])
        XCTAssertEqual(widgetJson["type"] as? String, "xy_pad")
        XCTAssertNil(widgetJson["rawType"], "rawType must not be serialized as a separate JSON property")

        // Round-trip unknown action preserves wire "type": "oscSend" without emitting "rawType"
        let actionData = try encoder.encode(try XCTUnwrap(unknownWidget.bindings?["xyChange"]))
        let actionJson = try XCTUnwrap(try JSONSerialization.jsonObject(with: actionData) as? [String: Any])
        XCTAssertEqual(actionJson["type"] as? String, "oscSend")
        XCTAssertNil(actionJson["rawType"])

        // clientSanitized() strips bindings on ALL widgets including .unknown
        let sanitized = profile.clientSanitized()
        XCTAssertTrue(sanitized.widgets.allSatisfy { $0.bindings == nil })

        // 2. Legacy v1 handshake payloads (omitting protocolVersion, minProtocolVersion, capabilities)
        let authPairData = Data("""
        {
          "v": 1,
          "type": "auth.pair",
          "clientId": "legacy-ios-client-1",
          "deviceName": "iPhone Legacy",
          "platform": "ios",
          "pairingCode": "123456"
        }
        """.utf8)
        if case .authPair(let pairMsg) = try InboundClientMessage.decode(from: authPairData) {
            XCTAssertEqual(pairMsg.v, 1)
            XCTAssertNil(pairMsg.protocolVersion)
            XCTAssertNil(pairMsg.minProtocolVersion)
            XCTAssertNil(pairMsg.capabilities)
        } else {
            XCTFail("Expected .authPair")
        }

        let authHelloData = Data("""
        {
          "v": 1,
          "type": "auth.hello",
          "clientId": "legacy-ios-client-1",
          "deviceName": "iPhone Legacy",
          "platform": "ios",
          "deviceToken": "legacy-test-token-value-0001"
        }
        """.utf8)
        if case .authHello(let helloMsg) = try InboundClientMessage.decode(from: authHelloData) {
            XCTAssertEqual(helloMsg.v, 1)
            XCTAssertNil(helloMsg.protocolVersion)
            XCTAssertNil(helloMsg.minProtocolVersion)
            XCTAssertNil(helloMsg.capabilities)
        } else {
            XCTFail("Expected .authHello")
        }

        let legacyAuthOkData = Data("""
        {
          "v": 1,
          "type": "auth.ok",
          "hostId": "11111111-1111-4111-8111-111111111111",
          "hostName": "Studio Mac"
        }
        """.utf8)
        let legacyAuthOk = try decoder.decode(AuthOkMessage.self, from: legacyAuthOkData)
        XCTAssertNil(legacyAuthOk.protocolVersion)
        XCTAssertNil(legacyAuthOk.minProtocolVersion)
        XCTAssertNil(legacyAuthOk.capabilities)

        // 3. Unknown future top-level message (v: 2)
        let unknownMsgData = Data("""
        {
          "v": 2,
          "type": "future.telemetry_batch",
          "samples": [{"cpu": 0.42, "mem": 0.65}],
          "extraNested": {"enabled": true}
        }
        """.utf8)
        let decodedUnknown = try InboundClientMessage.decode(from: unknownMsgData)
        XCTAssertEqual(decodedUnknown, .unknown(type: "future.telemetry_batch"))
    }

    func testTolerantDecodingDefaultsClampingMalformedBindingsAndActionRouter() throws {
        let json = """
        {
          "id": "tolerant-test",
          "grid": { "columns": 0, "rows": -2, "orientation": "folded" },
          "widgets": [
            "not-an-object",
            { "type": "button" },
            { "id": "", "type": "button" },
            {
              "id": "w-clamped",
              "type": "hologram_slider",
              "col": -5,
              "row": -1,
              "colSpan": 0,
              "rowSpan": -3,
              "haptic": { "profile": "quantum_buzz", "intensity": 2.5 },
              "bindings": {
                "press": "malformed-string-entry",
                "longPress": { "type": "hotkey", "key": "a", "modifiers": ["cmd", "unknown_mod"] },
                "futureGesture": { "type": "futureAction", "extra": 123 }
              }
            }
          ]
        }
        """

        let profile = try JSONDecoder().decode(DeckProfile.self, from: Data(json.utf8))
        XCTAssertEqual(profile.schemaVersion, "1.0")
        XCTAssertEqual(profile.name, "")
        XCTAssertEqual(profile.grid.columns, 1)
        XCTAssertEqual(profile.grid.rows, 1)
        XCTAssertEqual(profile.grid.orientation, .portrait)

        XCTAssertEqual(profile.widgets.count, 1)
        let w = profile.widgets[0]
        XCTAssertEqual(w.id, "w-clamped")
        XCTAssertEqual(w.type, .unknown)
        XCTAssertEqual(w.rawType, "hologram_slider")
        XCTAssertEqual(w.col, 0)
        XCTAssertEqual(w.row, 0)
        XCTAssertEqual(w.colSpan, 1)
        XCTAssertEqual(w.rowSpan, 1)
        XCTAssertEqual(w.style.label, "")
        XCTAssertEqual(w.style.accentColor, "#F59E0B")
        XCTAssertEqual(w.style.material, .matte)
        XCTAssertEqual(w.haptic.profile, .mechanicalClick)
        XCTAssertEqual(w.haptic.intensity, 1.0)
        XCTAssertNil(w.bindings?["press"])
        XCTAssertEqual(w.bindings?["longPress"]?.type, .hotkey)
        XCTAssertEqual(w.bindings?["longPress"]?.modifiers, [.cmd])
        XCTAssertEqual(w.bindings?["futureGesture"]?.type, .unknown)
        XCTAssertEqual(w.bindings?["futureGesture"]?.rawType, "futureAction")

        // AuthErrorMessage unknown code round-trip without extra "rawCode" key
        let errJson = """
        {"v": 2, "type": "auth.error", "code": "rate_limited", "message": "Slow down"}
        """
        let errMsg = try JSONDecoder().decode(AuthErrorMessage.self, from: Data(errJson.utf8))
        XCTAssertEqual(errMsg.code, .unknown)
        XCTAssertEqual(errMsg.rawCode, "rate_limited")
        let reencodedErr = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: try JSONEncoder().encode(errMsg)) as? [String: Any]
        )
        XCTAssertEqual(reencodedErr["code"] as? String, "rate_limited")
        XCTAssertNil(reencodedErr["rawCode"])

        // ActionRouter safely returns empty result on unknown widget, unknown event, or unknown action
        let router = ActionRouter()
        let emptyRes = router.handle(
            event: ControlEventMessage(widgetId: "w-clamped", event: .press),
            in: profile,
            clientId: "c1"
        )
        XCTAssertEqual(emptyRes, ActionExecutionResult())

        let unknownEventJson = """
        {"v": 1, "type": "control.event", "widgetId": "w-clamped", "event": "pinch_zoom"}
        """
        let decodedEvent = try JSONDecoder().decode(ControlEventMessage.self, from: Data(unknownEventJson.utf8))
        XCTAssertEqual(decodedEvent.event, .unknown)
        XCTAssertEqual(router.handle(event: decodedEvent, in: profile, clientId: "c1"), ActionExecutionResult())

        // Tolerant WidgetConfig.stepCount clamping, StatePatchMessage, HapticPreviewMessage, ProfileActivateMessage lossy decoding
        let badConfig = try JSONDecoder().decode(WidgetConfig.self, from: Data("{\"stepCount\": 0, \"detentsPerRevolution\": 1}".utf8))
        XCTAssertEqual(badConfig.stepCount, 2)
        XCTAssertEqual(badConfig.detentsPerRevolution, 6)

        let patchJson = """
        {"updates": {"ok": {"active": true}, "bad": "not-an-object"}}
        """
        let decodedPatch = try JSONDecoder().decode(StatePatchMessage.self, from: Data(patchJson.utf8))
        XCTAssertEqual(decodedPatch.v, 1)
        XCTAssertEqual(decodedPatch.updates.count, 1)
        XCTAssertEqual(decodedPatch.updates["ok"]?.active, true)

        let hapticJson = """
        {"profile": "future_buzz", "intensity": 3.5}
        """
        let decodedHaptic = try JSONDecoder().decode(HapticPreviewMessage.self, from: Data(hapticJson.utf8))
        XCTAssertEqual(decodedHaptic.v, 1)
        XCTAssertEqual(decodedHaptic.profile, .mechanicalClick)
        XCTAssertEqual(decodedHaptic.intensity, 1.0)

        let activateLossyJson = """
        {
          "reason": "future_reason",
          "availableProfiles": [{"id": "p1", "name": "One"}, {"id": "", "name": "Empty"}, "bad-item"],
          "profile": {"id": "p1", "name": "One"},
          "initialState": {"ok": {"muted": true}, "bad": 42}
        }
        """
        let decodedActivate = try JSONDecoder().decode(ProfileActivateMessage.self, from: Data(activateLossyJson.utf8))
        XCTAssertEqual(decodedActivate.reason, .unknown)
        XCTAssertEqual(decodedActivate.availableProfiles?.map(\.id), ["p1"])
        XCTAssertEqual(decodedActivate.initialState?["ok"]?.muted, true)
        XCTAssertNil(decodedActivate.initialState?["bad"])
    }

    func testPairingManagerLossyPersistenceSkipsMalformedDeviceEntry() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-lossy-pair-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let json = """
        [
          {"clientId": "good-1", "deviceName": "iPhone", "platform": "future_os", "deviceToken": "tok-1"},
          {"clientId": "", "deviceToken": "bad-empty-id"},
          "not-an-object"
        ]
        """
        try Data(json.utf8).write(to: tempDir.appendingPathComponent("paired-devices.json"))

        let manager = PairingManager(storageDirectory: tempDir)
        let devices = await manager.listDevices()
        XCTAssertEqual(devices.count, 1)
        XCTAssertEqual(devices.first?.clientId, "good-1")
        XCTAssertEqual(devices.first?.platform, .other)
    }

    // MARK: - 2. Bonjour TXT 255-Byte Cap & Pairing URI Parameters

    func testBonjourTXTCapTruncatesAtCommaBoundaryAndPairingURIIncludesOptionalParams() {
        let longCaps = (1...30).map { "capability_token_number_\($0)" }
        let capped = WebSocketServer.cappedBonjourCapabilitiesValue(longCaps)
        XCTAssertLessThanOrEqual(capped.utf8.count, 255)
        XCTAssertFalse(capped.isEmpty)
        XCTAssertFalse(capped.hasSuffix(","))

        let tokens = capped.split(separator: ",").map(String.init)
        XCTAssertEqual(tokens, Array(longCaps.prefix(tokens.count)))

        let hostId = UUID()
        let uri = PairingManager.makePairingURI(
            hostId: hostId,
            bonjourName: "Studio Mac",
            hintHost: "192.168.1.10",
            port: 9443,
            fingerprintHex: String(repeating: "a", count: 64),
            pairingCode: "CODE12",
            protocolVersion: 2,
            minProtocolVersion: 1,
            capabilities: ["profile_sync", "tolerant_grid"]
        )
        let comps = URLComponents(string: uri)
        let query = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["pv"], "2")
        XCTAssertEqual(query["minv"], "1")
        XCTAssertEqual(query["caps"], "profile_sync,tolerant_grid")
    }

    // MARK: - 3. Legacy v1 Handshake & Profile Sanitization over Live wss://

    @MainActor
    func testLegacyV1ClientHandshakeProfileActivateAndControlEventWithCoordinator() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-legacy-v1-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let coordinator = try MacroDeckCoordinator(
            environment: .debug,
            storageDirectory: tempDir,
            fixturesDirectory: mainFixturesDir(),
            hostName: "LegacyCompatMac"
        )
        await coordinator.start(port: 0)
        defer { Task { await coordinator.stop() } }
        XCTAssertTrue(coordinator.isServerRunning)

        let payload = await coordinator.generatePairingPayload()
        let sessionDelegate = CompatPinnedDelegate(expectedFingerprintHex: coordinator.tlsIdentity.fingerprintHex)
        let session = URLSession(configuration: .ephemeral, delegate: sessionDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let url = URL(string: "wss://127.0.0.1:\(coordinator.listeningPort)")!
        let ws1 = session.webSocketTask(with: url)
        ws1.resume()

        // Send legacy v:1 auth.pair omitting protocolVersion, minProtocolVersion, capabilities
        let legacyPairJson = """
        {
          "v": 1,
          "type": "auth.pair",
          "clientId": "legacy-iphone-1",
          "deviceName": "iPhone 12",
          "platform": "ios",
          "pairingCode": "\(payload.code.code)"
        }
        """
        try await ws1.send(.string(legacyPairJson))

        let pairedRaw = try await Self.receiveText(ws1)
        let pairedObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(pairedRaw.utf8)) as? [String: Any])
        XCTAssertEqual(pairedObj["type"] as? String, "auth.paired")
        XCTAssertEqual(pairedObj["v"] as? Int, 1)
        XCTAssertEqual(pairedObj["protocolVersion"] as? Int, 1)
        XCTAssertEqual(pairedObj["minProtocolVersion"] as? Int, 1)
        XCTAssertEqual(pairedObj["capabilities"] as? [String], MacroDeckProtocol.v1BaselineCapabilities.sorted())
        let deviceToken = try XCTUnwrap(pairedObj["deviceToken"] as? String)

        // Receive profile.activate and assert ZERO host bindings exist in raw JSON
        let activateRaw = try await Self.receiveText(ws1)
        let activateObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(activateRaw.utf8)) as? [String: Any])
        XCTAssertEqual(activateObj["type"] as? String, "profile.activate")
        XCTAssertEqual(activateObj["v"] as? Int, 1)
        let profileObj = try XCTUnwrap(activateObj["profile"] as? [String: Any])
        let widgets = try XCTUnwrap(profileObj["widgets"] as? [[String: Any]])
        XCTAssertFalse(widgets.isEmpty)
        for widget in widgets {
            XCTAssertNil(widget["bindings"], "Host action bindings must NEVER be sent to mobile clients")
        }

        // Send haptic preview -> legacy client has haptic_preview in v1BaselineCapabilities
        coordinator.sendHapticPreview(profile: .heavyDetent, intensity: 0.75)
        let hapticRaw = try await Self.receiveText(ws1)
        let hapticObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(hapticRaw.utf8)) as? [String: Any])
        XCTAssertEqual(hapticObj["type"] as? String, "haptic.preview")
        XCTAssertEqual(hapticObj["profile"] as? String, "heavy_detent")

        // Send legacy control.event on btn-mod-shift -> receives state.patch
        let shiftPress = """
        {"v": 1, "type": "control.event", "widgetId": "btn-mod-shift", "event": "press", "ts": 1700000000}
        """
        try await ws1.send(.string(shiftPress))
        let patchRaw = try await Self.receiveText(ws1)
        let patchObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(patchRaw.utf8)) as? [String: Any])
        XCTAssertEqual(patchObj["type"] as? String, "state.patch")

        ws1.cancel(with: .normalClosure, reason: nil)
        try await Task.sleep(nanoseconds: 150_000_000)

        // Reconnect with legacy v:1 auth.hello omitting protocolVersion/minProtocolVersion/capabilities
        let ws2 = session.webSocketTask(with: url)
        ws2.resume()
        let legacyHelloJson = """
        {
          "v": 1,
          "type": "auth.hello",
          "clientId": "legacy-iphone-1",
          "deviceName": "iPhone 12",
          "platform": "ios",
          "deviceToken": "\(deviceToken)"
        }
        """
        try await ws2.send(.string(legacyHelloJson))
        let okRaw = try await Self.receiveText(ws2)
        let okObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(okRaw.utf8)) as? [String: Any])
        XCTAssertEqual(okObj["type"] as? String, "auth.ok")
        XCTAssertEqual(okObj["v"] as? Int, 1)
        XCTAssertEqual(okObj["capabilities"] as? [String], MacroDeckProtocol.v1BaselineCapabilities.sorted())

        let reconnectActivateRaw = try await Self.receiveText(ws2)
        let reconnectActivateObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(reconnectActivateRaw.utf8)) as? [String: Any])
        XCTAssertEqual(reconnectActivateObj["type"] as? String, "profile.activate")
        ws2.cancel(with: .normalClosure, reason: nil)
    }

    // MARK: - 4. Version Negotiation, Non-Overlapping Mismatch (Code Preserved), & Unknown Frames

    func testVersionNegotiationOverlapMismatchPreservesPairingCodeAndUnknownMessageResilience() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-neg-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tlsIdentity = try TLSIdentityManager.loadOrCreate(in: tempDir, hostName: "NegHost")
        let pairing = PairingManager(storageDirectory: tempDir)
        let server = WebSocketServer(
            hostName: "NegHost",
            tlsIdentity: tlsIdentity,
            pairingManager: pairing,
            protocolVersion: 2,
            minProtocolVersion: 1,
            supportedCapabilities: ["profile_sync", "live_feedback", "tolerant_grid", "future_telemetry"]
        )

        let port = try await server.start(port: 0, advertiseBonjour: false)
        defer { Task { await server.stop() } }

        let activeCode = await pairing.generatePairingCode(ttlSeconds: 120)
        let sessionDelegate = CompatPinnedDelegate(expectedFingerprintHex: tlsIdentity.fingerprintHex)
        let session = URLSession(configuration: .ephemeral, delegate: sessionDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "wss://127.0.0.1:\(port)")!

        // 1. Client min > host max -> protocol_error, closes cleanly, does NOT consume pairingCode
        let badWs = session.webSocketTask(with: url)
        badWs.resume()
        let tooNewPair = """
        {
          "v": 2,
          "type": "auth.pair",
          "clientId": "future-client",
          "deviceName": "FuturePad",
          "platform": "ios",
          "pairingCode": "\(activeCode.code)",
          "protocolVersion": 4,
          "minProtocolVersion": 3,
          "capabilities": ["profile_sync"]
        }
        """
        try await badWs.send(.string(tooNewPair))
        let errRaw = try await Self.receiveText(badWs)
        let errMsg = try JSONDecoder().decode(AuthErrorMessage.self, from: Data(errRaw.utf8))
        XCTAssertEqual(errMsg.code, .protocolError)

        let stillActive = await pairing.currentPairingCode()
        XCTAssertEqual(stillActive?.code, activeCode.code, "Version mismatch must NOT consume the single-use pairing code")
        badWs.cancel(with: .normalClosure, reason: nil)

        // 2. Invalid bounds (min < 1) -> protocol_error, does NOT consume pairingCode
        let invalidBoundsWs = session.webSocketTask(with: url)
        invalidBoundsWs.resume()
        let invalidBoundsPair = """
        {
          "v": 1,
          "type": "auth.pair",
          "clientId": "bad-bounds",
          "deviceName": "Bad",
          "platform": "ios",
          "pairingCode": "\(activeCode.code)",
          "protocolVersion": 2,
          "minProtocolVersion": 0
        }
        """
        try await invalidBoundsWs.send(.string(invalidBoundsPair))
        let errBoundsRaw = try await Self.receiveText(invalidBoundsWs)
        let errBoundsMsg = try JSONDecoder().decode(AuthErrorMessage.self, from: Data(errBoundsRaw.utf8))
        XCTAssertEqual(errBoundsMsg.code, .protocolError)
        let stillActive2 = await pairing.currentPairingCode()
        XCTAssertEqual(stillActive2?.code, activeCode.code)
        invalidBoundsWs.cancel(with: .normalClosure, reason: nil)

        // 3. Compatible overlap (client [1, 3] vs host [1, 2]) negotiates version 2 + intersection
        let okWs = session.webSocketTask(with: url)
        okWs.resume()
        let compatPair = """
        {
          "v": 2,
          "type": "auth.pair",
          "clientId": "modern-client",
          "deviceName": "iPhone Pro",
          "platform": "ios",
          "pairingCode": "\(activeCode.code)",
          "protocolVersion": 3,
          "minProtocolVersion": 1,
          "capabilities": ["profile_sync", "live_feedback", "tolerant_grid", "client_only_cap"]
        }
        """
        try await okWs.send(.string(compatPair))
        let pairedRaw = try await Self.receiveText(okWs)
        let pairedMsg = try JSONDecoder().decode(AuthPairedMessage.self, from: Data(pairedRaw.utf8))
        XCTAssertEqual(pairedMsg.v, 2)
        XCTAssertEqual(pairedMsg.protocolVersion, 2)
        XCTAssertEqual(pairedMsg.minProtocolVersion, 1)
        XCTAssertEqual(pairedMsg.capabilities, ["live_feedback", "profile_sync", "tolerant_grid"])

        // 4. Send unknown top-level message (v: 2) over live wss:// -> ignored, NO error, socket stays open
        let unknownFrame = """
        {"v": 2, "type": "future.telemetry_batch", "samples": [{"cpu": 0.42}], "extraNested": {"enabled": true}}
        """
        try await okWs.send(.string(unknownFrame))
        try await okWs.send(.string("{\"v\": 2, \"type\": \"ping\", \"ts\": 12345}"))
        let pongRaw = try await Self.receiveText(okWs)
        let pongObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(pongRaw.utf8)) as? [String: Any])
        XCTAssertEqual(pongObj["type"] as? String, "pong")
        XCTAssertEqual(pongObj["v"] as? Int, 2)
        XCTAssertEqual(pongObj["ts"] as? Int, 12345)

        // 5. Known message with out-of-range v post-auth -> emits auth.error(protocol_error) without dropping socket
        try await okWs.send(.string("{\"v\": 99, \"type\": \"ping\", \"ts\": 999}"))
        let postAuthErrRaw = try await Self.receiveText(okWs)
        let postAuthErr = try JSONDecoder().decode(AuthErrorMessage.self, from: Data(postAuthErrRaw.utf8))
        XCTAssertEqual(postAuthErr.code, .protocolError)

        // Socket still responds to valid ping afterwards
        try await okWs.send(.string("{\"v\": 2, \"type\": \"ping\", \"ts\": 67890}"))
        let pongAfterErrRaw = try await Self.receiveText(okWs)
        let pongAfterErrObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(pongAfterErrRaw.utf8)) as? [String: Any])
        XCTAssertEqual(pongAfterErrObj["type"] as? String, "pong")
        XCTAssertEqual(pongAfterErrObj["ts"] as? Int, 67890)

        okWs.cancel(with: .normalClosure, reason: nil)
    }

    func testHostMinGreaterThanClientMaxRejectsWithProtocolError() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-minv-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tlsIdentity = try TLSIdentityManager.loadOrCreate(in: tempDir, hostName: "V2OnlyHost")
        let pairing = PairingManager(storageDirectory: tempDir)
        let server = WebSocketServer(
            hostName: "V2OnlyHost",
            tlsIdentity: tlsIdentity,
            pairingManager: pairing,
            protocolVersion: 3,
            minProtocolVersion: 2,
            supportedCapabilities: ["profile_sync", "tolerant_grid"]
        )

        let port = try await server.start(port: 0, advertiseBonjour: false)
        defer { Task { await server.stop() } }

        let activeCode = await pairing.generatePairingCode(ttlSeconds: 120)
        let sessionDelegate = CompatPinnedDelegate(expectedFingerprintHex: tlsIdentity.fingerprintHex)
        let session = URLSession(configuration: .ephemeral, delegate: sessionDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let ws = session.webSocketTask(with: URL(string: "wss://127.0.0.1:\(port)")!)
        ws.resume()

        // Legacy v1 client against host minProtocolVersion=2
        let legacyPair = """
        {"v": 1, "type": "auth.pair", "clientId": "old-c1", "deviceName": "OldPhone", "platform": "ios", "pairingCode": "\(activeCode.code)"}
        """
        try await ws.send(.string(legacyPair))
        let errRaw = try await Self.receiveText(ws)
        let errMsg = try JSONDecoder().decode(AuthErrorMessage.self, from: Data(errRaw.utf8))
        XCTAssertEqual(errMsg.code, .protocolError)
        let stillActive = await pairing.currentPairingCode()
        XCTAssertEqual(stillActive?.code, activeCode.code)
        ws.cancel(with: .normalClosure, reason: nil)
    }

    func testPreAuthVersionZeroRejectsWithProtocolErrorAndClosesImmediately() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-v0-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tlsIdentity = try TLSIdentityManager.loadOrCreate(in: tempDir, hostName: "V0RejectHost")
        let pairing = PairingManager(storageDirectory: tempDir)
        let server = WebSocketServer(
            hostName: "V0RejectHost",
            tlsIdentity: tlsIdentity,
            pairingManager: pairing,
            authTimeoutSeconds: 5.0,
            protocolVersion: 2,
            minProtocolVersion: 1
        )

        let port = try await server.start(port: 0, advertiseBonjour: false)
        defer { Task { await server.stop() } }

        let activeCode = await pairing.generatePairingCode(ttlSeconds: 120)
        let sessionDelegate = CompatPinnedDelegate(expectedFingerprintHex: tlsIdentity.fingerprintHex)
        let session = URLSession(configuration: .ephemeral, delegate: sessionDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let ws = session.webSocketTask(with: URL(string: "wss://127.0.0.1:\(port)")!)
        ws.resume()

        let startTime = Date()
        let v0Pair = """
        {"v": 0, "type": "auth.pair", "clientId": "v0-client", "deviceName": "OldPhone", "platform": "ios", "pairingCode": "\(activeCode.code)"}
        """
        try await ws.send(.string(v0Pair))

        let errRaw = try await Self.receiveText(ws)
        let errMsg = try JSONDecoder().decode(AuthErrorMessage.self, from: Data(errRaw.utf8))
        XCTAssertEqual(errMsg.code, .protocolError)
        XCTAssertEqual(errMsg.v, 2)

        // Next receive MUST fail promptly because server closes the socket immediately (well under 5s authTimeoutSeconds)
        do {
            _ = try await ws.receive()
            XCTFail("Expected WebSocket to close immediately after pre-auth protocol_error")
        } catch {
            let elapsed = Date().timeIntervalSince(startTime)
            XCTAssertLessThan(elapsed, 2.0, "Server must close pre-auth v=0 connection immediately instead of waiting for 5s auth timeout")
        }

        let stillActive = await pairing.currentPairingCode()
        XCTAssertEqual(stillActive?.code, activeCode.code)
        ws.cancel(with: .normalClosure, reason: nil)
    }

    // MARK: - 5. Per-Session Capability Gating in MacroDeckCoordinator

    @MainActor
    func testCoordinatorCapabilityGatingBetweenFullAndMinimalClients() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-caps-gate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let coordinator = try MacroDeckCoordinator(
            environment: .debug,
            storageDirectory: tempDir,
            fixturesDirectory: mainFixturesDir(),
            hostName: "CapGateHost"
        )
        await coordinator.start(port: 0)
        defer { Task { await coordinator.stop() } }

        let sessionDelegate = CompatPinnedDelegate(expectedFingerprintHex: coordinator.tlsIdentity.fingerprintHex)
        let session = URLSession(configuration: .ephemeral, delegate: sessionDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "wss://127.0.0.1:\(coordinator.listeningPort)")!

        // Pair Full Client (legacy v1 -> gets all v1BaselineCapabilities including live_feedback, haptic_preview, context_switch)
        let codeA = await coordinator.pairingManager.generatePairingCode(ttlSeconds: 60)
        let wsFull = session.webSocketTask(with: url)
        wsFull.resume()
        try await wsFull.send(.string("""
        {"v": 1, "type": "auth.pair", "clientId": "full-client", "deviceName": "FullPhone", "platform": "ios", "pairingCode": "\(codeA.code)"}
        """))
        _ = try await Self.receiveText(wsFull) // auth.paired
        let fullActivateRaw = try await Self.receiveText(wsFull) // profile.activate
        let fullActivateObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(fullActivateRaw.utf8)) as? [String: Any])
        XCTAssertNotNil(fullActivateObj["initialState"], "Client with live_feedback must receive initialState")

        // Pair Minimal Client (only profile_sync -> NO live_feedback, NO haptic_preview, NO context_switch)
        let codeB = await coordinator.pairingManager.generatePairingCode(ttlSeconds: 60)
        let wsMin = session.webSocketTask(with: url)
        wsMin.resume()
        try await wsMin.send(.string("""
        {"v": 1, "type": "auth.pair", "clientId": "min-client", "deviceName": "MinPhone", "platform": "ios", "pairingCode": "\(codeB.code)", "protocolVersion": 1, "minProtocolVersion": 1, "capabilities": ["profile_sync"]}
        """))
        _ = try await Self.receiveText(wsMin) // auth.paired
        let minActivateRaw = try await Self.receiveText(wsMin) // profile.activate
        let minActivateObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(minActivateRaw.utf8)) as? [String: Any])
        XCTAssertNil(minActivateObj["initialState"], "Client without live_feedback must NOT receive initialState")
        XCTAssertNil(minActivateObj["activeApp"], "Client without context_switch must NOT receive activeApp")

        // Send haptic preview -> ONLY wsFull receives haptic.preview; wsMin does NOT
        coordinator.sendHapticPreview(profile: .softTap, intensity: 0.5)
        let fullHaptic = try await Self.receiveText(wsFull)
        let fullHapticObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(fullHaptic.utf8)) as? [String: Any])
        XCTAssertEqual(fullHapticObj["type"] as? String, "haptic.preview")

        // Send control.event -> ONLY wsFull receives state.patch; wsMin does NOT
        try await wsFull.send(.string("""
        {"v": 1, "type": "control.event", "widgetId": "btn-mod-shift", "event": "press", "ts": 1700000001}
        """))
        let fullPatch = try await Self.receiveText(wsFull)
        let fullPatchObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(fullPatch.utf8)) as? [String: Any])
        XCTAssertEqual(fullPatchObj["type"] as? String, "state.patch")

        // Verify wsMin received neither haptic.preview nor state.patch by sending ping and expecting pong directly
        try await wsMin.send(.string("{\"v\": 1, \"type\": \"ping\", \"ts\": 777}"))
        let minNextRaw = try await Self.receiveText(wsMin)
        let minNextObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(minNextRaw.utf8)) as? [String: Any])
        XCTAssertEqual(minNextObj["type"] as? String, "pong", "Minimal client should not receive gated haptic.preview or state.patch")

        wsFull.cancel(with: .normalClosure, reason: nil)
        wsMin.cancel(with: .normalClosure, reason: nil)
    }

    @MainActor
    func testCoordinatorTolerantGridGatingFiltersUnknownWidgetsForLegacyClients() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-tgrid-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let profilesDir = tempDir.appendingPathComponent("profiles", isDirectory: true)
        try FileManager.default.createDirectory(at: profilesDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: compatFixturesDir().appendingPathComponent("future-unknown-widget-profile.json"),
            to: profilesDir.appendingPathComponent("future-unknown-widget-profile.json")
        )

        let coordinator = try MacroDeckCoordinator(
            environment: .debug,
            storageDirectory: tempDir,
            fixturesDirectory: mainFixturesDir(),
            hostName: "TolerantGridHost"
        )
        await coordinator.start(port: 0)
        defer { Task { await coordinator.stop() } }

        let sessionDelegate = CompatPinnedDelegate(expectedFingerprintHex: coordinator.tlsIdentity.fingerprintHex)
        let session = URLSession(configuration: .ephemeral, delegate: sessionDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "wss://127.0.0.1:\(coordinator.listeningPort)")!

        // Legacy v1 client (no tolerant_grid) -> unknown widget filtered out
        let codeLegacy = await coordinator.pairingManager.generatePairingCode(ttlSeconds: 60)
        let wsLegacy = session.webSocketTask(with: url)
        wsLegacy.resume()
        try await wsLegacy.send(.string("""
        {"v": 1, "type": "auth.pair", "clientId": "legacy-no-tgrid", "deviceName": "OldPhone", "platform": "ios", "pairingCode": "\(codeLegacy.code)"}
        """))
        _ = try await Self.receiveText(wsLegacy) // auth.paired
        let legacyActivateRaw = try await Self.receiveText(wsLegacy)
        let legacyActivate = try JSONDecoder().decode(ProfileActivateMessage.self, from: Data(legacyActivateRaw.utf8))
        XCTAssertTrue(legacyActivate.profile.widgets.allSatisfy { $0.type != .unknown })
        XCTAssertEqual(legacyActivate.profile.widgets.count, 2)

        // Modern client with tolerant_grid -> unknown widget preserved
        let codeModern = await coordinator.pairingManager.generatePairingCode(ttlSeconds: 60)
        let wsModern = session.webSocketTask(with: url)
        wsModern.resume()
        try await wsModern.send(.string("""
        {"v": 1, "type": "auth.pair", "clientId": "modern-tgrid", "deviceName": "NewPhone", "platform": "ios", "pairingCode": "\(codeModern.code)", "protocolVersion": 1, "minProtocolVersion": 1, "capabilities": ["profile_sync", "tolerant_grid"]}
        """))
        _ = try await Self.receiveText(wsModern) // auth.paired
        let modernActivateRaw = try await Self.receiveText(wsModern)
        let modernActivate = try JSONDecoder().decode(ProfileActivateMessage.self, from: Data(modernActivateRaw.utf8))
        XCTAssertEqual(modernActivate.profile.widgets.count, 3)
        XCTAssertTrue(modernActivate.profile.widgets.contains { $0.type == .unknown && $0.rawType == "xy_pad" })

        wsLegacy.cancel(with: .normalClosure, reason: nil)
        wsModern.cancel(with: .normalClosure, reason: nil)
    }

    @MainActor
    func testUnknownClientMessagesExtraFieldsAndUnknownControlEventsWithCoordinator() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-edge-events-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let profilesDir = tempDir.appendingPathComponent("profiles", isDirectory: true)
        try FileManager.default.createDirectory(at: profilesDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: mainFixturesDir().appendingPathComponent("default-desktop.json"),
            to: profilesDir.appendingPathComponent("default-desktop.json")
        )
        try FileManager.default.copyItem(
            at: compatFixturesDir().appendingPathComponent("future-unknown-widget-profile.json"),
            to: profilesDir.appendingPathComponent("future-unknown-widget-profile.json")
        )

        let coordinator = try MacroDeckCoordinator(
            environment: .debug,
            storageDirectory: tempDir,
            fixturesDirectory: mainFixturesDir(),
            hostName: "EdgeAuditHost"
        )
        await coordinator.start(port: 0)
        defer { Task { await coordinator.stop() } }

        let sessionDelegate = CompatPinnedDelegate(expectedFingerprintHex: coordinator.tlsIdentity.fingerprintHex)
        let session = URLSession(configuration: .ephemeral, delegate: sessionDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "wss://127.0.0.1:\(coordinator.listeningPort)")!

        // Pair first to obtain a valid deviceToken
        let pairCode = await coordinator.pairingManager.generatePairingCode(ttlSeconds: 60)
        let wsPair = session.webSocketTask(with: url)
        wsPair.resume()
        try await wsPair.send(.string("""
        {"v": 1, "type": "auth.pair", "clientId": "edge-client-1", "deviceName": "FuturePhone", "platform": "ios", "pairingCode": "\(pairCode.code)", "protocolVersion": 2, "minProtocolVersion": 1, "capabilities": ["profile_sync", "live_feedback", "tolerant_grid"]}
        """))
        let pairedRaw = try await Self.receiveText(wsPair)
        let pairedMsg = try JSONDecoder().decode(AuthPairedMessage.self, from: Data(pairedRaw.utf8))
        _ = try await Self.receiveText(wsPair) // initial profile.activate
        wsPair.cancel(with: .normalClosure, reason: nil)
        try await Task.sleep(nanoseconds: 100_000_000)

        // Reconnect with auth.hello containing extra future fields
        let ws = session.webSocketTask(with: url)
        ws.resume()
        try await ws.send(.string("""
        {
          "v": 1,
          "type": "auth.hello",
          "clientId": "edge-client-1",
          "deviceName": "FuturePhone",
          "platform": "ios",
          "deviceToken": "\(pairedMsg.deviceToken)",
          "appVersion": "2.5.0",
          "hardware": {"model": "iPhone18,1"}
        }
        """))
        let okRaw = try await Self.receiveText(ws)
        let okMsg = try JSONDecoder().decode(AuthOkMessage.self, from: Data(okRaw.utf8))
        XCTAssertEqual(okMsg.v, 1)
        _ = try await Self.receiveText(ws) // initial profile.activate

        // 1. Send unknown top-level client message (v: 2) -> ignored, no protocol_error, socket remains open
        try await ws.send(.string("""
        {"v": 2, "type": "future.client_telemetry", "fps": 120, "nested": {"ok": true}}
        """))

        // 2. Send profile.select with extra future fields targeting default-desktop -> activates cleanly
        try await ws.send(.string("""
        {"v": 1, "type": "profile.select", "profileId": "default-desktop", "pin": false, "transition": "slide"}
        """))
        let selectActivateRaw = try await Self.receiveText(ws)
        let selectActivate = try JSONDecoder().decode(ProfileActivateMessage.self, from: Data(selectActivateRaw.utf8))
        XCTAssertEqual(selectActivate.profile.id, "default-desktop")

        // 3. Hold modifier on btn-mod-shift, then send unrecognized control.event gestures & missing/unknown widget IDs
        try await ws.send(.string("""
        {"v": 1, "type": "control.event", "widgetId": "btn-mod-shift", "event": "press", "ts": 1700000010, "extraPressure": 0.9}
        """))
        let modPatchRaw = try await Self.receiveText(ws)
        let modPatch = try JSONDecoder().decode(StatePatchMessage.self, from: Data(modPatchRaw.utf8))
        XCTAssertEqual(modPatch.updates["btn-mod-shift"]?.active, true)
        XCTAssertFalse(coordinator.actionRouter.hotkeyExecutor.heldKeyCodes(for: "edge-client-1").isEmpty)

        // Unknown gesture on active widget, unknown widget ID, and missing widget ID -> all safe no-ops
        try await ws.send(.string("""
        {"v": 1, "type": "control.event", "widgetId": "btn-mod-shift", "event": "double_tap", "ts": 1700000011, "gestureMeta": {"taps": 2}}
        """))
        try await ws.send(.string("""
        {"v": 1, "type": "control.event", "widgetId": "missing-widget-99", "event": "press", "ts": 1700000012}
        """))
        try await ws.send(.string("""
        {"v": 1, "type": "control.event", "widgetId": "unknown-xy-pad", "event": "future_pinch", "ts": 1700000013}
        """))

        // Verify socket stays healthy & receives pong (NO auth.error / protocol_error emitted)
        try await ws.send(.string("{\"v\": 1, \"type\": \"ping\", \"ts\": 424242}"))
        let pongRaw = try await Self.receiveText(ws)
        let pongObj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(pongRaw.utf8)) as? [String: Any])
        XCTAssertEqual(pongObj["type"] as? String, "pong")
        XCTAssertEqual(pongObj["ts"] as? Int, 424242)

        // Disconnect and confirm all held modifier keys for this client are released cleanly
        ws.cancel(with: .normalClosure, reason: nil)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertTrue(
            coordinator.actionRouter.hotkeyExecutor.heldKeyCodes(for: "edge-client-1").isEmpty,
            "Held modifier keys must be released on disconnect after unknown events"
        )
    }

    // MARK: - Helpers

    private nonisolated static func receiveText(_ task: URLSessionWebSocketTask) async throws -> String {
        let msg = try await task.receive()
        guard case .string(let text) = msg else {
            XCTFail("Expected text WebSocket frame")
            return ""
        }
        return text
    }
}

private final class CompatPinnedDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    let expectedFingerprintHex: String

    init(expectedFingerprintHex: String) {
        self.expectedFingerprintHex = expectedFingerprintHex.lowercased()
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        let der = SecCertificateCopyData(leaf) as Data
        let actual = X509CertificateBuilder.sha256FingerprintHex(of: der)
        if actual == expectedFingerprintHex {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
