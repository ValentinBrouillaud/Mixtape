import FactoryKit
import Foundation
import Observation
import SwiftUINavigation

/// ViewModel for the Downloads management view.
@MainActor
@Observable
final class DownloadsViewModel: HashableObject {
    @ObservationIgnored
    @Injected(\.downloadManager) private var downloadManager

    @ObservationIgnored
    @Injected(\.playerManager) var playerManager

    /// Delegate for navigation actions.
    weak var delegate: CoordinatableDelegate?

    @ObservationIgnored
    @Injected(\.ytMusicClient) private var client

    var searchQuery = ""
    var sortOrder = SortOrder.recent
    var showAllSongs = false
    private(set) var recoveringPlaylists: Set<String> = []
    private(set) var recoveryError: String?
    private(set) var missingSongMetadata: [String: Song] = [:]

    enum SortOrder: String, CaseIterable, Identifiable {
        case recent, title, artist, largest
        var id: String { rawValue }
        var title: String {
            switch self {
            case .recent: "Ajout récent"
            case .title: "Titre"
            case .artist: "Artiste"
            case .largest: "Taille décroissante"
            }
        }
    }

    // MARK: - Computed Properties

    /// Saved playlists/albums.
    var playlists: [DownloadedPlaylist] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = downloadManager.playlists.filter { playlist in
            query.isEmpty || playlist.title.localizedStandardContains(query)
                || (playlist.author ?? "").localizedStandardContains(query)
                || songs(for: playlist).contains { matchesQuery($0.song) }
        }
        return matches.sorted { first, second in
            switch sortOrder {
            case .recent: first.downloadedAt > second.downloadedAt
            case .title: first.title.localizedStandardCompare(second.title) == .orderedAscending
            case .artist: (first.author ?? "").localizedStandardCompare(second.author ?? "") == .orderedAscending
            case .largest: playlistBytes(first) > playlistBytes(second)
            }
        }
    }

    /// Individual downloads not in any playlist.
    var looseSongs: [DownloadedSong] {
        ordered((showAllSongs || !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ? downloadManager.downloads : downloadManager.looseSongs)
    }

    /// All completed downloads.
    var downloads: [DownloadedSong] {
        ordered(downloadManager.downloads)
    }

    /// Active and pending download tasks.
    var activeTasks: [DownloadTaskInfo] {
        downloadManager.activeTasks.filter { matchesQuery($0.song) }
    }

    /// Whether there are any active downloads.
    var hasActiveTasks: Bool {
        !downloadManager.activeTasks.isEmpty
    }

    /// Total downloaded size display string.
    var totalSizeDisplay: String {
        downloadManager.totalDownloadSizeDisplay
    }

    /// Whether there are any downloads at all.
    var isEmpty: Bool {
        downloadManager.downloads.isEmpty && downloadManager.activeTasks.isEmpty && downloadManager.playlists.isEmpty
    }

    var hasFailedTasks: Bool { downloadManager.activeTasks.contains { $0.state == .failed } }
    var hasWaitingTasks: Bool { downloadManager.activeTasks.contains { $0.state == .paused } }
    var hasVisibleResults: Bool { !playlists.isEmpty || !looseSongs.isEmpty || !activeTasks.isEmpty }

    private func matchesQuery(_ song: Song) -> Bool {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || song.title.localizedStandardContains(query) || song.artistsDisplay.localizedStandardContains(query)
    }

    private func ordered(_ items: [DownloadedSong]) -> [DownloadedSong] {
        items.filter { downloadManager.isDownloaded(videoId: $0.id) && matchesQuery($0.song) }.sorted { first, second in
            switch sortOrder {
            case .recent: first.downloadedAt > second.downloadedAt
            case .title: first.song.title.localizedStandardCompare(second.song.title) == .orderedAscending
            case .artist: first.song.artistsDisplay.localizedStandardCompare(second.song.artistsDisplay) == .orderedAscending
            case .largest: first.fileSize > second.fileSize
            }
        }
    }

    private func playlistBytes(_ playlist: DownloadedPlaylist) -> Int64 {
        songs(for: playlist).reduce(0) { $0 + $1.fileSize }
    }

    func retryAllFailed() { Task { await downloadManager.retryAllFailed() } }
    func resumeWaiting() { downloadManager.refreshDownloadPolicy() }

    struct MissingSong: Identifiable {
        let id: String
        let title: String
        let artist: String
    }

    func missingSongs(for playlist: DownloadedPlaylist) -> [MissingSong] {
        downloadManager.missingSongIDs(for: playlist).map { id in
            let song = downloadManager.activeTasks.first { $0.id == id }?.song
                ?? downloadManager.downloads.first { $0.id == id }?.song
                ?? missingSongMetadata[id]
            return MissingSong(id: id, title: song?.title ?? "Titre à récupérer", artist: song?.artistsDisplay ?? "")
        }
    }

    func loadMissingSongMetadata(for playlist: DownloadedPlaylist) async {
        recoveryError = nil
        guard !downloadManager.missingSongIDs(for: playlist).isEmpty else { return }
        do {
            let detail = try await client.getPlaylist(id: playlist.id)
            guard !Task.isCancelled else { return }
            for song in detail.tracks { missingSongMetadata[song.videoId] = song }
        } catch {
            guard !Task.isCancelled else { return }
            recoveryError = "La connexion est nécessaire pour retrouver les noms des titres manquants."
        }
    }

    func recoverMissingSongs(for playlist: DownloadedPlaylist) {
        guard recoveringPlaylists.insert(playlist.id).inserted else { return }
        recoveryError = nil
        Task {
            defer { recoveringPlaylists.remove(playlist.id) }
            let missing = Set(downloadManager.missingSongIDs(for: playlist))
            guard !missing.isEmpty else { return }
            do {
                let details = try await client.getPlaylist(id: playlist.id)
                for song in details.tracks { missingSongMetadata[song.videoId] = song }
                let songs = details.tracks.filter { missing.contains($0.videoId) }
                guard !songs.isEmpty else {
                    recoveryError = "Ces titres ne sont plus disponibles dans cette playlist."
                    return
                }
                for task in downloadManager.activeTasks where missing.contains(task.id) && task.state == .failed {
                    await downloadManager.retry(videoId: task.id)
                }
                downloadManager.refreshDownloadPolicy()
                await downloadManager.downloadAll(songs: songs)
            } catch {
                recoveryError = "Impossible de récupérer la playlist. Vérifie la connexion puis réessaie."
            }
        }
    }

    // MARK: - Playlist Helpers

    /// Returns downloaded songs for a playlist, in playlist order.
    func songs(for playlist: DownloadedPlaylist) -> [DownloadedSong] {
        playlist.songIds.compactMap { videoId in
            downloadManager.downloads.first { $0.id == videoId && downloadManager.isDownloaded(videoId: videoId) }
        }
    }

    /// Download progress for a playlist (completed / total).
    func playlistProgress(_ playlist: DownloadedPlaylist) -> (downloaded: Int, total: Int) {
        let downloaded = playlist.songIds.filter { downloadManager.isDownloaded(videoId: $0) }.count
        return (downloaded, playlist.songIds.count)
    }

    /// Total size of a downloaded playlist.
    func playlistSize(_ playlist: DownloadedPlaylist) -> String {
        let totalBytes = songs(for: playlist).reduce(Int64(0)) { $0 + $1.fileSize }
        return ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    // MARK: - Playback Actions

    /// Plays a downloaded song.
    func play(_ song: Song) {
        Task {
            await playerManager.play(song: song)
        }
    }

    /// Plays all downloaded songs as a queue.
    func playAll() {
        let songs = downloads.map(\.song)
        guard !songs.isEmpty else { return }
        Task {
            await playerManager.playQueue(songs, startingAt: 0)
        }
    }

    /// Shuffles and plays all downloaded songs.
    func shuffleAll() {
        let songs = downloads.map(\.song).shuffled()
        guard !songs.isEmpty else { return }
        Task {
            await playerManager.playQueue(songs, startingAt: 0)
        }
    }

    /// Plays all songs in a downloaded playlist.
    func playPlaylist(_ playlist: DownloadedPlaylist) {
        let songs = songs(for: playlist).map(\.song)
        guard !songs.isEmpty else { return }
        Task {
            await playerManager.playQueue(songs, startingAt: 0)
        }
    }

    /// Shuffles and plays a downloaded playlist.
    func shufflePlaylist(_ playlist: DownloadedPlaylist) {
        let songs = songs(for: playlist).map(\.song).shuffled()
        guard !songs.isEmpty else { return }
        Task {
            await playerManager.playQueue(songs, startingAt: 0)
        }
    }

    // MARK: - Navigation

    /// Navigate to a downloaded playlist's detail view.
    func selectPlaylist(_ playlist: DownloadedPlaylist) {
        let p = Playlist(
            id: playlist.id,
            title: playlist.title,
            description: nil,
            thumbnailURL: playlist.thumbnailURL,
            trackCount: playlist.songIds.count,
            author: playlist.author
        )
        delegate?.didSelectPlaylist(p)
    }

    // MARK: - Delete Actions

    /// Check and repair long silent tails in an already downloaded track.
    func repairDownload(_ download: DownloadedSong) {
        Task {
            await downloadManager.repairExistingDownloadIfNeeded(videoId: download.id, force: true)
        }
    }

    /// Deletes a downloaded song.
    func deleteDownload(_ download: DownloadedSong) {
        downloadManager.deleteDownload(videoId: download.id)
    }

    /// Deletes a downloaded playlist and its unique songs.
    func deletePlaylist(_ playlist: DownloadedPlaylist) {
        downloadManager.deletePlaylist(playlistId: playlist.id)
    }

    /// Deletes all downloads, playlists, and cancels active tasks.
    func deleteAll() {
        downloadManager.deleteAllDownloads()
    }

    /// Cancels an active download.
    func cancelDownload(_ task: DownloadTaskInfo) {
        downloadManager.cancel(videoId: task.id)
    }

    /// Retries a failed download.
    func retryDownload(_ task: DownloadTaskInfo) {
        Task {
            await downloadManager.retry(videoId: task.id)
        }
    }
}
