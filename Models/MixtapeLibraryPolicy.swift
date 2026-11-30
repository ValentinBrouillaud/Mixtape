import Foundation

nonisolated enum MixtapeLibraryText {
    static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Every query word may match either the title or any artist/playlist field.
    static func matches(_ query: String, fields: [String]) -> Bool {
        let words = normalized(query).split(whereSeparator: \.isWhitespace)
        let haystack = fields.map(normalized).joined(separator: " ")
        return words.allSatisfy { haystack.contains($0) }
    }
}

nonisolated enum MixtapeSongSort: String, CaseIterable, Identifiable, Codable, Sendable {
    case recent, title, artist
    var id: String { rawValue }
    var label: String {
        switch self { case .recent: "Ordre d’ajout"; case .title: "Titre"; case .artist: "Artiste" }
    }
}

nonisolated enum MixtapePlaylistSort: String, CaseIterable, Identifiable, Codable, Sendable {
    case recent, title, count
    var id: String { rawValue }
    var label: String {
        switch self { case .recent: "Ajout récent"; case .title: "Nom"; case .count: "Nombre de titres" }
    }
}

nonisolated enum MixtapeLibraryPlaybackPolicy {
    /// Availability must never shrink an online queue unless the user asks for local files.
    static func playableIDs(_ ids: [String], downloadedIDs: Set<String>, downloadedOnly: Bool, networkAvailable: Bool) -> [String] {
        guard downloadedOnly || !networkAvailable else { return ids }
        return ids.filter { downloadedIDs.contains($0) }
    }
}

nonisolated enum MixtapeMixPolicy {
    struct Candidate: Equatable, Sendable {
        let id: String
        let artists: [String]
    }

    /// "Rediscover" means absent from the bounded recent history, never "unheard".
    static func rediscovery(availableIDs: [String], recentIDs: Set<String>, limit: Int = 30) -> [String] {
        unique(availableIDs).filter { !recentIDs.contains($0) }.prefix(max(0, limit)).map { $0 }
    }

    static func artists(candidates: [Candidate], preferredArtists: [String], limit: Int = 30) -> [String] {
        let wanted = Set(preferredArtists.map(MixtapeLibraryText.normalized).filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return [] }
        return unique(candidates.filter { candidate in
            candidate.artists.contains { wanted.contains(MixtapeLibraryText.normalized($0)) }
        }.map(\.id)).prefix(max(0, limit)).map { $0 }
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
