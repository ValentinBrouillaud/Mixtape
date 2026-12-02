import Foundation

/// Identifiers observed in the installed app, not the original repository IDs.
public struct RenewalIdentity: Codable, Equatable, Sendable {
    public let bundleIdentifier: String
    public let teamIdentifier: String
    public let applicationIdentifierPrefix: String
    public let keychainGroups: [String]
    public let appGroups: [String]

    public init(bundleIdentifier: String, teamIdentifier: String, applicationIdentifierPrefix: String,
                keychainGroups: [String], appGroups: [String]) {
        self.bundleIdentifier = bundleIdentifier
        self.teamIdentifier = teamIdentifier
        self.applicationIdentifierPrefix = applicationIdentifierPrefix
        self.keychainGroups = keychainGroups
        self.appGroups = appGroups
    }
}

/// Bounded, parsed profile metadata. This value does not verify CMS signatures
/// or grant entitlements; the signing/installation engine remains responsible.
public struct RenewalProfile: Codable, Equatable, Sendable {
    public let identity: RenewalIdentity
    public let identifier: String
    public let expiresAt: Date
    public let deviceIdentifiers: [String]

    public init(identity: RenewalIdentity, identifier: String, expiresAt: Date, deviceIdentifiers: [String]) {
        self.identity = identity
        self.identifier = identifier
        self.expiresAt = expiresAt
        self.deviceIdentifiers = deviceIdentifiers
    }
}

public struct RenewalInstallation: Codable, Equatable, Sendable {
    public let app: RenewalProfile
    public let extensions: [RenewalProfile]

    public init(app: RenewalProfile, extensions: [RenewalProfile]) {
        self.app = app
        self.extensions = extensions
    }

    public var profiles: [RenewalProfile] { [app] + extensions }
    public var earliestExpiration: Date { profiles.map(\.expiresAt).min() ?? app.expiresAt }
}
