import Foundation
import Testing
@testable import RenewalCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let device = "TEST-DEVICE-1234"
private let previousLaunch = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
private let nextLaunch = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

private func profile(_ widget: Bool = false, renewed: Bool = false,
                     team: String = "ABCDEF1234", prefix: String = "ABCDEF1234",
                     appGroups: [String] = ["group.com.example.mixtape"],
                     keychain: [String] = ["ABCDEF1234.com.example.mixtape"],
                     devices: [String] = [device], bundle: String? = nil) -> RenewalProfile {
    let id = bundle ?? (widget ? "com.example.mixtape.widgets.SIGNED" : "com.example.mixtape.SIGNED")
    let uuid = renewed ? (widget ? "44444444-4444-4444-4444-444444444444" : "33333333-3333-3333-3333-333333333333")
                       : (widget ? "22222222-2222-2222-2222-222222222222" : "11111111-1111-1111-1111-111111111111")
    return RenewalProfile(identity: RenewalIdentity(bundleIdentifier: id, teamIdentifier: team,
        applicationIdentifierPrefix: prefix, keychainGroups: keychain, appGroups: appGroups),
        identifier: uuid, expiresAt: now.addingTimeInterval(renewed ? 7 * 86400 : 2 * 86400), deviceIdentifiers: devices)
}

private func installation(renewed: Bool = false) -> RenewalInstallation {
    RenewalInstallation(app: profile(renewed: renewed), extensions: [profile(true, renewed: renewed)])
}

@Test func acceptsGenuineExtensionPreservingSignedBundleSuffix() throws {
    try RenewalSafety.validate(current: installation(), candidate: installation(renewed: true), deviceIdentifier: device, now: now)
}

@Test func rejectsChangingSideloadlyIdentityToRepositoryIdentity() {
    let candidate = RenewalInstallation(app: profile(renewed: true, bundle: "com.example.mixtape"),
                                         extensions: [profile(true, renewed: true)])
    #expect(throws: RenewalSafetyError.self) {
        try RenewalSafety.validate(current: installation(), candidate: candidate, deviceIdentifier: device, now: now)
    }
}

@Test func rejectsDroppingWidget() {
    #expect(throws: RenewalSafetyError.extensionSetChanged) {
        try RenewalSafety.validate(current: installation(), candidate: RenewalInstallation(app: profile(renewed: true), extensions: []),
                                   deviceIdentifier: device, now: now)
    }
}

@Test func rejectsChangingTeamOrKeychainPrefix() {
    let team = RenewalInstallation(app: profile(renewed: true, team: "OTHER12345"),
        extensions: [profile(true, renewed: true, team: "OTHER12345")])
    #expect(throws: RenewalSafetyError.teamChanged("com.example.mixtape.SIGNED")) {
        try RenewalSafety.validate(current: installation(), candidate: team, deviceIdentifier: device, now: now)
    }
    let prefix = RenewalInstallation(app: profile(renewed: true, prefix: "OTHER12345", keychain: []),
        extensions: [profile(true, renewed: true, prefix: "OTHER12345", keychain: [])])
    #expect(throws: RenewalSafetyError.applicationIdentifierPrefixChanged("com.example.mixtape.SIGNED")) {
        try RenewalSafety.validate(current: installation(), candidate: prefix, deviceIdentifier: device, now: now)
    }
}

@Test func rejectsLosingAppGroupOrKeychainAccess() {
    for app in [profile(renewed: true, appGroups: []), profile(renewed: true, keychain: [])] {
        #expect(throws: RenewalSafetyError.self) {
            try RenewalSafety.validate(current: installation(),
                candidate: RenewalInstallation(app: app, extensions: [profile(true, renewed: true)]), deviceIdentifier: device, now: now)
        }
    }
}

@Test func rejectsSameProfileEvenIfSigningSucceeded() {
    #expect(throws: RenewalSafetyError.expirationNotExtended("com.example.mixtape.SIGNED")) {
        try RenewalSafety.validate(current: installation(), candidate: installation(), deviceIdentifier: device, now: now)
    }
}

@Test func rejectsWrongDevice() {
    #expect(throws: RenewalSafetyError.self) {
        try RenewalSafety.validate(current: installation(), candidate: installation(renewed: true), deviceIdentifier: "ANOTHER-DEVICE", now: now)
    }
}

@Test func rejectsDuplicateBundles() {
    let p = profile(renewed: true)
    #expect(throws: RenewalSafetyError.self) {
        try RenewalSafety.validate(current: installation(), candidate: RenewalInstallation(app: p, extensions: [p]), deviceIdentifier: device, now: now)
    }
}

@Test func doesNotTreatStagingAsSuccessfulInstallation() throws {
    let pending = try RenewalPendingInstallation(current: installation(), candidate: installation(renewed: true),
        deviceIdentifier: device, createdAt: now, launchIdentifier: previousLaunch)
    #expect(throws: RenewalReceiptError.sameLaunch) {
        try RenewalReceipt.verify(pending: pending, installed: installation(renewed: true), now: now, launchIdentifier: previousLaunch)
    }
    #expect(throws: RenewalReceiptError.self) {
        try RenewalReceipt.verify(pending: pending, installed: installation(), now: now, launchIdentifier: nextLaunch)
    }
}

