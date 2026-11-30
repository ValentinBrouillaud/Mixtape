import Foundation

/// Wall-clock deadlines remain meaningful if iOS briefly suspends the process.
/// An end-of-track timer takes precedence over repeat and automatic queue advance.
nonisolated struct MixtapeSleepTimerPlan: Equatable, Sendable {
    enum Mode: Equatable, Sendable { case deadline(Date), endOfTrack }
    let mode: Mode
    let fadesOut: Bool

    static func minutes(_ minutes: Int, startingAt date: Date, fadesOut: Bool) -> Self {
        .init(mode: .deadline(date.addingTimeInterval(Double(min(240, max(1, minutes))) * 60)), fadesOut: fadesOut)
    }

    func remaining(at date: Date) -> TimeInterval? {
        guard case let .deadline(deadline) = mode else { return nil }
        let value = deadline.timeIntervalSince(date)
        return value.isFinite ? max(0, value) : 0
    }

    func shouldPause(at date: Date, trackEnded: Bool = false) -> Bool {
        switch mode {
        case .deadline: remaining(at: date) == 0
        case .endOfTrack: trackEnded
        }
    }

    func gain(at date: Date, trackRemaining: TimeInterval?) -> Double {
        guard fadesOut else { return 1 }
        let remaining: TimeInterval?
        switch mode {
        case .deadline: remaining = self.remaining(at: date)
        case .endOfTrack: remaining = trackRemaining
        }
        guard let remaining, remaining.isFinite else { return 1 }
        return min(1, max(0, remaining / 10))
    }
}

/// Gentle edges, not an overlapping crossfade or loudness normalization.
nonisolated enum MixtapeSoftPlaybackEnvelope {
    static func gain(position: TimeInterval, duration: TimeInterval, hasFollowingTrack: Bool,
                     fadeDuration: TimeInterval = 1.5) -> Double {
        guard position.isFinite, duration.isFinite, fadeDuration.isFinite,
              fadeDuration > 0, duration > fadeDuration * 2 else { return 1 }
        let fadeIn = min(1, max(0, position / fadeDuration))
        let fadeOut = hasFollowingTrack ? min(1, max(0, (duration - position) / fadeDuration)) : 1
        return min(fadeIn, fadeOut)
    }
}

/// A one-step undo never rewinds a track that has advanced or overwrites later edits.
nonisolated struct MixtapeQueueUndo<Track: Codable & Sendable>: Sendable {
    private let previous: PlaybackQueue<Track>
    private let expectedIDs: [UUID]
    private let expectedCurrentID: UUID?

    init(previous: PlaybackQueue<Track>, after: PlaybackQueue<Track>) {
        self.previous = previous
        expectedIDs = after.entries.map(\.id)
        expectedCurrentID = after.current?.id
    }

    func canRestore(_ queue: PlaybackQueue<Track>) -> Bool {
        queue.entries.map(\.id) == expectedIDs && queue.current?.id == expectedCurrentID
    }

    func restore(_ queue: PlaybackQueue<Track>) -> PlaybackQueue<Track>? {
        guard canRestore(queue) else { return nil }
        var result = previous
        if let current = queue.current { result.updateCurrent(current.track) }
        return result
    }
}

nonisolated enum MixtapePreparedStreamPolicy {
    static func isReusable(videoID: String, requestedID: String, quality: String, requestedQuality: String,
                           createdAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        return videoID == requestedID && quality == requestedQuality && age.isFinite && age >= 0 && age < 90
    }
}
