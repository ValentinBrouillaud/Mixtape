import Foundation
@preconcurrency import Minimuxer

public enum RenewalDeviceError: Error, Sendable {
    case busy, invalidPairingFile, notConnected, connectionFailed, unexpectedDevice, invalidBundle, nothingStaged
}

/// One installer transport per process. No certificate, account or profile
/// mutation is performed by connect/probe. Installation never removes an app.
public actor RenewalDeviceClient {
    public static let shared = RenewalDeviceClient()
    private let muxer = Minimuxer.shared
    private var busy = false
    private var connectedUDID: String?
    private var staged: (identifier: String, name: String)?

    private init() {}

    public func connect(pairingData: Data) async throws -> String {
        guard !busy else { throw RenewalDeviceError.busy }
        busy = true
        defer { busy = false }
        guard pairingData.count <= 1024 * 1024,
              let plist = try PropertyListSerialization.propertyList(from: pairingData, format: nil) as? [String: Any],
              let xml = String(data: try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0), encoding: .utf8)
        else { throw RenewalDeviceError.invalidPairingFile }
        // Detect classic Lockdown and Remote Pairing records rather than
        // hardcoding one iOS 26 minor version's installation protocol.
        guard let parsed = try? PairingFileParser.parse(content: xml, preferred: nil), parsed.mode != .unknown else {
            throw RenewalDeviceError.invalidPairingFile
        }
        connectedUDID = nil
        staged = nil
        muxer.core.setLogging(false)
        muxer.core.setDeviceProbeTimeout(5_000)
        await muxer.core.bindConnectionConfig(ConnectionConfigBinding(
            setTunnelIfaceIp: { _ in }, setTunnelPeerIp: { _ in },
            setTunnelPeerSubnetMask: { _ in }, setTunnelPeerReachable: { _ in },
            setTunnelIfaceSubnetMask: { _ in }, getRemoteServerIp: { "" },
            setRemoteReachable: { _ in }, getOverrideTunnelPeerIp: { "" },
            setOverrideTunnelPeerReachable: { _ in }, getConnectionMode: { .localVPN }
        ))
        do {
            muxer.emproxy.setHandshakeClient(host: "", port: 62078, enabled: false)
            try await muxer.emproxy.start(host: "127.0.0.1", port: 51820)
            _ = await muxer.network.start()
            let cache = FileManager.default.temporaryDirectory.appendingPathComponent("MixtapeRenewalTransport", isDirectory: true)
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try await muxer.core.start(pairingFile: xml, mountPath: cache.path, preferred: parsed.mode)
            try Task.checkCancellation()
            let readiness = await muxer.core.isReady(withNetworkCheck: true, withDDIMountCheck: false)
            guard case .success(true) = readiness else { throw RenewalDeviceError.connectionFailed }
            let udid = try await muxer.core.fetchUDID()
            guard !udid.isEmpty else { throw RenewalDeviceError.connectionFailed }
            connectedUDID = udid
            return udid
        } catch {
            try? await muxer.core.stop()
            try? await muxer.emproxy.stop()
            throw RenewalDeviceError.connectionFailed
        }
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
        try await muxer.core.sendAppBundleAfc(bundleId: bundleIdentifier, appURL: appURL)
        try Task.checkCancellation()
        staged = (bundleIdentifier, appURL.lastPathComponent)
    }

    /// Call after persisting the pending receipt and moving the app into the
    /// background. Self-reinstallation may terminate this process; returning
    /// from this method is not proof that the new profile is installed.
    public func installStaged(bundleIdentifier: String) async throws {
        guard !busy else { throw RenewalDeviceError.busy }
        guard let staged, staged.identifier == bundleIdentifier else { throw RenewalDeviceError.nothingStaged }
        busy = true
        defer { busy = false }
        let current = try await muxer.core.fetchUDID()
        guard current == connectedUDID else { throw RenewalDeviceError.unexpectedDevice }
        try Task.checkCancellation()
        try await muxer.core.installAppBundle(bundleId: bundleIdentifier, appName: staged.name)
        self.staged = nil
    }

    public func disconnect() async {
        guard !busy else { return }
        connectedUDID = nil
        staged = nil
        try? await muxer.core.stop()
        try? await muxer.emproxy.stop()
        _ = await muxer.network.stop()
    }
}
