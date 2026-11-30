import Foundation

nonisolated struct MixtapeBackupArtist: Codable, Equatable, Sendable {
    var id: String
    var name: String
}

nonisolated struct MixtapeBackupSong: Codable, Equatable, Sendable {
    var videoID: String
    var title: String
    var artists: [MixtapeBackupArtist]
    var duration: TimeInterval?
    var artworkURL: URL?
    var likeStatus: String? = nil
}

nonisolated struct MixtapeBackupPlaylist: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var songs: [MixtapeBackupSong]
    var createdAt: Date
    var isPinned: Bool
}

nonisolated struct MixtapeBackupListen: Codable, Equatable, Sendable {
    var song: MixtapeBackupSong
    var playedAt: Date
}

nonisolated struct MixtapeBackupArchive: Codable, Equatable, Sendable {
    static let maximumBytes = 5 * 1024 * 1024
    var format = "MixtapeBackup"
    var schemaVersion = 1
    var createdAt: Date
    var playlists: [MixtapeBackupPlaylist]
    var history: [MixtapeBackupListen]
    var settings: [String: String]

    static let allowedSettings: [String: Set<String>] = [
        "mixtape.appearance.v47": ["system", "light", "dark"],
        "mixtape.ios18.downloadQuality": ["economical", "balanced", "maximum"],
        "mixtape.ios18.streamingQuality": ["economical", "balanced", "maximum"],
        "mixtape.ios18.streamingMode": ["audio", "web"],
        "mixtape.ios18.allowWebFallback": ["0", "1"],
        "mixtape.v41.downloads.wifiOnly": ["0", "1"],
        "mixtape.v41.downloads.storageLimitMegabytes": ["0", "500", "1000", "2000", "5000", "10000"],
        "mixtape.v41.prepareNextTrack": ["0", "1"],
        "mixtape.v41.softTransitions": ["0", "1"],
        "mixtape.v41.sleepFadeOut": ["0", "1"],
    ]

    enum InvalidBackup: LocalizedError {
        case unsupported, tooLarge, invalidContent
        var errorDescription: String? {
            switch self {
            case .unsupported: "Ce fichier n’est pas une sauvegarde Mixtape compatible."
            case .tooLarge: "La sauvegarde dépasse la limite de 5 Mo."
            case .invalidContent: "La sauvegarde contient des données invalides. Aucune donnée n’a été restaurée."
            }
        }
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw InvalidBackup.tooLarge }
        let value = try JSONDecoder().decode(Self.self, from: data)
        try value.validate()
        return value
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumBytes else { throw InvalidBackup.tooLarge }
        return data
    }

    static func safeArtwork(_ url: URL?) -> URL? {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              ["ytimg.com", "googleusercontent.com", "ggpht.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) })
        else { return nil }
        return url
    }

    func validate() throws {
        guard format == "MixtapeBackup", schemaVersion == 1 else { throw InvalidBackup.unsupported }
        guard createdAt.timeIntervalSinceReferenceDate.isFinite,
              playlists.count <= 500, history.count <= 100,
              playlists.reduce(0, { $0 + $1.songs.count }) <= 50_000,
              Set(playlists.map(\.id)).count == playlists.count,
              settings.allSatisfy({ Self.allowedSettings[$0.key]?.contains($0.value) == true })
        else { throw InvalidBackup.invalidContent }
        for playlist in playlists {
            guard !playlist.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  playlist.name.count <= 200, playlist.songs.count <= 10_000,
                  playlist.createdAt.timeIntervalSinceReferenceDate.isFinite,
                  Set(playlist.songs.map(\.videoID)).count == playlist.songs.count
            else { throw InvalidBackup.invalidContent }
            for song in playlist.songs { try Self.validate(song) }
        }
        for listen in history {
            guard listen.playedAt.timeIntervalSinceReferenceDate.isFinite else { throw InvalidBackup.invalidContent }
            try Self.validate(listen.song)
        }
    }

    private static func validate(_ song: MixtapeBackupSong) throws {
        let validID = !song.videoID.isEmpty && song.videoID.utf8.count <= 128 && song.videoID.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
        guard validID, !song.title.isEmpty, song.title.count <= 2000, song.artists.count <= 64,
              song.artists.allSatisfy({ $0.id.count <= 128 && $0.name.count <= 500 }),
              song.duration.map({ $0.isFinite && $0 >= 0 && $0 <= 86400 }) ?? true,
              song.artworkURL == nil || safeArtwork(song.artworkURL) != nil,
              song.likeStatus == nil || ["LIKE", "DISLIKE", "INDIFFERENT"].contains(song.likeStatus!)
        else { throw InvalidBackup.invalidContent }
    }

    /// Existing names/order survive. Restoring twice cannot duplicate playlists or tracks.
    func mergingPlaylists(into existing: [MixtapeBackupPlaylist]) -> [MixtapeBackupPlaylist] {
        var result = existing
        for incoming in playlists {
            if let index = result.firstIndex(where: { $0.id == incoming.id }) {
                var seen = Set(result[index].songs.map(\.videoID))
                result[index].songs += incoming.songs.filter { seen.insert($0.videoID).inserted }
                result[index].isPinned = result[index].isPinned || incoming.isPinned
            } else { result.append(incoming) }
        }
        return result
    }
}
