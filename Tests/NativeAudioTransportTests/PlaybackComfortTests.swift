import Foundation
import XCTest
@testable import NativeAudioTransport

final class PlaybackComfortTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

    func testDeadlineUsesWallClockAndStopsAfterSuspension() {
        let timer = MixtapeSleepTimerPlan.minutes(15, startingAt: start, fadesOut: false)
        XCTAssertEqual(timer.remaining(at: start), 900)
        XCTAssertFalse(timer.shouldPause(at: start.addingTimeInterval(899)))
        XCTAssertTrue(timer.shouldPause(at: start.addingTimeInterval(901)))
        XCTAssertEqual(timer.remaining(at: start.addingTimeInterval(3_600)), 0)
    }

    func testDeadlineIsNotTriggeredByAnEarlierTrackEnd() {
        let timer = MixtapeSleepTimerPlan.minutes(30, startingAt: start, fadesOut: true)
        XCTAssertFalse(timer.shouldPause(at: start.addingTimeInterval(120), trackEnded: true))
        XCTAssertTrue(timer.shouldPause(at: start.addingTimeInterval(1_800), trackEnded: false))
    }

    func testEndOfTrackStopsOnlyOnCompletionAndHasNoWallClockDeadline() {
        let timer = MixtapeSleepTimerPlan(mode: .endOfTrack, fadesOut: false)
        XCTAssertNil(timer.remaining(at: start))
        XCTAssertFalse(timer.shouldPause(at: start.addingTimeInterval(9_999)))
        XCTAssertTrue(timer.shouldPause(at: start, trackEnded: true))
    }

    func testTimerFadesOnlyDuringFinalTenSecondsWithoutChangingTheUserVolume() {
        let timer = MixtapeSleepTimerPlan.minutes(15, startingAt: start, fadesOut: true)
        XCTAssertEqual(timer.gain(at: start.addingTimeInterval(880), trackRemaining: nil), 1)
        XCTAssertEqual(timer.gain(at: start.addingTimeInterval(895), trackRemaining: nil), 0.5)
        XCTAssertEqual(timer.gain(at: start.addingTimeInterval(900), trackRemaining: nil), 0)
    }

    func testEndTimerDoesNotInventRemainingTimeForUnknownMediaDuration() {
        let timer = MixtapeSleepTimerPlan(mode: .endOfTrack, fadesOut: true)
        XCTAssertEqual(timer.gain(at: start, trackRemaining: nil), 1)
        XCTAssertEqual(timer.gain(at: start, trackRemaining: .nan), 1)
        XCTAssertEqual(timer.gain(at: start, trackRemaining: 3), 0.3)
    }

    func testDisablingTimerFadeKeepsFullGainUntilPause() {
        let timer = MixtapeSleepTimerPlan.minutes(15, startingAt: start, fadesOut: false)
        XCTAssertEqual(timer.gain(at: start.addingTimeInterval(899), trackRemaining: 1), 1)
    }

    func testSoftTransitionsLeaveTheMiddleAndTheFinalUnqueuedEndingUnchanged() {
        XCTAssertEqual(MixtapeSoftPlaybackEnvelope.gain(position: 0, duration: 120, hasFollowingTrack: true), 0)
        XCTAssertEqual(MixtapeSoftPlaybackEnvelope.gain(position: 0.75, duration: 120, hasFollowingTrack: true), 0.5)
        XCTAssertEqual(MixtapeSoftPlaybackEnvelope.gain(position: 60, duration: 120, hasFollowingTrack: true), 1)
        XCTAssertEqual(MixtapeSoftPlaybackEnvelope.gain(position: 119.25, duration: 120, hasFollowingTrack: true), 0.5)
        XCTAssertEqual(MixtapeSoftPlaybackEnvelope.gain(position: 119.25, duration: 120, hasFollowingTrack: false), 1)
    }

    func testSoftTransitionsRejectUnknownTimingAndTinyTracks() {
        for duration in [Double.nan, .infinity, 0, -1, 2] {
            XCTAssertEqual(MixtapeSoftPlaybackEnvelope.gain(position: 0, duration: duration, hasFollowingTrack: true), 1)
        }
    }

    func testUndoRestoresDuplicateOccurrencesAndTheCurrentIdentity() throws {
        var queue = PlaybackQueue<String>()
        queue.replace(with: ["current", "same", "same", "last"])
        let previous = queue
        queue.remove(ids: [queue.entries[1].id, queue.entries[3].id])
        let undo = MixtapeQueueUndo(previous: previous, after: queue)
        let restored = try XCTUnwrap(undo.restore(queue))
        XCTAssertEqual(restored.entries.map(\.id), previous.entries.map(\.id))
        XCTAssertEqual(restored.current?.id, queue.current?.id)
    }

    func testUndoClearDoesNotRewindPlaybackOrOverwriteANewerQueueEdit() {
        var queue = PlaybackQueue<String>()
        queue.replace(with: ["past", "current", "next"], startingAt: 1)
        let previous = queue
        queue.clearUpcoming()
        let undo = MixtapeQueueUndo(previous: previous, after: queue)
        XCTAssertTrue(undo.canRestore(queue))
        XCTAssertEqual(undo.restore(queue)?.currentIndex, 1)
        queue.insert(["new addition"], placement: .end)
        XCTAssertFalse(undo.canRestore(queue))
        XCTAssertNil(undo.restore(queue))
    }

    func testUndoIsUnavailableAfterPlaybackAdvances() {
        var queue = PlaybackQueue<String>()
        queue.replace(with: ["current", "remove", "next"])
        let previous = queue
        queue.remove(ids: [queue.entries[1].id])
        let undo = MixtapeQueueUndo(previous: previous, after: queue)
        _ = queue.select(1)
        XCTAssertFalse(undo.canRestore(queue))
    }

    func testPreparedStreamMustMatchTrackQualityAndFreshness() {
        func reusable(id: String = "song", quality: String = "balanced", time: TimeInterval = 30) -> Bool {
            MixtapePreparedStreamPolicy.isReusable(videoID: "song", requestedID: id,
                quality: "balanced", requestedQuality: quality, createdAt: start,
                now: start.addingTimeInterval(time))
        }
        XCTAssertTrue(reusable())
        XCTAssertFalse(reusable(id: "other"))
        XCTAssertFalse(reusable(quality: "maximum"))
        XCTAssertFalse(reusable(time: 90))
        XCTAssertFalse(reusable(time: -1))
    }
}
