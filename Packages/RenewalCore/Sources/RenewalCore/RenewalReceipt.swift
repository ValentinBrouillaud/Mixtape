import Foundation

public enum RenewalProcess {
    /// New for each process launch; persisted only as part of the pending intent.
    public static let launchIdentifier = UUID()
}

public struct RenewalPendingInstallation: Codable, Equatable, Sendable {
    public let operationIdentifier: UUID
    public let current: RenewalInstallation
    public let candidate: RenewalInstallation
    public let deviceIdentifier: String
    public let createdAt: Date
    public let launchIdentifier: UUID

    public init(current: RenewalInstallation, candidate: RenewalInstallation, deviceIdentifier: String,
                createdAt: Date, launchIdentifier: UUID = RenewalProcess.launchIdentifier) throws {
        try RenewalSafety.validate(current: current, candidate: candidate, deviceIdentifier: deviceIdentifier, now: createdAt)
        self.operationIdentifier = UUID()
        self.current = current
        self.candidate = candidate
        self.deviceIdentifier = deviceIdentifier
        self.createdAt = createdAt
        self.launchIdentifier = launchIdentifier
    }
}

public enum RenewalReceiptError: Error, Codable, Equatable, Sendable {
    case sameLaunch
    case invalidVerificationDate
    case expectedProfileNotInstalled(String)
}

public struct RenewalVerificationReceipt: Codable, Equatable, Sendable {
    public let operationIdentifier: UUID
    public let verifiedAt: Date
    public let installation: RenewalInstallation

    // Successful receipts can only be obtained through verification, or decoded
    // as historical records. A decoded record is not an installation authority.
    fileprivate init(operationIdentifier: UUID, verifiedAt: Date, installation: RenewalInstallation) {
        self.operationIdentifier = operationIdentifier
        self.verifiedAt = verifiedAt
        self.installation = installation
    }
}

public enum RenewalReceipt {
    /// Call with metadata freshly read from installed bundles after relaunch,
    /// never with a staged IPA or a signing engine's proposed profiles.
    public static func verify(pending: RenewalPendingInstallation, installed: RenewalInstallation, now: Date,
                              launchIdentifier: UUID = RenewalProcess.launchIdentifier) throws -> RenewalVerificationReceipt {
        guard launchIdentifier != pending.launchIdentifier else { throw RenewalReceiptError.sameLaunch }
        guard now.timeIntervalSinceReferenceDate.isFinite,
              pending.createdAt.timeIntervalSinceReferenceDate.isFinite,
              now >= pending.createdAt else { throw RenewalReceiptError.invalidVerificationDate }
        // Decoding a journal bypasses its throwing initializer. Revalidate it.
        try RenewalSafety.validate(current: pending.current, candidate: pending.candidate,
                                   deviceIdentifier: pending.deviceIdentifier, now: pending.createdAt)
        let expected = try RenewalSafety.profileMap(pending.candidate)
        let actual = try RenewalSafety.profileMap(installed)
        guard installed.app.identity.bundleIdentifier == pending.candidate.app.identity.bundleIdentifier,
              Set(expected.keys) == Set(actual.keys) else {
            throw RenewalReceiptError.expectedProfileNotInstalled(pending.candidate.app.identity.bundleIdentifier)
        }
        for id in expected.keys.sorted() {
            let wanted = expected[id]!
            let found = actual[id]!
            guard UUID(uuidString: wanted.identifier) == UUID(uuidString: found.identifier),
                  wanted.expiresAt == found.expiresAt,
                  wanted.identity.teamIdentifier == found.identity.teamIdentifier,
                  wanted.identity.applicationIdentifierPrefix == found.identity.applicationIdentifierPrefix,
                  Set(wanted.identity.keychainGroups) == Set(found.identity.keychainGroups),
                  Set(wanted.identity.appGroups) == Set(found.identity.appGroups),
                  Set(wanted.deviceIdentifiers.map { $0.lowercased() }) == Set(found.deviceIdentifiers.map { $0.lowercased() }) else {
                throw RenewalReceiptError.expectedProfileNotInstalled(id)
            }
        }
        try RenewalSafety.validate(current: pending.current, candidate: installed,
                                   deviceIdentifier: pending.deviceIdentifier, now: now)
        return RenewalVerificationReceipt(operationIdentifier: pending.operationIdentifier, verifiedAt: now, installation: installed)
    }
}
