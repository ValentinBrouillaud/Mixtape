import Foundation

public enum RenewalSafetyError: Error, Codable, Equatable, Sendable {
    case invalidClock
    case invalidDeviceIdentifier
    case invalidBundleIdentifier(String)
    case invalidTeamIdentifier(String)
    case invalidApplicationIdentifierPrefix(String)
    case invalidProfileIdentifier(String)
    case invalidExpiration(String)
    case invalidKeychainGroup(String)
    case invalidAppGroup(String)
    case invalidProvisionedDeviceIdentifier(String)
    case duplicateBundleIdentifier(String)
    case duplicateKeychainGroup(String)
    case duplicateAppGroup(String)
    case duplicateDeviceIdentifier(String)
    case inconsistentInstallationTeam(String)
    case inconsistentInstallationPrefix(String)
    case applicationBundleChanged
    case extensionSetChanged
    case teamChanged(String)
    case applicationIdentifierPrefixChanged(String)
    case keychainGroupRemoved(String)
    case appGroupRemoved(String)
    case candidateExpired(String)
    case expirationNotExtended(String)
    case profileIdentifierUnchanged(String)
    case deviceNotProvisioned(String)
}

public enum RenewalSafety {
    /// Provisioning profiles may authorize a terminal wildcard while the
    /// executable uses a narrower group. Never treat a partial-name wildcard
    /// or a substring match as authority for another entitlement.
    public static func groupsAuthorized(_ required: [String], by allowed: [String]) -> Bool {
        required.allSatisfy { group in
            allowed.contains { grant in
                grant == group || (grant.hasSuffix(".*") && group.hasPrefix(String(grant.dropLast())))
            }
        }
    }

    /// Compare entitlements read from the actual executable signatures, not
    /// merely the larger allowance advertised by provisioning profiles.
    public static func validateSignedRights(current: [RenewalIdentity], candidate: [RenewalIdentity]) throws {
        var old: [String: RenewalIdentity] = [:]
        var new: [String: RenewalIdentity] = [:]
        for value in current {
            guard old.updateValue(value, forKey: value.bundleIdentifier) == nil else {
                throw RenewalSafetyError.duplicateBundleIdentifier(value.bundleIdentifier)
            }
        }
        for value in candidate {
            guard new.updateValue(value, forKey: value.bundleIdentifier) == nil else {
                throw RenewalSafetyError.duplicateBundleIdentifier(value.bundleIdentifier)
            }
        }
        guard !old.isEmpty, Set(old.keys) == Set(new.keys) else { throw RenewalSafetyError.extensionSetChanged }
        for (id, previous) in old {
            let proposed = new[id]!
            guard previous.teamIdentifier == proposed.teamIdentifier else { throw RenewalSafetyError.teamChanged(id) }
            guard previous.applicationIdentifierPrefix == proposed.applicationIdentifierPrefix else {
                throw RenewalSafetyError.applicationIdentifierPrefixChanged(id)
            }
            guard Set(previous.keychainGroups).isSubset(of: Set(proposed.keychainGroups)) else {
                throw RenewalSafetyError.keychainGroupRemoved(id)
            }
            guard Set(previous.appGroups).isSubset(of: Set(proposed.appGroups)) else {
                throw RenewalSafetyError.appGroupRemoved(id)
            }
        }
    }

