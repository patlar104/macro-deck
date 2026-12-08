import Crypto
import Foundation
import MacroDeckCore
import Security
import SwiftASN1
import XCTest
import X509

final class MacroDeckCoreTests: XCTestCase {

    // MARK: - 1. Shared Protocol Fixtures & Client Sanitization

    func testSharedFixturesRoundTripAndSanitization() throws {
        let fixturesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // MacroDeckCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // apps
            .deletingLastPathComponent() // macro-deck
            .appendingPathComponent("protocol/fixtures", isDirectory: true)

        let expectedFiles = ["default-desktop.json", "media-control.json", "media-watcher.json", "xcode-dev.json"]
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        for file in expectedFiles {
            let url = fixturesDir.appendingPathComponent(file)
            let data = try Data(contentsOf: url)
            let profile = try decoder.decode(DeckProfile.self, from: data)
            XCTAssertEqual(profile.schemaVersion, "1.0")
            XCTAssertFalse(profile.widgets.isEmpty, "\(file) should define widgets")

            // Round-trip encode/decode
            let reencoded = try encoder.encode(profile)
            let decodedAgain = try decoder.decode(DeckProfile.self, from: reencoded)
            XCTAssertEqual(profile, decodedAgain)

            // Verify clientSanitized strips all server-side action bindings
            let sanitized = profile.clientSanitized()
            XCTAssertTrue(sanitized.widgets.allSatisfy { $0.bindings == nil }, "\(file) bindings must be stripped for clients")
        }
    }

    // MARK: - 2. TLS Identity Manager (Self-Signed Cert + Zero Keychain Prompts)

    func testTLSIdentityPersistsFingerprintAcrossReloads() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-tls-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let first = try TLSIdentityManager.loadOrCreate(in: tempDir, hostName: "TestMac")
        XCTAssertEqual(first.fingerprintHex.count, 64)
        let nwId1 = try first.makeNWIdentity()
        XCTAssertNotNil(nwId1)

