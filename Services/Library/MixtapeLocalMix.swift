import FactoryKit
import Foundation

@MainActor
enum MixtapeLocalMix {
    enum Kind: Equatable { case rediscovery, artists }

    static func songs(kind: Kind, downloadedOnly: Bool) -> [Song] {
        let downloads = Container.shared.downloadManager()
        let downloaded = downloads.downloads.map(\.song).filter { downloads.isDownloaded(videoId: $0.videoId) }
        let history = ListeningHistoryStore.shared.entries
        let pool: [Song]
        if kind == .rediscovery || downloadedOnly { pool = downloaded }
        else { pool = downloaded + MixtapeQuickPlaylists.shared.playlists.flatMap(\.songs) }
        var seen = Set<String>()
        let unique = pool.filter { seen.insert($0.videoId).inserted }
        let ids: [String]
        switch kind {
        case .rediscovery:
            ids = MixtapeMixPolicy.rediscovery(availableIDs: unique.map(\.videoId), recentIDs: Set(history.map(\.videoId)))
        case .artists:
            let likedArtists = unique.filter { $0.likeStatus == .like }.flatMap { $0.artists.map(\.name) }
            let recentArtists = history.prefix(10).flatMap { $0.playbackSong.artists.map(\.name) }
            let preferred = likedArtists.isEmpty ? recentArtists : likedArtists
            ids = MixtapeMixPolicy.artists(candidates: unique.map {
                MixtapeMixPolicy.Candidate(id: $0.videoId, artists: $0.artists.map(\.name))
            }, preferredArtists: preferred)
        }
        let songs = Dictionary(uniqueKeysWithValues: unique.map { ($0.videoId, $0) })
        return ids.compactMap { songs[$0] }
    }
}
