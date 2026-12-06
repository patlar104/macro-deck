import AppKit
import Combine
import CoreImage.CIFilterBuiltins
import MacroDeckCore
import SwiftUI

struct PairingSheetView: View {
    @Bindable var coordinator: MacroDeckCoordinator

    @State private var pairingURI: String = ""
    @State private var expiresAt: Date?
    @State private var remainingSeconds: Int = 0
    @State private var copiedURI: Bool = false

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 4) {
                Text("Pair Your Phone")
                    .font(.title2.bold())
                Text("Scan with Macro Deck on iOS or Android. Traffic is encrypted over TLS (wss://) with pinned cert verification.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            // QR Code Card
            VStack(spacing: 10) {
                if let qrImage = generateQRCode(from: pairingURI) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 210, height: 210)
                        .padding(12)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                } else {
                    ProgressView()
                        .frame(width: 210, height: 210)
                }

                HStack(spacing: 12) {
                    Label(
                        remainingSeconds > 0 ? "Expires in \(remainingSeconds)s" : "Code expired",
                        systemImage: "clock"
                    )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(remainingSeconds > 15 ? Color.secondary : Color.orange)

                    Button("New Code") {
                        Task { await refreshCode() }
                    }
                    .controlSize(.small)

                    Button(copiedURI ? "Copied!" : "Copy URI") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(pairingURI, forType: .string)
                        copiedURI = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedURI = false }
                    }
                    .controlSize(.small)
                }
            }
            .padding(14)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))

            // TLS Fingerprint & Endpoint Info
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("TLS SHA-256 Pin:")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(formattedFingerprint(coordinator.tlsIdentity.fingerprintHex))
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                }
                HStack {
                    Text("Bonjour Anchor:")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(coordinator.server.hostName) (\(coordinator.tlsIdentity.hostId.uuidString.prefix(8)))")
                        .font(.caption2.monospaced())
                }
            }
            .padding(.horizontal, 6)

            Divider()

            // Paired Devices Allowlist
            VStack(alignment: .leading, spacing: 6) {
                Text("PAIRED DEVICES")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)

                if coordinator.pairedDevices.isEmpty {
                    Text("No devices paired yet.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                } else {
                    List {
                        ForEach(coordinator.pairedDevices) { device in
                            HStack {
                                Image(systemName: device.platform == .ios ? "iphone" : "smartphone")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.deviceName).font(.callout)
                                    Text("Last seen \(device.lastSeenAt.formatted(.relative(presentation: .named)))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Revoke", role: .destructive) {
                                    Task { await coordinator.revokeDevice(clientId: device.clientId) }
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .listStyle(.inset)
                    .frame(height: 120)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .task {
            await refreshCode()
        }
        .onReceive(timer) { _ in
            if let exp = expiresAt {
                remainingSeconds = max(0, Int(exp.timeIntervalSinceNow.rounded(.down)))
            }
        }
    }

    private func refreshCode() async {
        let payload = await coordinator.generatePairingPayload()
        pairingURI = payload.uri
        expiresAt = payload.code.expiresAt
        remainingSeconds = max(0, Int(payload.code.expiresAt.timeIntervalSinceNow.rounded(.down)))
    }

    private func formattedFingerprint(_ hex: String) -> String {
        let prefix = hex.prefix(24).uppercased()
        return stride(from: 0, to: prefix.count, by: 4).map { idx -> String in
            let start = prefix.index(prefix.startIndex, offsetBy: idx)
            let end = prefix.index(start, offsetBy: min(4, prefix.count - idx))
            return String(prefix[start..<end])
        }.joined(separator: ":") + "…"
    }

    private func generateQRCode(from string: String) -> NSImage? {
        guard !string.isEmpty else { return nil }
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