        // Reload from same directory -> identical hostId & fingerprint
        let second = try TLSIdentityManager.loadOrCreate(in: tempDir, hostName: "TestMac")
        XCTAssertEqual(first.hostId, second.hostId)
        XCTAssertEqual(first.fingerprintHex, second.fingerprintHex)
        XCTAssertEqual(first.certificateDER, second.certificateDER)
        let nwId2 = try second.makeNWIdentity()
        XCTAssertNotNil(nwId2)
    }

    // MARK: - 3. Pairing Manager

    func testPairingCodeExchangeExpiryAndRevocation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-pair-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clock = MutableClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let manager = PairingManager(storageDirectory: tempDir, nowProvider: { clock.now })

        let code = await manager.generatePairingCode(ttlSeconds: 60)

        // Wrong code rejected
        let bad = await manager.exchangePairingCode(
            AuthPairMessage(clientId: "c1", deviceName: "iPhone", platform: .ios, pairingCode: "wrong-code")
        )
        if case .error(let errCode, _) = bad {
            XCTAssertEqual(errCode, .invalidCode)
        } else {
            XCTFail("Expected invalidCode error")
        }

        // Valid code succeeds and returns token
        let ok = await manager.exchangePairingCode(
            AuthPairMessage(clientId: "c1", deviceName: "iPhone", platform: .ios, pairingCode: code.code)
        )
        guard case .paired(let device) = ok else {
            return XCTFail("Expected successful pairing")
        }
        XCTAssertFalse(device.deviceToken.isEmpty)

        // Single-use: reusing the same code fails
        let reuse = await manager.exchangePairingCode(
            AuthPairMessage(clientId: "c2", deviceName: "iPad", platform: .ios, pairingCode: code.code)
        )
        if case .error(let errCode, _) = reuse {
            XCTAssertEqual(errCode, .invalidCode)
        } else {
            XCTFail("Expected single-use code rejection")
        }

        // Returning hello authenticates
        let authed = await manager.authenticate(
            AuthHelloMessage(clientId: "c1", deviceName: "iPhone", platform: .ios, deviceToken: device.deviceToken)
        )
        XCTAssertEqual(authed?.clientId, "c1")

        // Expiry check
        let code2 = await manager.generatePairingCode(ttlSeconds: 30)
        clock.advance(by: 31)
        let expired = await manager.exchangePairingCode(
            AuthPairMessage(clientId: "c2", deviceName: "Pixel", platform: .android, pairingCode: code2.code)
        )
        if case .error(let errCode, _) = expired {
            XCTAssertEqual(errCode, .expiredCode)
        } else {
            XCTFail("Expected expiredCode error")
        }

        // Revocation invalidates token
        await manager.revokeDevice(clientId: "c1")
        let afterRevoke = await manager.authenticate(
            AuthHelloMessage(clientId: "c1", deviceName: "iPhone", platform: .ios, deviceToken: device.deviceToken)
        )
        XCTAssertNil(afterRevoke)

        // QR URI format check
        let hostId = UUID()
        let uri = PairingManager.makePairingURI(
            hostId: hostId,
            bonjourName: "Patrick's Mac",
            hintHost: "192.168.1.42",
            port: 9443,
            fingerprintHex: String(repeating: "a", count: 64),
            pairingCode: "XYZ123"
        )
        let comps = URLComponents(string: uri)
        XCTAssertEqual(comps?.scheme, "macrodeck")
        XCTAssertEqual(comps?.host, "pair")
        let query = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["id"], hostId.uuidString)
        XCTAssertEqual(query["bonjour"], "Patrick's Mac")
        XCTAssertEqual(query["hint"], "192.168.1.42:9443")
        XCTAssertEqual(query["code"], "XYZ123")
    }

    // MARK: - 4. Context Matcher Precedence

    func testContextMatcherPrecedenceRules() {
        let defaultProf = DeckProfile(id: "default", name: "Default", isDefault: true)
        let xcodeBase = DeckProfile(
            id: "xcode",
            name: "Xcode",
            matchRules: MatchRules(bundleIds: ["com.apple.dt.Xcode"], priority: 10)
        )
        let xcodeSwift = DeckProfile(
            id: "xcode-swift",
            name: "Xcode Swift",
            matchRules: MatchRules(bundleIds: ["com.apple.dt.Xcode"], windowTitleRegex: "\\.swift$", priority: 5)
        )
        let profiles = [defaultProf, xcodeBase, xcodeSwift]

        // Window title regex beats bundle-only even if bundle-only has higher priority
        let swiftApp = ActiveAppInfo(bundleId: "com.apple.dt.Xcode", name: "Xcode", windowTitle: "DeckModels.swift")
        XCTAssertEqual(ContextMatcher.match(activeApp: swiftApp, profiles: profiles)?.id, "xcode-swift")

        // Non-matching title falls back to bundle-only
        let storyboardApp = ActiveAppInfo(bundleId: "com.apple.dt.Xcode", name: "Xcode", windowTitle: "Main.storyboard")
        XCTAssertEqual(ContextMatcher.match(activeApp: storyboardApp, profiles: profiles)?.id, "xcode")

        // Unknown app falls back to default
        let finder = ActiveAppInfo(bundleId: "com.apple.finder", name: "Finder")
        XCTAssertEqual(ContextMatcher.match(activeApp: finder, profiles: profiles)?.id, "default")

        // Pinned profile overrides everything
        XCTAssertEqual(ContextMatcher.match(activeApp: swiftApp, profiles: profiles, pinnedProfileId: "default")?.id, "default")
    }

    // MARK: - 5. MediaKey Bit-Packing & Stuck Modifier Safety

    func testMediaKeyData1BitPacking() {
        XCTAssertEqual(MediaKeyExecutor.packData1(keyCode: 16, isKeyDown: true), (16 << 16) | 0x0A00)
        XCTAssertEqual(MediaKeyExecutor.packData1(keyCode: 16, isKeyDown: false), (16 << 16) | 0x0B00)
        XCTAssertEqual(MediaKeyExecutor.packData1(keyCode: 17, isKeyDown: true), (17 << 16) | 0x0A00)
        XCTAssertEqual(MediaKeyExecutor.packData1(keyCode: 18, isKeyDown: false), (18 << 16) | 0x0B00)
    }

    func testHotkeyExecutorReleasesHeldModifiersOnDisconnectAndProfileSwitch() {
        let sink = MockKeyEventSink()
        let executor = HotkeyExecutor(sink: sink)

        // Hold Shift for client A
        executor.holdModifiers([.shift], clientId: "client-a")
        XCTAssertEqual(executor.heldKeyCodes(for: "client-a"), [KeyCodeMapper.modifierKeyCode(for: .shift)])
        XCTAssertEqual(sink.keyEvents.count, 1)
        XCTAssertTrue(sink.keyEvents[0].isKeyDown)

        // Tap ']' while Shift is held -> includes maskShift automatically
        executor.tapHotkey(key: "]", modifiers: [.cmd], clientId: "client-a")
        XCTAssertTrue(sink.keyEvents[1].flags.contains(.maskShift))
        XCTAssertTrue(sink.keyEvents[1].flags.contains(.maskCommand))

        // Simulate disconnect -> synthesizes keyUp for held Shift
        executor.releaseAllHeldKeys(for: "client-a")
        XCTAssertTrue(executor.heldKeyCodes(for: "client-a").isEmpty)
        XCTAssertEqual(sink.keyEvents.last?.keyCode, KeyCodeMapper.modifierKeyCode(for: .shift))
        XCTAssertEqual(sink.keyEvents.last?.isKeyDown, false)

        // Hold Cmd for client B -> profile switch calls releaseAllHeldKeys()
        executor.holdModifiers([.cmd], clientId: "client-b")
        executor.releaseAllHeldKeys()
        XCTAssertTrue(executor.heldKeyCodes(for: "client-b").isEmpty)
        XCTAssertEqual(sink.keyEvents.last?.keyCode, KeyCodeMapper.modifierKeyCode(for: .cmd))
        XCTAssertEqual(sink.keyEvents.last?.isKeyDown, false)
    }

    // MARK: - 6. ProfileStore Self-Write Echo Guard

    func testProfileStoreSuppressesSelfWriteEchoAndDetectsExternalEdit() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-store-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try ProfileStore(profilesDirectory: tempDir)
        let reloadCounter = LockedCounter()
        store.onExternalReload = { _ in
            reloadCounter.increment()
        }

        // Self-save via editor should NOT mark disk state as externally changed
        var profile = try XCTUnwrap(store.allProfiles().first)
        profile.name = "Edited In App"
        try store.save(profile)

        let changedAfterSelfSave = try store.reloadAllFromDisk(notifyIfExternal: true)
        XCTAssertFalse(changedAfterSelfSave)
        XCTAssertEqual(reloadCounter.value, 0)

        // External write to disk MUST be detected and trigger reload callback
        var externalCopy = profile
        externalCopy.name = "Edited Externally"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        let externalData = try encoder.encode(externalCopy)
        let fileURL = tempDir.appendingPathComponent("default-desktop.json")
        try externalData.write(to: fileURL, options: .atomic)

        let changedAfterExternalWrite = try store.reloadAllFromDisk(notifyIfExternal: true)
        XCTAssertTrue(changedAfterExternalWrite)
        XCTAssertEqual(reloadCounter.value, 1)
        XCTAssertEqual(store.profile(id: profile.id)?.name, "Edited Externally")
    }

    // MARK: - 7. Loopback TLS wss:// Integration Test

    func testLoopbackTLSWebSocketPairingAuthAndControlEvent() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-ws-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tlsIdentity = try TLSIdentityManager.loadOrCreate(in: tempDir, hostName: "LoopbackHost")
        let pairing = PairingManager(storageDirectory: tempDir)
        let mockAudio = MockAudioController(volume: 0.4, muted: false)
        let mockSink = MockKeyEventSink()
        let router = ActionRouter(
            hotkeyExecutor: HotkeyExecutor(sink: mockSink),
            audioController: mockAudio,
            keySink: mockSink
        )
        let profile = ProfileStore.embeddedDefaultProfile()
        let server = WebSocketServer(
            hostName: "LoopbackHost",
            tlsIdentity: tlsIdentity,
            pairingManager: pairing
        )
        let delegate = TestServerDelegate(profile: profile, router: router)
        await server.setDelegate(delegate)

        let port: UInt16
        do {
            port = try await server.start(port: 0, advertiseBonjour: false)
        } catch {
            XCTFail("server.start failed: \(error)")
            return
        }
        defer { Task { await server.stop() } }
        XCTAssertGreaterThan(port, 0)

        let activeCode = await pairing.generatePairingCode(ttlSeconds: 60)

        // Connect using URLSessionWebSocketTask with pinned SHA-256 cert fingerprint verification
        let sessionDelegate = PinnedCertURLSessionDelegate(expectedFingerprintHex: tlsIdentity.fingerprintHex)
        let session = URLSession(configuration: .ephemeral, delegate: sessionDelegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let url = URL(string: "wss://127.0.0.1:\(port)")!

        // 1. Verify unauthenticated control.event is rejected with auth.error
        let unauthTask = session.webSocketTask(with: url)
        unauthTask.resume()
        let unauthEvent = ControlEventMessage(widgetId: "btn-spotlight", event: .press)
        let unauthData = try JSONEncoder().encode(unauthEvent)
        do {
            try await unauthTask.send(.string(String(decoding: unauthData, as: UTF8.self)))
            let errResp = try await unauthTask.receive()
            if case .string(let text) = errResp {
                let errMsg = try JSONDecoder().decode(AuthErrorMessage.self, from: Data(text.utf8))
                XCTAssertEqual(errMsg.code, .unauthenticated)
            } else {
                XCTFail("Expected auth.error text frame")
            }
        } catch {
            XCTFail("unauth step failed: \(error)")
            return
        }
        unauthTask.cancel(with: .normalClosure, reason: nil)

        // 2. Pair over pinned wss://, send volume slider event, and receive state.patch
        let pairTask = session.webSocketTask(with: url)
        pairTask.resume()

        let pairReq = AuthPairMessage(
            clientId: "test-iphone",
            deviceName: "Test iPhone",
            platform: .ios,
            pairingCode: activeCode.code
        )
        try await pairTask.send(.string(String(decoding: try JSONEncoder().encode(pairReq), as: UTF8.self)))

        let pairResp = try await pairTask.receive()
        guard case .string(let pairText) = pairResp else {
            return XCTFail("Expected auth.paired text frame")
        }
        let pairedMsg = try JSONDecoder().decode(AuthPairedMessage.self, from: Data(pairText.utf8))
        XCTAssertEqual(pairedMsg.hostId, tlsIdentity.hostId.uuidString)
        XCTAssertFalse(pairedMsg.deviceToken.isEmpty)
        XCTAssertTrue(sessionDelegate.didVerifyPin)

        // Send slider volume change -> ActionRouter updates mockAudio and server broadcasts state.patch
        let volEvent = ControlEventMessage(widgetId: "slider-master-vol", event: .sliderChange, value: 0.77)
        try await pairTask.send(.string(String(decoding: try JSONEncoder().encode(volEvent), as: UTF8.self)))

        let patchResp = try await pairTask.receive()
        guard case .string(let patchText) = patchResp else {
            return XCTFail("Expected state.patch text frame")
        }
        let patchMsg = try JSONDecoder().decode(StatePatchMessage.self, from: Data(patchText.utf8))
        XCTAssertEqual(patchMsg.updates["slider-master-vol"]?.value ?? 0, 0.77, accuracy: 0.001)
        XCTAssertEqual(mockAudio.currentVolume(), 0.77, accuracy: 0.001)

        // Send holdable Shift press -> disconnect -> verify held key automatically released!
        let shiftPress = ControlEventMessage(widgetId: "btn-mod-shift", event: .press)
        try await pairTask.send(.string(String(decoding: try JSONEncoder().encode(shiftPress), as: UTF8.self)))
        _ = try await pairTask.receive() // state.patch { active: true }
        XCTAssertFalse(router.hotkeyExecutor.heldKeyCodes(for: "test-iphone").isEmpty)

        pairTask.cancel(with: .goingAway, reason: nil)
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertTrue(router.hotkeyExecutor.heldKeyCodes(for: "test-iphone").isEmpty)
    }

    // MARK: - 7. Side-by-Side Debug & Production Environments

    func testEnvironmentSideBySideIsolationAndPrecedence() {
        let prod = MacroDeckEnvironment.production
        let debug = MacroDeckEnvironment.debug

        XCTAssertEqual(prod.displayName, "Macro Deck")
        XCTAssertEqual(debug.displayName, "Macro Deck Debug")
        XCTAssertNotEqual(prod.bundleIdentifier, debug.bundleIdentifier)
        XCTAssertEqual(prod.defaultPort, 9443)
        XCTAssertEqual(debug.defaultPort, 9444)
        XCTAssertNotEqual(prod.storageFolderName, debug.storageFolderName)
        XCTAssertEqual(prod.bonjourHostName(baseName: "Studio Mac"), "Studio Mac")
        XCTAssertEqual(debug.bonjourHostName(baseName: "Studio Mac"), "Studio Mac (Debug)")

        // Process env var overrides Info.plist and bundle ID
        XCTAssertEqual(
            MacroDeckEnvironment.current(
                infoDictionary: ["MacroDeckEnvironment": "debug"],
                processEnvironment: ["MACRODECK_ENV": "prod"],
                bundleIdentifier: "com.macrodeck.macos.debug",
                compiledForDebug: true
            ),
            .production
        )

        // Info.plist overrides compiled default
        XCTAssertEqual(
            MacroDeckEnvironment.current(
                infoDictionary: ["MacroDeckEnvironment": "prod"],
                processEnvironment: [:],
                bundleIdentifier: "com.macrodeck.macos",
                compiledForDebug: true
            ),
            .production
        )

        // Bundle ID suffix fallback
        XCTAssertEqual(
            MacroDeckEnvironment.current(
                infoDictionary: nil,
                processEnvironment: [:],
                bundleIdentifier: "com.macrodeck.macos.debug",
                compiledForDebug: false
            ),
            .debug
        )

        // Port resolution precedence: env > Info.plist > default
        XCTAssertEqual(
            debug.resolvedPort(
                infoDictionary: ["MacroDeckPort": 9555],
                processEnvironment: ["MACRODECK_PORT": "9666"]
            ),
            9666
        )
        XCTAssertEqual(
            debug.resolvedPort(
                infoDictionary: ["MacroDeckPort": 9555],
                processEnvironment: [:]
            ),
            9555
        )
        XCTAssertEqual(
            prod.resolvedPort(infoDictionary: nil, processEnvironment: [:]),
            9443
        )
    }

    // MARK: - 8. X.509 Certificate Builder (swift-certificates / swift-crypto)

    func testX509CertificateBuilderGeneratesValidRFC5280Certificate() throws {
        let key = P256.Signing.PrivateKey()
        let subSecondNow = Date(timeIntervalSince1970: 1_750_000_000.789)
        let certDER = try X509CertificateBuilder.buildSelfSignedCertificate(
            privateKey: key,
            commonName: "MacroDeck-Test",
            dnsNames: ["localhost", "studio-mac.local"],
            ipAddresses: ["127.0.0.1", "::1"],
            validForDays: 365,
            now: subSecondNow
        )

        // Parses via Security.framework without Keychain writes
        let secCert = SecCertificateCreateWithData(nil, certDER as CFData)
        XCTAssertNotNil(secCert)

        // Parses via swift-certificates Certificate(derEncoded:)
        let parsed = try Certificate(derEncoded: Array(certDER))
        XCTAssertEqual(parsed.version, .v3)
        XCTAssertEqual(parsed.signatureAlgorithm, .ecdsaWithSHA256)

        let expectedName = try DistinguishedName {
            CommonName("MacroDeck-Test")
        }
        XCTAssertEqual(parsed.issuer, expectedName)
        XCTAssertEqual(parsed.subject, expectedName)

        // Whole-second notValidBefore rounding prevents sub-second handshake failures
        XCTAssertEqual(parsed.notValidBefore, Date(timeIntervalSince1970: 1_750_000_000))
        XCTAssertLessThanOrEqual(parsed.notValidBefore, subSecondNow)
        XCTAssertEqual(
            parsed.notValidAfter,
            Date(timeIntervalSince1970: 1_750_000_000).addingTimeInterval(365 * 86_400)
        )

        // Extensions: BasicConstraints, KeyUsage, ExtendedKeyUsage, SANs (DNS + raw IPv4/IPv6 bytes)
        XCTAssertEqual(try parsed.extensions.basicConstraints, .notCertificateAuthority)
        XCTAssertEqual(try parsed.extensions.keyUsage, KeyUsage(digitalSignature: true))
        XCTAssertEqual(try parsed.extensions.extendedKeyUsage, try ExtendedKeyUsage([.serverAuth]))

        let san = try XCTUnwrap(try parsed.extensions.subjectAlternativeNames)
        XCTAssertTrue(san.contains(.dnsName("localhost")))
        XCTAssertTrue(san.contains(.dnsName("studio-mac.local")))
        XCTAssertTrue(san.contains(.ipAddress(ASN1OctetString(contentBytes: [127, 0, 0, 1][...]))))
        let ipv6Loopback: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
        XCTAssertTrue(san.contains(.ipAddress(ASN1OctetString(contentBytes: ipv6Loopback[...]))))

        // PEM serialization round-trip
        let pem = try X509CertificateBuilder.pemRepresentation(of: parsed)
        XCTAssertTrue(pem.hasPrefix("-----BEGIN CERTIFICATE-----"))

        // Invalid IP address is rejected explicitly
        XCTAssertThrowsError(
            try X509CertificateBuilder.buildSelfSignedCertificate(
                privateKey: key,
                commonName: "MacroDeck-BadIP",
                ipAddresses: ["not-an-ip"]
            )
        )
    }

    @MainActor
    func testCoordinatorStartAndStopCleansUpServerState() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrodeck-coord-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let coordinator = try MacroDeckCoordinator(
            environment: .debug,
            storageDirectory: tempDir,
            hostName: "CoordinatorTestMac"
        )
        XCTAssertFalse(coordinator.isServerRunning)
        XCTAssertEqual(coordinator.listeningPort, 0)

        await coordinator.start(port: 0)
        XCTAssertTrue(coordinator.isServerRunning, "Coordinator failed to start: \(coordinator.serverError ?? "unknown")")
        XCTAssertGreaterThan(coordinator.listeningPort, 0)
        XCTAssertNil(coordinator.serverError)

        await coordinator.stop()
        XCTAssertFalse(coordinator.isServerRunning)
        XCTAssertEqual(coordinator.listeningPort, 0)
        XCTAssertTrue(coordinator.connectedClients.isEmpty)
    }

    // MARK: - 9. Media Watcher Fixture, Sanitization, & ActionRouter Wiring

    func testMediaWatcherFixtureDecodingAndClientSanitization() throws {
        let fixturesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // MacroDeckCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // apps
            .deletingLastPathComponent() // macro-deck
            .appendingPathComponent("protocol/fixtures", isDirectory: true)

        let data = try Data(contentsOf: fixturesDir.appendingPathComponent("media-watcher.json"))
        let profile = try JSONDecoder().decode(DeckProfile.self, from: data)

        XCTAssertEqual(profile.id, "media-watcher")
        XCTAssertEqual(profile.matchRules?.priority, 12)
        XCTAssertTrue(profile.matchRules?.bundleIds.contains("com.google.Chrome") == true)
        XCTAssertTrue(profile.matchRules?.bundleIds.contains("company.thebrowser.Browser") == true)
        XCTAssertEqual(profile.widgets.count, 12)

        let speed4x = try XCTUnwrap(profile.widgets.first { $0.id == "btn-speed-4x" })
        XCTAssertEqual(speed4x.bindings?["press"]?.type, .watcherControl)
        XCTAssertEqual(speed4x.bindings?["press"]?.watcherCommand, .speedSet)
        XCTAssertEqual(speed4x.bindings?["press"]?.playbackRate, 4.0)

        let sanitized = profile.clientSanitized()
        XCTAssertTrue(sanitized.widgets.allSatisfy { $0.bindings == nil })
        let sanitizedJSON = String(decoding: try JSONEncoder().encode(sanitized), as: UTF8.self)
        XCTAssertFalse(sanitizedJSON.contains("watcherControl"))
        XCTAssertFalse(sanitizedJSON.contains("watcherCommand"))
    }

    func testActionRouterDispatchesWatcherControlAndReadsWatcherStates() throws {
        let fixturesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("protocol/fixtures", isDirectory: true)

        let data = try Data(contentsOf: fixturesDir.appendingPathComponent("media-watcher.json"))
        let profile = try JSONDecoder().decode(DeckProfile.self, from: data)

        let mockWatcher = MockWatcherHandlerAndProvider()
        let router = ActionRouter(
            hotkeyExecutor: HotkeyExecutor(sink: MockKeyEventSink()),
            audioController: MockAudioController(volume: 0.5, muted: false),
            keySink: MockKeyEventSink(),
            watcherHandler: mockWatcher,
            watcherStateProvider: mockWatcher
        )

        // Initial states reflect paused snapshot with no target
        let initial = router.currentInitialState(for: profile)
        XCTAssertEqual(initial["btn-watcher-status"]?.active, false)
        XCTAssertEqual(initial["btn-watcher-status"]?.label, "PAUSED")
        XCTAssertEqual(initial["btn-watcher-status"]?.sublabel, "NO TARGET")
        XCTAssertEqual(initial["btn-watcher-kill"]?.active, false)
        XCTAssertEqual(initial["btn-speed-step"]?.label, "1X")
        XCTAssertEqual(initial["btn-watcher-mute"]?.muted, false)

        // Dispatch togglePause -> active
        let resumeResult = router.handle(
            event: ControlEventMessage(widgetId: "btn-watcher-status", event: .press),
            in: profile,
            clientId: "test-client"
        )
        XCTAssertEqual(mockWatcher.commands.last?.0, .togglePause)
        XCTAssertEqual(resumeResult.stateUpdates["btn-watcher-status"]?.active, true)
        XCTAssertEqual(resumeResult.stateUpdates["btn-watcher-status"]?.label, "ACTIVE")

        // Dispatch speedSet 8x
        let speedResult = router.handle(
            event: ControlEventMessage(widgetId: "btn-speed-8x", event: .press),
            in: profile,
            clientId: "test-client"
        )
        XCTAssertEqual(mockWatcher.commands.last?.0, .speedSet)
        XCTAssertEqual(mockWatcher.commands.last?.1, 8.0)
        XCTAssertEqual(speedResult.stateUpdates["btn-speed-step"]?.value, 8.0)
        XCTAssertEqual(speedResult.stateUpdates["btn-speed-step"]?.label, "8X")
        XCTAssertEqual(speedResult.stateUpdates["btn-speed-step"]?.active, true)

        // Dispatch emergencyStop
        let killResult = router.handle(
            event: ControlEventMessage(widgetId: "btn-watcher-kill", event: .press),
            in: profile,
            clientId: "test-client"
        )
        XCTAssertEqual(mockWatcher.commands.last?.0, .emergencyStop)
        XCTAssertEqual(killResult.stateUpdates["btn-watcher-kill"]?.active, true)
        XCTAssertEqual(killResult.stateUpdates["btn-watcher-kill"]?.label, "STOPPED")
        XCTAssertEqual(killResult.stateUpdates["btn-watcher-status"]?.label, "STOPPED")
    }
}

