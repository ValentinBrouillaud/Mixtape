import Foundation
import RenewalCore
import SideSign

public struct AnisetteIdentityState: Codable, Sendable {
    public var identifier: UUID
    public var adiBlob: Data?
    public init(identifier: UUID = UUID(), adiBlob: Data? = nil) {
        self.identifier = identifier
        self.adiBlob = adiBlob
    }
}

public struct AppleLoginResult: Sendable {
    public let sessionData: Data
    public let anisetteState: AnisetteIdentityState
    public let expiresAt: Date?
}

public enum AppleVerificationResponse: Sendable { case code(String), cancel }
public struct AppleVerificationChallenge: Sendable {
    public let retry: Bool
}

public enum RenewalAppleError: Error, Sendable {
    case invalidServer, loginRequired, authenticationFailed, cancelled, profileUnavailable
    case teamMismatch, deviceNotRegistered, appNotRegistered, certificateRequired
    case certificateUnavailable, certificateCreationFailed, profileRequestFailed
    case profileDoesNotAuthorizeApp, identityChanged, signingFailed, invalidWorkspace
}

public struct PreparedRenewalMaterials: Sendable {
    public let current: RenewalInstallation
    public let candidate: RenewalInstallation
    public let deviceIdentifier: String
    public let anisetteState: AnisetteIdentityState
    fileprivate let profiles: [ProvisioningProfile]
    fileprivate let keyStore: KeyStore
    fileprivate let team: Team
}

/// Diagnostics contain role labels and fixed statuses only. Validated identity
/// metadata remains in `installation` for the renewal safety checks, not logs.
public struct InstalledProfileInspection: Sendable {
    public let installation: RenewalInstallation?
    public let diagnostics: [String]
}