    /// Validates metadata before signing or installing. Never changes bundle
    /// IDs, deletes the installed app, revokes certificates or grants rights.
    public static func validate(current: RenewalInstallation, candidate: RenewalInstallation,
                                deviceIdentifier: String, now: Date) throws {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw RenewalSafetyError.invalidClock }
        guard validDevice(deviceIdentifier) else { throw RenewalSafetyError.invalidDeviceIdentifier }
        let previous = try profileMap(current)
        let proposed = try profileMap(candidate)
        guard current.app.identity.bundleIdentifier == candidate.app.identity.bundleIdentifier else {
            throw RenewalSafetyError.applicationBundleChanged
        }
        guard Set(previous.keys) == Set(proposed.keys) else { throw RenewalSafetyError.extensionSetChanged }
        let device = deviceIdentifier.lowercased()
        for id in previous.keys.sorted() {
            let old = previous[id]!
            let new = proposed[id]!
            guard old.identity.teamIdentifier == new.identity.teamIdentifier else {
                throw RenewalSafetyError.teamChanged(id)
            }
            guard old.identity.applicationIdentifierPrefix == new.identity.applicationIdentifierPrefix else {
                throw RenewalSafetyError.applicationIdentifierPrefixChanged(id)
            }
            guard Set(old.identity.keychainGroups).isSubset(of: Set(new.identity.keychainGroups)) else {
                throw RenewalSafetyError.keychainGroupRemoved(id)
            }
            guard Set(old.identity.appGroups).isSubset(of: Set(new.identity.appGroups)) else {
                throw RenewalSafetyError.appGroupRemoved(id)
            }
            guard new.expiresAt > now else { throw RenewalSafetyError.candidateExpired(id) }
            guard new.expiresAt > old.expiresAt else { throw RenewalSafetyError.expirationNotExtended(id) }
            guard UUID(uuidString: new.identifier) != UUID(uuidString: old.identifier) else {
                throw RenewalSafetyError.profileIdentifierUnchanged(id)
            }
            guard new.deviceIdentifiers.contains(where: { $0.lowercased() == device }) else {
                throw RenewalSafetyError.deviceNotProvisioned(id)
            }
        }
    }

    // A profile may legitimately be shared by different bundle IDs when its
    // application-identifier is a wildcard. Bundle IDs are the unique map keys;
    // do not reject a repeated profile UUID across distinct bundles.
    static func profileMap(_ installation: RenewalInstallation) throws -> [String: RenewalProfile] {
        var result: [String: RenewalProfile] = [:]
        for profile in installation.profiles {
            let identity = profile.identity
            let id = identity.bundleIdentifier
            guard validIdentifier(id), !id.contains("*") else { throw RenewalSafetyError.invalidBundleIdentifier(id) }
            guard result[id] == nil else { throw RenewalSafetyError.duplicateBundleIdentifier(id) }
            guard validPrefix(identity.teamIdentifier) else { throw RenewalSafetyError.invalidTeamIdentifier(id) }
            guard validPrefix(identity.applicationIdentifierPrefix) else {
                throw RenewalSafetyError.invalidApplicationIdentifierPrefix(id)
            }
            guard identity.teamIdentifier == installation.app.identity.teamIdentifier else {
                throw RenewalSafetyError.inconsistentInstallationTeam(id)
            }
            guard identity.applicationIdentifierPrefix == installation.app.identity.applicationIdentifierPrefix else {
                throw RenewalSafetyError.inconsistentInstallationPrefix(id)
            }
            guard UUID(uuidString: profile.identifier) != nil else { throw RenewalSafetyError.invalidProfileIdentifier(id) }
            guard profile.expiresAt.timeIntervalSinceReferenceDate.isFinite else { throw RenewalSafetyError.invalidExpiration(id) }
            guard Set(identity.keychainGroups).count == identity.keychainGroups.count else {
                throw RenewalSafetyError.duplicateKeychainGroup(id)
            }
            guard Set(identity.appGroups).count == identity.appGroups.count else { throw RenewalSafetyError.duplicateAppGroup(id) }
            guard identity.keychainGroups.allSatisfy({
                validIdentifier($0, allowWildcard: true) && $0.hasPrefix(identity.applicationIdentifierPrefix + ".")
            }) else { throw RenewalSafetyError.invalidKeychainGroup(id) }
            guard identity.appGroups.allSatisfy({ $0.hasPrefix("group.") && validIdentifier($0, allowWildcard: true) }) else {
                throw RenewalSafetyError.invalidAppGroup(id)
            }
            guard profile.deviceIdentifiers.allSatisfy(validDevice) else {
                throw RenewalSafetyError.invalidProvisionedDeviceIdentifier(id)
            }
            guard Set(profile.deviceIdentifiers.map { $0.lowercased() }).count == profile.deviceIdentifiers.count else {
                throw RenewalSafetyError.duplicateDeviceIdentifier(id)
            }
            result[id] = profile
        }
        return result
    }

    private static func validPrefix(_ value: String) -> Bool {
        value.utf8.count == 10 && value.utf8.allSatisfy { (65...90).contains($0) || (48...57).contains($0) }
    }

    private static func validDevice(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45
        }
    }

    private static func validIdentifier(_ value: String, allowWildcard: Bool = false) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard value.utf8.count <= 255, parts.count >= 2, parts.allSatisfy({ !$0.isEmpty }) else { return false }
        return parts.enumerated().allSatisfy { index, part in
            if allowWildcard && part == "*" { return index == parts.count - 1 }
            return part.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45
            }
        }
    }
}