@Test func confirmsSuccessOnlyFromAllInstalledProfilesAfterRelaunch() throws {
    let pending = try RenewalPendingInstallation(current: installation(), candidate: installation(renewed: true),
        deviceIdentifier: device, createdAt: now, launchIdentifier: previousLaunch)
    let saved = try JSONEncoder().encode(pending)
    let recovered = try JSONDecoder().decode(RenewalPendingInstallation.self, from: saved)
    let receipt = try RenewalReceipt.verify(pending: recovered, installed: installation(renewed: true), now: now,
                                            launchIdentifier: nextLaunch)
    #expect(receipt.installation == installation(renewed: true))
}

@Test func defersAutomaticInstallationDuringMusicAndDownloads() {
    #expect(RenewalSchedule.decision(for: installation(), now: now,
        activity: RenewalActivity(isPlaying: true, isDownloading: false, isRenewalInProgress: false)) == .blocked(.playbackActive))
    #expect(RenewalSchedule.decision(for: installation(), now: now,
        activity: RenewalActivity(isPlaying: false, isDownloading: true, isRenewalInProgress: false)) == .blocked(.downloadsActive))
    #expect(RenewalSchedule.decision(for: installation(), now: now,
        activity: RenewalActivity(isPlaying: false, isDownloading: false, isRenewalInProgress: true)) == .blocked(.renewalInProgress))
}

@Test func schedulesBeforeEarliestExpirationAndDoesNotRenewEveryLaunch() {
    let idle = RenewalActivity(isPlaying: false, isDownloading: false, isRenewalInProgress: false)
    #expect(RenewalSchedule.decision(for: installation(), now: now, activity: idle) == .renewNow)
    #expect(RenewalSchedule.decision(for: installation(renewed: true), now: now, activity: idle)
        == .wait(until: now.addingTimeInterval(4 * 86400)))
    #expect(RenewalSchedule.decision(for: installation(), now: now.addingTimeInterval(3 * 86400), activity: idle) == .blocked(.expired))
}

@Test func signatureRightsMayNotLoseSharedGroupsDespiteValidProfileMetadata() {
    let old = installation().profiles.map(\.identity)
    var changed = old
    changed[0] = profile(appGroups: []).identity
    #expect(throws: RenewalSafetyError.appGroupRemoved(old[0].bundleIdentifier)) {
        try RenewalSafety.validateSignedRights(current: old, candidate: changed)
    }
}

@Test func legacyKeychainPrefixMustNotBeRewrittenToTeamIdentifier() {
    let old = RenewalIdentity(bundleIdentifier: "com.example.mixtape", teamIdentifier: "ABCDEF1234",
        applicationIdentifierPrefix: "LEGACY1234", keychainGroups: ["LEGACY1234.com.example.mixtape"], appGroups: [])
    let rewritten = RenewalIdentity(bundleIdentifier: old.bundleIdentifier, teamIdentifier: old.teamIdentifier,
        applicationIdentifierPrefix: old.applicationIdentifierPrefix,
        keychainGroups: ["ABCDEF1234.com.example.mixtape"], appGroups: [])
    #expect(throws: RenewalSafetyError.keychainGroupRemoved(old.bundleIdentifier)) {
        try RenewalSafety.validateSignedRights(current: [old], candidate: [rewritten])
    }
}

@Test func signatureRightsRequireEveryWidgetAndRejectDuplicateBundleClaims() {
    let rights = installation().profiles.map(\.identity)
    #expect(throws: RenewalSafetyError.extensionSetChanged) {
        try RenewalSafety.validateSignedRights(current: rights, candidate: [rights[0]])
    }
    #expect(throws: RenewalSafetyError.duplicateBundleIdentifier(rights[0].bundleIdentifier)) {
        try RenewalSafety.validateSignedRights(current: rights, candidate: rights + [rights[0]])
    }
}

@Test func preservesInstalledRightsForBothActualExecutableSignatures() throws {
    let rights = installation().profiles.map(\.identity)
    try RenewalSafety.validateSignedRights(current: rights, candidate: Array(rights.reversed()))
}

@Test func profileWildcardAuthorizesInstalledSpecificKeychainGroup() {
    #expect(RenewalSafety.groupsAuthorized(["ABCDEF1234.com.example.mixtape"], by: ["ABCDEF1234.*"]))
    #expect(!RenewalSafety.groupsAuthorized(["OTHER12345.com.example.mixtape"], by: ["ABCDEF1234.*"]))
}

@Test func groupAuthorizationIsNotSubstringOrPartialWildcardMatching() {
    #expect(!RenewalSafety.groupsAuthorized(["group.com.example.other"], by: ["group.com.example.mixtape"]))
    #expect(!RenewalSafety.groupsAuthorized(["group.com.example.mixtape"], by: ["group.com.exam*"]))
    #expect(!RenewalSafety.groupsAuthorized(["ABCDEF1234.*"], by: ["ABCDEF1234.com.example.mixtape"]))
}