// MARK: - Test Doubles

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0
    var value: Int { lock.withLock { _value } }
    func increment() { lock.withLock { _value += 1 } }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    var now: Date { lock.withLock { _now } }
    init(now: Date) { self._now = now }
    func advance(by seconds: TimeInterval) { lock.withLock { _now = _now.addingTimeInterval(seconds) } }
}

private final class MockKeyEventSink: KeyEventSink, @unchecked Sendable {
    struct RecordedKey {
        let keyCode: CGKeyCode
        let isKeyDown: Bool
        let flags: CGEventFlags
    }
    private let lock = NSLock()
    private var _keyEvents: [RecordedKey] = []
    private var _mediaKeys: [Int32] = []

    var keyEvents: [RecordedKey] { lock.withLock { _keyEvents } }
    var mediaKeys: [Int32] { lock.withLock { _mediaKeys } }

    func postKey(keyCode: CGKeyCode, isKeyDown: Bool, flags: CGEventFlags) {
        lock.withLock { _keyEvents.append(RecordedKey(keyCode: keyCode, isKeyDown: isKeyDown, flags: flags)) }
    }

    func postSystemMediaKey(nxKeyType: Int32) {
        lock.withLock { _mediaKeys.append(nxKeyType) }
    }
}

private final class MockAudioController: SystemAudioControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var _volume: Double
    private var _muted: Bool

    init(volume: Double, muted: Bool) {
        self._volume = volume
        self._muted = muted
    }

    func currentVolume() -> Double { lock.withLock { _volume } }
    func isMuted() -> Bool { lock.withLock { _muted } }
    func setVolume(_ value: Double) { lock.withLock { _volume = min(max(value, 0), 1) } }
    func adjustVolume(delta: Double) { lock.withLock { _volume = min(max(_volume + delta, 0), 1) } }
    func toggleMute() -> Bool {
        lock.withLock {
            _muted.toggle()
            return _muted
        }
    }
}

