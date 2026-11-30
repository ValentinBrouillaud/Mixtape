import Foundation
import XCTest
@testable import NativeAudioTransport

final class TimedLyricsTests: XCTestCase {
    func testFractionsMultipleTagsAndSorting() throws {
        let lines = try MixtapeTimedLyrics.parse("[00:20.1]Fin\n[00:01.25][00:10.003]Refrain")
        XCTAssertEqual(lines.map(\.time), [1.25, 10.003, 20.1])
        XCTAssertEqual(lines.map(\.text), ["Refrain", "Refrain", "Fin"])
    }
    func testGlobalOffsetAndSimultaneousCaptions() throws {
        let lines = try MixtapeTimedLyrics.parse("[offset:-500]\n[00:00.2]Début\n[00:05]A\n[00:05]B")
        XCTAssertEqual(lines[0].time, 0)
        XCTAssertEqual(lines[1].time, 4.5)
        XCTAssertEqual(lines[1].text, "A\nB")
    }
    func testActiveLineBeforeFirstDuringPlaybackAndAfterSeek() throws {
        let lines = try MixtapeTimedLyrics.parse("[00:05]A\n[00:10]B")
        XCTAssertNil(MixtapeTimedLyrics.activeIndex(in: lines, position: 0))
        XCTAssertEqual(MixtapeTimedLyrics.activeIndex(in: lines, position: 10), 1)
        XCTAssertEqual(MixtapeTimedLyrics.activeIndex(in: lines, position: 7), 0)
        XCTAssertNil(MixtapeTimedLyrics.activeIndex(in: lines, position: .nan))
    }
    func testPlainTextAndMalformedTimestampDoNotInventTiming() {
        XCTAssertThrowsError(try MixtapeTimedLyrics.parse("Paroles sans horodatage"))
        XCTAssertThrowsError(try MixtapeTimedLyrics.parse("[00:99]Invalide"))
        XCTAssertThrowsError(try MixtapeTimedLyrics.parse(String(repeating: "a", count: MixtapeTimedLyrics.maximumBytes + 1)))
    }
}
