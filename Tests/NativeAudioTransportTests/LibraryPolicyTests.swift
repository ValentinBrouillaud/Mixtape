import XCTest
@testable import NativeAudioTransport

final class LibraryPolicyTests: XCTestCase {
    func testOnlinePlaybackPreservesTheFullQueueAndOrderIncludingUndownloadedTracks() {
        XCTAssertEqual(MixtapeLibraryPlaybackPolicy.playableIDs(["a", "b", "a", "c"], downloadedIDs: ["b"],
            downloadedOnly: false, networkAvailable: true), ["a", "b", "a", "c"])
    }

    func testKnownOfflineNetworkAndExplicitLocalModeSelectOnlyAvailableFiles() {
        XCTAssertEqual(MixtapeLibraryPlaybackPolicy.playableIDs(["a", "b", "c"], downloadedIDs: ["b"],
            downloadedOnly: false, networkAvailable: false), ["b"])
        XCTAssertEqual(MixtapeLibraryPlaybackPolicy.playableIDs(["a", "b", "c"], downloadedIDs: ["c"],
            downloadedOnly: true, networkAvailable: true), ["c"])
    }

    func testOfflinePlaybackDoesNotFallBackToStreamingWhenNoFileIsAvailable() {
        XCTAssertEqual(MixtapeLibraryPlaybackPolicy.playableIDs(["a"], downloadedIDs: [],
            downloadedOnly: false, networkAvailable: false), [])
    }

    func testSearchMatchesWordsAcrossTitleAndArtistIgnoringAccentsAndCase() {
        XCTAssertTrue(MixtapeLibraryText.matches("ETE nova", fields: ["Un été", "Nova"]))
        XCTAssertFalse(MixtapeLibraryText.matches("ete autre", fields: ["Un été", "Nova"]))
        XCTAssertTrue(MixtapeLibraryText.matches(" \n ", fields: []))
    }

    func testRediscoveryExcludesTheActualRecentHistoryAndDeduplicates() {
        XCTAssertEqual(MixtapeMixPolicy.rediscovery(availableIDs: ["a", "b", "a", "c", ""], recentIDs: ["b"]), ["a", "c"])
    }

    func testRediscoveryDoesNotPretendEmptySelectionContainsUnknownSongs() {
        XCTAssertEqual(MixtapeMixPolicy.rediscovery(availableIDs: ["a"], recentIDs: ["a"]), [])
        XCTAssertEqual(MixtapeMixPolicy.rediscovery(availableIDs: ["a"], recentIDs: [], limit: 0), [])
    }

    func testArtistMixUsesExactNormalizedArtistCreditsNotSubstringMatches() {
        let candidates: [MixtapeMixPolicy.Candidate] = [
            .init(id: "one", artists: ["Écho"]), .init(id: "two", artists: ["Echoes"]),
            .init(id: "three", artists: ["Other", "ECHO"]), .init(id: "one", artists: ["Echo"])
        ]
        XCTAssertEqual(MixtapeMixPolicy.artists(candidates: candidates, preferredArtists: ["echo"]), ["one", "three"])
        XCTAssertEqual(MixtapeMixPolicy.artists(candidates: candidates, preferredArtists: []), [])
    }
}
