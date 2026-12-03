import Foundation

public struct RenewalActivity: Codable, Equatable, Sendable {
    public let isPlaying: Bool
    public let isDownloading: Bool
    public let isRenewalInProgress: Bool

    public init(isPlaying: Bool, isDownloading: Bool, isRenewalInProgress: Bool) {
        self.isPlaying = isPlaying
        self.isDownloading = isDownloading
        self.isRenewalInProgress = isRenewalInProgress
    }
}

public enum RenewalScheduleBlock: String, Codable, Sendable {
    case playbackActive, downloadsActive, renewalInProgress, expired
}

public enum RenewalScheduleDecision: Codable, Equatable, Sendable {
    case renewNow
    case wait(until: Date)
    case blocked(RenewalScheduleBlock)
    case unavailable
}

public enum RenewalSchedule {
    public static let anticipationInterval: TimeInterval = 3 * 24 * 60 * 60

    /// This is eligibility, not a promise that iOS will grant background time.
    /// The extension that expires first determines the next attempt window.
    public static func decision(for installation: RenewalInstallation, now: Date,
                                activity: RenewalActivity) -> RenewalScheduleDecision {
        guard now.timeIntervalSinceReferenceDate.isFinite,
              (try? RenewalSafety.profileMap(installation)) != nil else { return .unavailable }
        let expiration = installation.earliestExpiration
        guard expiration > now else { return .blocked(.expired) }
        let eligibleAt = expiration.addingTimeInterval(-anticipationInterval)
        guard eligibleAt <= now else { return .wait(until: eligibleAt) }
        if activity.isRenewalInProgress { return .blocked(.renewalInProgress) }
        if activity.isPlaying { return .blocked(.playbackActive) }
        if activity.isDownloading { return .blocked(.downloadsActive) }
        return .renewNow
    }
}
