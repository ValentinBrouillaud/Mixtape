import Foundation
import XCTest
@testable import NativeAudioTransport

final class BackupArchiveTests: XCTestCase {
    private func archive() -> MixtapeBackupArchive {
        let song = MixtapeBackupSong(videoID: "track-1", title: "Titre",
            artists: [.init(id: "", name: "Artiste")], duration: 120, artworkURL: URL(string: "https://i.ytimg.com/vi/track-1/hqdefault.jpg"))
        return .init(createdAt: Date(timeIntervalSince1970: 1000),
            playlists: [.init(id: UUID(), name: "Favoris", songs: [song], createdAt: Date(timeIntervalSince1970: 900), isPinned: true)],
            history: [.init(song: song, playedAt: Date(timeIntervalSince1970: 950))],
            settings: ["mixtape.appearance.v47": "dark"])
    }

    func testBackupRoundTripsMetadataAndPins() throws {
        let value = archive()
        XCTAssertEqual(try MixtapeBackupArchive.decode(value.encoded()), value)
    }
    func testUnsupportedVersionIsRejected() {
        var value = archive(); value.schemaVersion = 99
        XCTAssertThrowsError(try value.encoded())
    }
    func testAccountKeysAndInvalidSettingValuesAreRejected() {
        var value = archive(); value.settings["account.info"] = "secret"
        XCTAssertThrowsError(try value.encoded())
        value = archive(); value.settings["mixtape.appearance.v47"] = "unknown"
        XCTAssertThrowsError(try value.encoded())
    }
    func testMalformedTrackAndLocalArtworkAreRejected() {
        var value = archive(); value.playlists[0].songs[0].videoID = "../escape"
        XCTAssertThrowsError(try value.encoded())
        value = archive(); value.playlists[0].songs[0].artworkURL = URL(fileURLWithPath: "/private/test")
        XCTAssertThrowsError(try value.encoded())
    }
    func testInvalidDurationsAreRejected() {
        var value = archive(); value.playlists[0].songs[0].duration = -.infinity
        XCTAssertThrowsError(try value.encoded())
    }
    func testOversizedInputAndExcessHistoryAreRejected() {
        XCTAssertThrowsError(try MixtapeBackupArchive.decode(Data(repeating: 32, count: MixtapeBackupArchive.maximumBytes + 1)))
        var value = archive(); value.history = Array(repeating: value.history[0], count: 101)
        XCTAssertThrowsError(try value.encoded())
    }
    func testRestoreMergePreservesExistingNamesAndIsIdempotent() {
        let saved = archive()
        var current = saved.playlists
        current[0].name = "Nom actuel"; current[0].isPinned = false
        let merged = saved.mergingPlaylists(into: current)
        XCTAssertEqual(merged[0].name, "Nom actuel")
        XCTAssertTrue(merged[0].isPinned)
        XCTAssertEqual(merged[0].songs.count, 1)
        XCTAssertEqual(saved.mergingPlaylists(into: merged), merged)
    }
    func testMergeAddsMissingTracksAndPlaylists() {
        var saved = archive()
        let current = saved.playlists
        var second = saved.playlists[0].songs[0]; second.videoID = "track-2"
        saved.playlists[0].songs.append(second)
        saved.playlists.append(.init(id: UUID(), name: "Autre", songs: [], createdAt: Date(), isPinned: false))
        let merged = saved.mergingPlaylists(into: current)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].songs.map(\.videoID), ["track-1", "track-2"])
    }
}
