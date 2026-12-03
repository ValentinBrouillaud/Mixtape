import Foundation
@preconcurrency import Minimuxer
import MinimuxerCommon

public enum RenewalDeviceError: String, Error, Sendable {
    case busy, invalidPairingFile, notConnected, connectionFailed, unexpectedDevice, invalidBundle, nothingStaged
    case wifiUnavailable, vpnUnavailable, tunnelUnreachable, pairingRejected, transportUnavailable, serviceUnavailable, cancelled
}

/// One installer transport per process. No certificate, account or profile
/// mutation is performed by connect/probe. Installation never removes an app.
public actor RenewalDeviceClient {
    public static let shared = RenewalDeviceClient()
    private let muxer = Minimuxer.shared
    private var busy = false
    private var connectedUDID: String?
    private var staged: (identifier: String, name: String, stagingKey: String)?

    private init() {}

    public nonisolated static func validatePairingData(_ data: Data) throws {
        _ = try normalizedPairing(data)
    }

    private nonisolated static func normalizedPairing(_ pairingData: Data) throws -> (String, PairingProtocol) {
        guard pairingData.count <= 1024 * 1024,
              let plist = try PropertyListSerialization.propertyList(from: pairingData, format: nil) as? [String: Any],
              let xml = String(data: try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0), encoding: .utf8)
        else { throw RenewalDeviceError.invalidPairingFile }
        // Detect classic Lockdown and Remote Pairing records rather than
        // hardcoding one iOS 26 minor version's installation protocol.
        guard let parsed = try? PairingFileParser.parse(content: xml, preferred: nil), parsed.mode != .unknown else {
            throw RenewalDeviceError.invalidPairingFile
        }
        // Upstream's format detector only checks key presence. Reject empty
        // values and incorrect plist types before storing/importing secrets.
        func hasString(_ key: String) -> Bool {
            guard let value = plist[key] as? String else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !value.unicodeScalars.contains(where: { $0.value == 0 })
        }
        func hasData(_ key: String) -> Bool {
            guard let value = plist[key] as? Data else { return false }
            return !value.isEmpty
        }
        switch parsed.mode {
        case .lockdown:
            guard ["UDID", "HostID", "SystemBUID", "WiFiMACAddress"].allSatisfy(hasString),
                  ["HostPrivateKey", "RootPrivateKey", "HostCertificate", "RootCertificate",
                   "DeviceCertificate", "EscrowBag"].allSatisfy(hasData) else {
                throw RenewalDeviceError.invalidPairingFile
            }
        case .rppairing:
            guard hasString("identifier"),
                  let publicKey = plist["public_key"] as? Data, publicKey.count == 32,
                  let privateKey = plist["private_key"] as? Data, privateKey.count == 32 else {
                throw RenewalDeviceError.invalidPairingFile
            }
            if let value = plist["alt_irk"] {
                guard let irk = value as? Data, irk.count == 16 else {
                    throw RenewalDeviceError.invalidPairingFile
                }
            }
        case .unknown:
            throw RenewalDeviceError.invalidPairingFile
        }
        return (xml, parsed.mode)
    }

    public func connect(pairingData: Data) async throws -> String {
        guard !busy else { throw RenewalDeviceError.busy }
        busy = true
        defer { busy = false }
        let (xml, protocolType) = try Self.normalizedPairing(pairingData)
        connectedUDID = nil
        staged = nil
        muxer.core.setLogging(false)
        muxer.core.setDeviceProbeTimeout(5_000)
        await muxer.core.bindConnectionConfig(ConnectionConfigBinding(
            setTunnelIfaceIp: { _ in }, setTunnelPeerIp: { _ in },
            setTunnelPeerSubnetMask: { _ in }, setTunnelPeerReachable: { _ in },
            setTunnelIfaceSubnetMask: { _ in }, getRemoteServerIp: { "" },
            setRemoteReachable: { _ in }, getOverrideTunnelPeerIp: { "" },
            setOverrideTunnelPeerReachable: { _ in }, getConnectionMode: { .localVPN },
            resolveServicePort: { failed in
                guard failed.protocolType == .rppairing,
                      let port = await LocalRemotePairingPortResolver.resolve() else { return failed }
                return ServicePort(protocolType: .rppairing, port: port)
            }
        ))
        var fallback = RenewalDeviceError.transportUnavailable
        do {
            muxer.emproxy.setHandshakeClient(host: "", port: 62078, enabled: false)
            try await muxer.emproxy.start(host: "127.0.0.1", port: 51820)
            _ = await muxer.network.start()
            let cache = FileManager.default.temporaryDirectory.appendingPathComponent("MixtapeRenewalTransport", isDirectory: true)
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            fallback = .pairingRejected
            try await muxer.core.start(pairingFile: xml, mountPath: cache.path, preferred: protocolType)
            // The first NWPath update can precede parsing the pairing record.
            // Recompute the VPN endpoint using the now-known protocol/port.
            await muxer.network.refreshEndpoint()
            try Task.checkCancellation()
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            var lastIssue = RenewalDeviceError.connectionFailed
            while true {
                try Task.checkCancellation()
                let ready = await muxer.core.isReady(withNetworkCheck: true, withDDIMountCheck: false)
                if case .success(true) = ready { break }
                if case .failure(let issue) = ready { lastIssue = Self.connectionIssue(issue, fallback: .connectionFailed) }
                guard ContinuousClock.now < deadline else { throw lastIssue }
                try await Task.sleep(for: .milliseconds(250))
            }
            fallback = .serviceUnavailable
            let udid = try await muxer.core.fetchUDID()
            guard !udid.isEmpty else { throw RenewalDeviceError.connectionFailed }
            connectedUDID = udid
            return udid
        } catch {
            try? await muxer.core.stop()
            try? await muxer.emproxy.stop()
            throw Self.connectionIssue(error, fallback: fallback)
        }
    }

    /// Retain only stable categories, never upstream error strings or payloads.
    private nonisolated static func connectionIssue(_ error: Error, fallback: RenewalDeviceError) -> RenewalDeviceError {
        if error is CancellationError { return .cancelled }
        if let issue = error as? RenewalDeviceError { return issue }
        if let issue = error as? MinimuxerError {
            switch issue {
            case .noConnection: return .wifiUnavailable
            case .noVPN: return .vpnUnavailable
            case .noDevice, .notReachable, .invalidVPN: return .tunnelUnreachable
            case .invalidPairing, .pairingNotLoaded, .createLockdown, .getLockdownValue, .fetchUDID: return .pairingRejected
            case .muxerNotListening, .notStarted, .connectionModeNotConfigured: return .transportUnavailable
            default: break
            }
        }
        return fallback
    }

    public func probe() async throws -> String {
        guard !busy else { throw RenewalDeviceError.busy }
        guard let expected = connectedUDID else { throw RenewalDeviceError.notConnected }
        busy = true
        defer { busy = false }
        let actual = try await muxer.core.fetchUDID()
        guard actual.caseInsensitiveCompare(expected) == .orderedSame else { throw RenewalDeviceError.unexpectedDevice }
        return actual
    }

    public func stage(appURL: URL, bundleIdentifier: String) async throws {
        guard !busy else { throw RenewalDeviceError.busy }
        guard connectedUDID != nil else { throw RenewalDeviceError.notConnected }
        guard appURL.isFileURL, appURL.pathExtension == "app",
              let bundle = Bundle(url: appURL), bundle.bundleIdentifier == bundleIdentifier
        else { throw RenewalDeviceError.invalidBundle }
        busy = true
        defer { busy = false }
        // The SDK argument is an AFC staging path component, not an installed
        // application identifier. A fresh directory avoids mixing this signed
        // copy with files left by an interrupted upload of an older version.
        let stagingKey = "mixtape-renewal-" + UUID().uuidString.lowercased()
        try await muxer.core.sendAppBundleAfc(bundleId: stagingKey, appURL: appURL)
        try Task.checkCancellation()
        staged = (bundleIdentifier, appURL.lastPathComponent, stagingKey)
    }

    /// Call after persisting the pending receipt and moving the app into the
    /// background. Self-reinstallation may terminate this process; returning
    /// from this method is not proof that the new profile is installed.
    public func installStaged(bundleIdentifier: String,
                              readyToDispatch: @Sendable () async throws -> Void = {}) async throws {
        guard !busy else { throw RenewalDeviceError.busy }
        guard let staged, staged.identifier == bundleIdentifier else { throw RenewalDeviceError.nothingStaged }
        busy = true
        defer { busy = false }
        let current = try await muxer.core.fetchUDID()
        guard current == connectedUDID else { throw RenewalDeviceError.unexpectedDevice }
        try Task.checkCancellation()
        // Start the UI's suspension-grant release timer after the identity
        // probe. The SDK's internal connect/send remains opaque, so this hook
        // is the nearest available point; it is not an install receipt.
        try await readyToDispatch()
        try Task.checkCancellation()
        try await muxer.core.installAppBundle(bundleId: staged.stagingKey, appName: staged.name)
        self.staged = nil
    }

    public func disconnect() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        connectedUDID = nil
        staged = nil
        try? await muxer.core.stop()
        try? await muxer.emproxy.stop()
        // This singleton owns one NWPathMonitor. A cancelled monitor cannot
        // be restarted; keep its passive observation alive for later attempts.
    }
}