private final class MockWatcherHandlerAndProvider: WatcherActionHandling, WatcherStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _commands: [(WatcherCommand, Double?)] = []
    private var _snapshot = WatcherStatusSnapshot(mode: .paused, playbackSpeed: 1.0, isMuted: false)

    var commands: [(WatcherCommand, Double?)] { lock.withLock { _commands } }

    func dispatchWatcherCommand(_ command: WatcherCommand, playbackRate: Double?) {
        lock.withLock {
            _commands.append((command, playbackRate))
            switch command {
            case .togglePause:
                _snapshot.mode = (_snapshot.mode == .active) ? .paused : .active
            case .emergencyStop:
                _snapshot.mode = .emergencyStopped
            case .resume:
                _snapshot.mode = .active
            case .speedSet:
                if let rate = playbackRate {
                    _snapshot.playbackSpeed = rate
                }
            case .speedReset:
                _snapshot.playbackSpeed = 1.0
            case .toggleMute:
                _snapshot.isMuted.toggle()
            case .skipIntro, .nextEpisode, .speedStep, .toggleFullscreen:
                break
            }
        }
    }

    func watcherWidgetStates(for profile: DeckProfile) -> [String: WidgetState] {
        lock.withLock { _snapshot.widgetStates(for: profile) }
    }
}

private final class TestServerDelegate: WebSocketServerDelegate, @unchecked Sendable {
    let profile: DeckProfile
    let router: ActionRouter

    init(profile: DeckProfile, router: ActionRouter) {
        self.profile = profile
        self.router = router
    }

    func server(_ server: WebSocketServer, didAuthenticateClient client: ConnectedClientInfo) async {}

    func server(_ server: WebSocketServer, didDisconnectClientId clientId: String) async {
        router.hotkeyExecutor.releaseAllHeldKeys(for: clientId)
    }

    func server(_ server: WebSocketServer, didReceiveControlEvent event: ControlEventMessage, from clientId: String) async {
        let result = router.handle(event: event, in: profile, clientId: clientId)
        if !result.stateUpdates.isEmpty {
            await server.broadcast(StatePatchMessage(updates: result.stateUpdates))
        }
    }

    func server(_ server: WebSocketServer, didSelectProfile request: ProfileSelectMessage, from clientId: String) async {}
}

private final class PinnedCertURLSessionDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    let expectedFingerprintHex: String
    private let lock = NSLock()
    private var _didVerifyPin = false
    var didVerifyPin: Bool { lock.withLock { _didVerifyPin } }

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
            lock.withLock { _didVerifyPin = true }
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