/// Apple authentication, profile generation and signing, without installation.
/// Never revokes certificates, removes apps, registers a different bundle ID,
/// changes app groups, or persists an Apple account password.
public actor AppleRenewalClient {
    public typealias VerificationHandler = @Sendable (AppleVerificationChallenge) async -> AppleVerificationResponse
    public typealias PersistAnisette = @Sendable (AnisetteIdentityState) async throws -> Void
    private let portal = DeveloperPortal(session: URLSession(configuration: .ephemeral))
    private let anisette: AnisetteDataManager
    private var identity: AnisetteIdentityState
    private var auth: AuthSession?
    private let persistAnisette: PersistAnisette

    public init(anisetteServerURL: URL, anisetteState: AnisetteIdentityState? = nil,
                persistAnisette: @escaping PersistAnisette) throws {
        guard anisetteServerURL.scheme == "https", anisetteServerURL.host != nil,
              anisetteServerURL.user == nil, anisetteServerURL.password == nil,
              anisetteServerURL.query == nil, anisetteServerURL.fragment == nil else {
            throw RenewalAppleError.invalidServer
        }
        SideSignLogging.setLogging(false)
        self.anisette = AnisetteDataManager(mode: .remote(server: anisetteServerURL))
        self.identity = anisetteState ?? AnisetteIdentityState()
        self.persistAnisette = persistAnisette
    }

    public func login(appleID: String, password: String,
                      verificationHandler: @escaping VerificationHandler) async throws -> AppleLoginResult {
        let fresh = try await freshAnisette()
        do {
            let result = try await portal.authenticate(
                appleID: appleID, password: password, anisetteData: fresh, xcodeVersion: "26.2",
                accountRepairHandler: { _, _ in .cancel },
                verificationHandler: { request in
                    switch request {
                    case .selectDeliveryMethod(let preferred, let phones):
                        if preferred == .trustedDevice { return .requestTrustedDevice }
                        guard let phone = phones.first else { return .cancel }
                        return preferred == .voice ? .requestVoice(phoneID: phone.id) : .requestSMS(phoneID: phone.id)
                    default:
                        switch await verificationHandler(AppleVerificationChallenge(retry: request.error != nil)) {
                        case .cancel: return .cancel
                        case .code(let code):
                            guard code.count == 6, code.allSatisfy(\.isNumber) else { return .cancel }
                            return .verificationCode(code)
                        }
                    }
                }
            )
            auth = result
            return AppleLoginResult(sessionData: try JSONEncoder().encode(result), anisetteState: identity,
                                    expiresAt: result.session.expirationDate)
        } catch is CancellationError {
            throw RenewalAppleError.cancelled
        } catch {
            // Upstream errors can contain Apple response payloads. Do not send
            // their descriptions to logs, analytics or a shareable diagnostic.
            throw RenewalAppleError.authenticationFailed
        }
    }

    public func restoreSession(_ data: Data) throws {
        guard data.count <= 1024 * 1024 else { throw RenewalAppleError.loginRequired }
        do { auth = try JSONDecoder().decode(AuthSession.self, from: data) }
        catch { throw RenewalAppleError.loginRequired }
    }

    public func prepare(current: RenewalInstallation, deviceUDID: String,
                        existingPKCS12: Data?, allowCertificateCreation: Bool = false,
                        persistNewPKCS12: @escaping @Sendable (Data) async throws -> Void) async throws -> PreparedRenewalMaterials {
        guard let auth else { throw RenewalAppleError.loginRequired }
        guard !auth.session.isExpired else { throw RenewalAppleError.loginRequired }
        var session = auth.session
        session.anisetteData = try await freshAnisette()
        let teams: [Team]
        do { teams = try await portal.fetchTeams(for: auth.account, session: session) }
        catch { throw RenewalAppleError.loginRequired }
        let matching = teams.filter { $0.identifier == current.app.identity.teamIdentifier }
        guard matching.count == 1, let team = matching.first else { throw RenewalAppleError.teamMismatch }

        let devices: [Device]
        let appIDs: [AppID]
        do {
            devices = try await portal.fetchDevices(for: team, types: .iPhone, session: session)
            appIDs = try await portal.fetchAppIDs(for: team, session: session)
        } catch { throw RenewalAppleError.profileRequestFailed }
        guard devices.contains(where: { $0.identifier.caseInsensitiveCompare(deviceUDID) == .orderedSame }) else {
            throw RenewalAppleError.deviceNotRegistered
        }
        var targets: [AppID] = []
        for old in current.profiles {
            let matches = appIDs.filter { $0.bundleIdentifier == old.identity.bundleIdentifier }
            guard matches.count == 1, let match = matches.first else { throw RenewalAppleError.appNotRegistered }
            targets.append(match)
        }

        let key: KeyStore
        if let existingPKCS12 {
            do { key = try KeyStore(p12Data: existingPKCS12) }
            catch { throw RenewalAppleError.certificateUnavailable }
            let certificates: [X509Certificate]
            do { certificates = try await portal.fetchCertificates(for: team, session: session) }
            catch { throw RenewalAppleError.certificateUnavailable }
            guard certificates.contains(where: { $0.serialNumberHex == key.certificate.serialNumberHex }) else {
                throw RenewalAppleError.certificateUnavailable
            }
        } else {
            guard allowCertificateCreation else { throw RenewalAppleError.certificateRequired }
            do { key = try await portal.addCertificate(machineName: "Mixtape", type: .development, to: team, session: session) }
            catch { throw RenewalAppleError.certificateCreationFailed }
            // Persist before any subsequent request; a failed profile request
            // must not lose the private key for a certificate already created.
            try await persistNewPKCS12(key.exportP12())
        }

        var profiles: [ProvisioningProfile] = []
        for appID in targets {
            try Task.checkCancellation()
            let profile: ProvisioningProfile
            do {
                profile = try await portal.downloadProvisioningProfile(
                    for: appID, isTeamProfile: true, deviceType: .iPhone, team: team, session: session
                )
            } catch { throw RenewalAppleError.profileRequestFailed }
            guard profile.certificates.contains(where: { $0.serialNumberHex == key.certificate.serialNumberHex }) else {
                throw RenewalAppleError.certificateUnavailable
            }
            profiles.append(profile)
        }
        let parsed = try zip(current.profiles, profiles).map { old, profile in
            let allowance = try Self.metadata(profile, bundleIdentifier: old.identity.bundleIdentifier)
            try Self.authorize(old.identity, by: allowance.identity)
            // The plan preserves used entitlements, not every unused allowance
            // in the old CMS. Receipt verification reads these same real rights.
            return RenewalProfile(identity: old.identity, identifier: allowance.identifier,
                expiresAt: allowance.expiresAt, deviceIdentifiers: allowance.deviceIdentifiers)
        }
        guard let main = parsed.first else { throw RenewalAppleError.profileUnavailable }
        let candidate = RenewalInstallation(app: main, extensions: Array(parsed.dropFirst()))
        try RenewalSafety.validate(current: current, candidate: candidate, deviceIdentifier: deviceUDID, now: Date())
        return PreparedRenewalMaterials(current: current, candidate: candidate, deviceIdentifier: deviceUDID,
                                        anisetteState: identity, profiles: profiles, keyStore: key, team: team)
    }

    public func signCopy(installedAppURL: URL, workspaceURL: URL,
                         materials: PreparedRenewalMaterials) async throws -> URL {
        guard installedAppURL.isFileURL, workspaceURL.isFileURL,
              !workspaceURL.standardizedFileURL.path.hasPrefix(installedAppURL.standardizedFileURL.path + "/") else {
            throw RenewalAppleError.invalidWorkspace
        }
        let actual = try Self.readInstalledProfiles(appURL: installedAppURL)
        let installedRights = try Self.signedRights(appURL: installedAppURL, installation: actual)
        guard actual == materials.current else { throw RenewalAppleError.identityChanged }
        try RenewalSafety.validate(current: actual, candidate: materials.candidate,
                                   deviceIdentifier: materials.deviceIdentifier, now: Date())
        try Task.checkCancellation()
        let destination = workspaceURL.appendingPathComponent(installedAppURL.lastPathComponent, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw RenewalAppleError.invalidWorkspace }
        try FileManager.default.createDirectory(at: workspaceURL, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: installedAppURL, to: destination)
        do {
            // Restrict cleanup to the copied bundle. Old framework signature
            // resources must not survive into the new signed installation.
            let urls = (FileManager.default.enumerator(at: destination, includingPropertiesForKeys: nil)?.allObjects as? [URL]) ?? []
            for url in urls.filter({ $0.lastPathComponent == "_CodeSignature" }).sorted(by: { $0.path.count > $1.path.count }) {
                try FileManager.default.removeItem(at: url)
            }
            let signer = AppBundleSigner(team: materials.team, keyStore: materials.keyStore)
            try await signer.signApp(at: destination, provisioningProfiles: materials.profiles)
            let signed = try Self.readInstalledProfiles(appURL: destination)
            guard signed == materials.candidate else { throw RenewalAppleError.identityChanged }
            try RenewalSafety.validateSignedRights(current: installedRights,
                candidate: Self.signedRights(appURL: destination, installation: signed))
            return destination
        } catch let error as RenewalAppleError { throw error }
        catch let error as RenewalSafetyError { throw error }
        catch { throw RenewalAppleError.signingFailed }
    }

    public nonisolated static func readInstalledProfiles(appURL: URL) throws -> RenewalInstallation {
        let evaluation = evaluateInstalledProfiles(appURL: appURL)
        if let failure = evaluation.failure { throw failure }
        guard let installation = evaluation.inspection.installation else {
            throw RenewalAppleError.profileUnavailable
        }
        return installation
    }

    public nonisolated static func inspectInstalledProfiles(appURL: URL) -> InstalledProfileInspection {
        evaluateInstalledProfiles(appURL: appURL).inspection
    }

    private nonisolated static func evaluateInstalledProfiles(appURL: URL)
        -> (inspection: InstalledProfileInspection, failure: RenewalAppleError?) {
        var diagnostics: [String] = []
        var failure: RenewalAppleError?
        func inspect(_ url: URL, role: String) -> RenewalProfile? {
            do {
                return try readProfile(at: url, role: role, diagnostics: &diagnostics)
            } catch let error as RenewalAppleError {
                if failure == nil { failure = error }
            } catch {
                if failure == nil { failure = .profileUnavailable }
            }
            return nil
        }

        let main = inspect(appURL, role: "main")
        let plugins = appURL.appendingPathComponent("PlugIns", isDirectory: true)
        var extensionURLs: [URL] = []
        var pluginsPresent = false
        var extensionCountKnown = false
        do {
            let values = try plugins.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else {
                diagnostics.append("extensionsDirectory: not_directory")
                throw RenewalAppleError.profileUnavailable
            }
            pluginsPresent = true
        } catch {
            let issue = error as NSError
            if issue.domain == NSCocoaErrorDomain &&
                (issue.code == CocoaError.Code.fileReadNoSuchFile.rawValue || issue.code == CocoaError.Code.fileNoSuchFile.rawValue) {
                diagnostics.append("extensionsDirectory: absent")
                extensionCountKnown = true
            } else {
                if !(error is RenewalAppleError) { diagnostics.append("extensionsDirectory: unreadable") }
                if failure == nil { failure = .profileUnavailable }
            }
        }
        if pluginsPresent {
            do {
                extensionURLs = try FileManager.default.contentsOfDirectory(at: plugins,
                    includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension.lowercased() == "appex" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                diagnostics.append("extensionsDirectory: readable")
                extensionCountKnown = true
            } catch {
                // A directory known to exist must never silently become an
                // empty extension inventory when its enumeration fails.
                diagnostics.append("extensionsDirectory: unreadable")
                if failure == nil { failure = .profileUnavailable }
            }
        }
        diagnostics.append("extensionCount: \(extensionCountKnown ? String(extensionURLs.count) : "unknown")")
        let extensions = extensionURLs.enumerated().compactMap { index, url in
            inspect(url, role: "extension[\(index)]")
        }
        let installation: RenewalInstallation?
        if failure == nil, let main, extensions.count == extensionURLs.count {
            installation = RenewalInstallation(app: main, extensions: extensions)
        } else {
            installation = nil
        }
        diagnostics.append("installedProfiles: \(installation == nil ? "unavailable" : "validated")")
        return (InstalledProfileInspection(installation: installation, diagnostics: diagnostics), failure)
    }

    private nonisolated static func readProfile(at bundleURL: URL, role: String,
        diagnostics: inout [String]) throws -> RenewalProfile {
        guard let bundle = Bundle(url: bundleURL), let id = bundle.bundleIdentifier else {
            diagnostics.append("\(role).bundleMetadata: unavailable")
            throw RenewalAppleError.profileUnavailable
        }
        diagnostics.append("\(role).bundleMetadata: readable")
        let url = bundleURL.appendingPathComponent("embedded.mobileprovision")
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else {
                diagnostics.append("\(role).profileFile: not_regular")
                throw RenewalAppleError.profileUnavailable
            }
            guard let size = values.fileSize, size > 0 && size <= 1024 * 1024 else {
                diagnostics.append("\(role).profileFile: empty_or_oversized")
                throw RenewalAppleError.profileUnavailable
            }
            diagnostics.append("\(role).profileFile: present")
        } catch let error as RenewalAppleError { throw error }
        catch {
            let issue = error as NSError
            let missing = issue.domain == NSCocoaErrorDomain &&
                (issue.code == CocoaError.Code.fileReadNoSuchFile.rawValue || issue.code == CocoaError.Code.fileNoSuchFile.rawValue)
            diagnostics.append("\(role).profileFile: \(missing ? "missing" : "inaccessible")")
            throw RenewalAppleError.profileUnavailable
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
            guard !data.isEmpty && data.count <= 1024 * 1024 else {
                diagnostics.append("\(role).profileRead: empty_or_oversized")
                throw RenewalAppleError.profileUnavailable
            }
            diagnostics.append("\(role).profileRead: readable")
        } catch let error as RenewalAppleError { throw error }
        catch {
            diagnostics.append("\(role).profileRead: unreadable")
            throw RenewalAppleError.profileUnavailable
        }
        let profile: ProvisioningProfile
        do {
            profile = try ProvisioningProfile(data: data)
            diagnostics.append("\(role).profileDecode: valid")
        } catch {
            diagnostics.append("\(role).profileDecode: failed")
            throw RenewalAppleError.profileUnavailable
        }
        let allowance: RenewalProfile
        do {
            allowance = try metadata(profile, bundleIdentifier: id)
            diagnostics.append("\(role).profileAuthorization: valid")
        } catch let error as RenewalAppleError {
            switch error {
            case .profileDoesNotAuthorizeApp:
                diagnostics.append("\(role).profileAuthorization: bundle_not_authorized")
            default:
                diagnostics.append("\(role).profileAuthorization: invalid_identity_metadata")
            }
            throw error
        }
        guard let app = AppBundle(fileURL: bundleURL) else {
            diagnostics.append("\(role).signedEntitlements: bundle_unreadable")
            throw RenewalAppleError.profileUnavailable
        }
        let rights = app.entitlements
        diagnostics.append("\(role).signedEntitlements: \(rights.isEmpty ? "xml_unavailable" : "xml_readable")")
        guard let signedAppID = rights["application-identifier"] as? String,
              let signedTeam = rights["com.apple.developer.team-identifier"] as? String else {
            diagnostics.append("\(role).signedIdentity: missing_fields")
            throw RenewalAppleError.identityChanged
        }
        guard signedAppID == allowance.identity.applicationIdentifierPrefix + "." + id,
              signedTeam == allowance.identity.teamIdentifier else {
            diagnostics.append("\(role).signedIdentity: mismatch")
            throw RenewalAppleError.identityChanged
        }
        diagnostics.append("\(role).signedIdentity: matches_profile")
        let identity = RenewalIdentity(bundleIdentifier: id, teamIdentifier: allowance.identity.teamIdentifier,
            applicationIdentifierPrefix: allowance.identity.applicationIdentifierPrefix,
            keychainGroups: rights["keychain-access-groups"] as? [String] ?? [],
            appGroups: rights["com.apple.security.application-groups"] as? [String] ?? [])
        do {
            try authorize(identity, by: allowance.identity)
            diagnostics.append("\(role).signedGroups: authorized")
        } catch {
            diagnostics.append("\(role).signedGroups: rejected")
            throw error
        }
        return RenewalProfile(identity: identity, identifier: allowance.identifier,
            expiresAt: allowance.expiresAt, deviceIdentifiers: allowance.deviceIdentifiers)
    }

    private nonisolated static func authorize(_ used: RenewalIdentity, by allowance: RenewalIdentity) throws {
        guard used.bundleIdentifier == allowance.bundleIdentifier,
              used.teamIdentifier == allowance.teamIdentifier,
              used.applicationIdentifierPrefix == allowance.applicationIdentifierPrefix,
              RenewalSafety.groupsAuthorized(used.keychainGroups, by: allowance.keychainGroups),
              RenewalSafety.groupsAuthorized(used.appGroups, by: allowance.appGroups) else {
            throw RenewalAppleError.identityChanged
        }
    }

    private nonisolated static func signedRights(appURL: URL, installation: RenewalInstallation) throws -> [RenewalIdentity] {
        guard let app = AppBundle(fileURL: appURL) else { throw RenewalAppleError.profileUnavailable }
        let bundles = [app] + Array(app.appExtensions)
        guard bundles.count == installation.profiles.count else { throw RenewalAppleError.identityChanged }
        return try installation.profiles.map { profile in
            let identity = profile.identity
            guard let bundle = bundles.first(where: { $0.bundleIdentifier == identity.bundleIdentifier }) else {
                throw RenewalAppleError.identityChanged
            }
            let rights = bundle.entitlements
            guard rights["application-identifier"] as? String == identity.applicationIdentifierPrefix + "." + identity.bundleIdentifier,
                  rights["com.apple.developer.team-identifier"] as? String == identity.teamIdentifier else {
                throw RenewalAppleError.identityChanged
            }
            return RenewalIdentity(bundleIdentifier: identity.bundleIdentifier, teamIdentifier: identity.teamIdentifier,
                applicationIdentifierPrefix: identity.applicationIdentifierPrefix,
                keychainGroups: rights["keychain-access-groups"] as? [String] ?? [],
                appGroups: rights["com.apple.security.application-groups"] as? [String] ?? [])
        }
    }

    private nonisolated static func metadata(_ profile: ProvisioningProfile, bundleIdentifier: String) throws -> RenewalProfile {
        let allowed = profile.bundleIdentifier
        guard allowed == "*" || allowed == bundleIdentifier || (allowed.hasSuffix(".*") && bundleIdentifier.hasPrefix(String(allowed.dropLast()))) else {
            throw RenewalAppleError.profileDoesNotAuthorizeApp
        }
        guard let appID = profile.entitlements["application-identifier"] as? String,
              let prefix = appID.split(separator: ".").first else { throw RenewalAppleError.profileUnavailable }
        let identity = RenewalIdentity(bundleIdentifier: bundleIdentifier, teamIdentifier: profile.teamIdentifier,
                                       applicationIdentifierPrefix: String(prefix),
                                       keychainGroups: (profile.entitlements["keychain-access-groups"] as? [String]) ?? [],
                                       appGroups: (profile.entitlements["com.apple.security.application-groups"] as? [String]) ?? [])
        return RenewalProfile(identity: identity, identifier: profile.uuid.uuidString, expiresAt: profile.expirationDate,
                              deviceIdentifiers: profile.deviceIDs)
    }

    public nonisolated static func sessionExpiration(from data: Data) throws -> Date? {
        guard data.count <= 1024 * 1024 else { throw RenewalAppleError.loginRequired }
        return try JSONDecoder().decode(AuthSession.self, from: data).session.expirationDate
    }

    private func freshAnisette() async throws -> AnisetteData {
        do {
            let result = try await anisette.fetchAnisetteData(identifier: identity.identifier, existingAdiBlob: identity.adiBlob)
            if let blob = result.newAdiBlob { identity.adiBlob = blob }
            try await persistAnisette(identity)
            return result.data
        } catch { throw RenewalAppleError.authenticationFailed }
    }
}
