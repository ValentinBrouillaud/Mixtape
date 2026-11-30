//
//  LibraryContentView.swift
//  Mixtape
//
//  Content view for Library (Playlists) tab, used with LibraryCoordinator.
//

import SwiftUI
import Observation
import FactoryKit

struct LibraryContentView: View {
    @Bindable var viewModel: LibraryViewModel
    @State private var quickPlaylists = MixtapeQuickPlaylists.shared
    @State private var showCreatePlaylist = false
    @State private var playlistName = ""
    @State private var selectedQuickPlaylist: MixtapeQuickPlaylist?
    @State private var history = ListeningHistoryStore.shared
    @State private var showListeningHistory = false
    @State private var widgetNavigation = WidgetNavigationRouter.shared
    @State private var downloads = Container.shared.downloadManager()
    @State private var network = Container.shared.networkMonitor()
    @State private var query = ""
    @State private var versionSong: Song?
    @AppStorage("mixtape.v41.library.downloadedOnly") private var downloadedOnly = false
    @AppStorage("mixtape.v41.library.sort") private var sortRaw = MixtapePlaylistSort.recent.rawValue

    private let gridColumns = [GridItem(.adaptive(minimum: .adaptiveGridMinimum - 40, maximum: .adaptiveGridMaximum), spacing: 16)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                libraryControls
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    localSearchSection
                } else {
                    listeningHistorySection
                    localMixesSection
                }
                quickPlaylistsSection
                downloadsSection
                if network.isConnected && !downloadedOnly {
                    remoteLibraryStatus
                    playlistsSection
                    albumsSection
                    artistsSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
        }
        .mixtapeScrollAbovePlayer()
        .mixtapeScreenStyle()
        .searchable(text: $query, prompt: "Playlists, titres et artistes locaux")
    #if os(iOS)
        .inlineLargeTitle("Library") {
            Button {
                self.viewModel.didRequestSettings()
            } label: {
                UserProfileView(imageSize: 40)
            }
        }
    #else
        .navigationTitle("Library")
    #endif
        .task {
            viewModel.refresh()
        }
        .refreshable {
            viewModel.refresh()
        }
        .alert("Nouvelle playlist", isPresented: $showCreatePlaylist) {
            TextField("Nom de la playlist", text: $playlistName)
            Button("Créer") {
                let newID = quickPlaylists.create(name: playlistName)
                selectedQuickPlaylist = quickPlaylists.playlists.first { $0.id == newID }
                playlistName = ""
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Une playlist peut mélanger musiques téléchargées et titres en streaming.")
        }
        .sheet(item: $selectedQuickPlaylist) { playlist in
            NavigationStack {
                MixtapeQuickPlaylistDetailView(playlistID: playlist.id)
            }
        }
        .sheet(isPresented: $showListeningHistory) {
            NavigationStack { ListeningHistoryView() }
        }
        .sheet(item: $versionSong) { song in
            NavigationStack { OtherSongVersionsView(song: song) }
        }
        .onChange(of: widgetNavigation.pendingPlaylistID, initial: true) { _, id in
            guard let id else { return }
            selectedQuickPlaylist = quickPlaylists.playlists.first { $0.id == id }
            widgetNavigation.pendingPlaylistID = nil
        }
        .toolbar {
            // Keep local history reachable even if the remote library is offline/loading.
            ToolbarItem(placement: .primaryAction) {
                Button { showListeningHistory = true } label: {
                    Label {
                        Text("Listening History", tableName: "ListeningHistory")
                    } icon: { Image(systemName: "clock.arrow.circlepath") }
                }
            }
        }
    }

    private var visiblePlaylists: [MixtapeQuickPlaylist] {
        quickPlaylists.playlists.filter { playlist in
            MixtapeLibraryText.matches(query, fields: [playlist.name] + playlist.songs.map { $0.title + " " + $0.artistsDisplay })
                && (!downloadedOnly || playlist.songs.contains { downloads.isDownloaded(videoId: $0.videoId) })
        }.sorted { left, right in
            if (left.isPinned == true) != (right.isPinned == true) { return left.isPinned == true }
            switch MixtapePlaylistSort(rawValue: sortRaw) ?? .recent {
            case .recent: return left.createdAt > right.createdAt
            case .title: return left.name.localizedStandardCompare(right.name) == .orderedAscending
            case .count: return left.songs.count > right.songs.count
            }
        }
    }

    private var localSongs: [Song] {
        var seen = Set<String>()
        return (downloads.downloads.map(\.song) + quickPlaylists.playlists.flatMap(\.songs))
            .filter { seen.insert($0.videoId).inserted }
    }

    private var libraryControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { downloadedOnly.toggle() } label: {
                    Label("Téléchargés", systemImage: downloadedOnly ? "checkmark.circle.fill" : "arrow.down.circle")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(downloadedOnly ? MixtapePalette.accent.opacity(0.14) : Color.secondary.opacity(0.10), in: Capsule())
                }.buttonStyle(.plain)
                Spacer()
                Menu {
                    Picker("Trier les playlists", selection: $sortRaw) {
                        ForEach(MixtapePlaylistSort.allCases) { order in Text(order.label).tag(order.rawValue) }
                    }
                } label: { Label("Trier", systemImage: "arrow.up.arrow.down") }
            }
            if !network.isConnected {
                Label("Hors ligne · les titres téléchargés restent disponibles", systemImage: "wifi.slash")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var remoteLibraryStatus: some View {
        switch viewModel.loadingState {
        case .idle, .loading:
            HStack { ProgressView(); Text("Actualisation de YouTube Music…").font(.caption).foregroundStyle(.secondary) }
        case .error:
            HStack {
                Text("Bibliothèque en ligne indisponible. Vos playlists locales restent accessibles.").font(.caption).foregroundStyle(.secondary)
                Button("Réessayer") { viewModel.refresh() }
            }
        default: EmptyView()
        }
    }

    private var localSearchSection: some View {
        let songs = localSongs.filter {
            MixtapeLibraryText.matches(query, fields: [$0.title, $0.artistsDisplay])
                && (!(downloadedOnly || !network.isConnected) || downloads.isDownloaded(videoId: $0.videoId))
        }
        return LazyVStack(alignment: .leading, spacing: 12) {
            Text("Titres dans votre bibliothèque").font(.title3.weight(.bold))
            if songs.isEmpty {
                Text("Aucun titre local correspondant.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(songs, id: \.videoId) { song in localSongRow(song) }
        }
    }

    private func localSongRow(_ song: Song) -> some View {
        HStack(spacing: 12) {
            Button { Task { await viewModel.playerManager.play(song: song) } } label: {
                localSongLabel(song)
            }.buttonStyle(.plain)
            Menu {
                QueueContextMenuItems(song: song)
                MixtapeQuickAddMenu(song: song)
                ChooseSongVersionMenuItem(song: song) { versionSong = song }
            } label: { Image(systemName: "ellipsis").frame(width: 30, height: 44) }
        }
    }

    private func localSongLabel(_ song: Song) -> some View {
        HStack(spacing: 12) {
            RemoteImage(url: song.thumbnailURL) { Rectangle().fill(.quaternary) }
                .aspectRatio(contentMode: .fill).frame(width: 44, height: 44).clipped()
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(song.artistsDisplay).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if downloads.isDownloaded(videoId: song.videoId) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(MixtapePalette.accent)
            }
        }.contentShape(Rectangle())
    }

    private var localMixesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Vos mixtapes").font(.title3.weight(.bold))
            HStack(spacing: 10) {
                mixButton("À redécouvrir", icon: "arrow.clockwise", kind: .rediscovery)
                mixButton("Mes artistes", icon: "person.2", kind: .artists)
            }
            Text("Des sélections locales, créées à partir de votre bibliothèque et des 100 dernières écoutes.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func mixButton(_ title: String, icon: String, kind: MixtapeLocalMix.Kind) -> some View {
        Button {
            let songs = MixtapeLocalMix.songs(kind: kind, downloadedOnly: downloadedOnly || !network.isConnected)
            let id = quickPlaylists.create(name: title, songs: songs)
            selectedQuickPlaylist = quickPlaylists.playlists.first { $0.id == id }
        } label: {
            Label(title, systemImage: icon).font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 14).mixtapeCard()
        }
        .buttonStyle(.plain)
        .disabled(MixtapeLocalMix.songs(kind: kind, downloadedOnly: downloadedOnly || !network.isConnected).isEmpty)
    }

    private var listeningHistorySection: some View {
        Button { showListeningHistory = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.title2)
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Listening History", tableName: "ListeningHistory").font(.headline)
                    if let latest = history.entries.first {
                        Text(latest.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        Text("Last 100 songs", tableName: "ListeningHistory")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .padding(12)
            .mixtapeCard()
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var quickPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Mes playlists Mixtape", systemImage: "square.stack.fill")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button {
                    playlistName = ""
                    showCreatePlaylist = true
                } label: {
                    Label("Créer", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.bordered)
            }
            if quickPlaylists.playlists.isEmpty {
                Text("Crée une playlist puis ajoute des titres depuis Rechercher, le lecteur ou Téléchargements.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 10)
            } else {
                ForEach(visiblePlaylists) { playlist in
                    Button {
                        selectedQuickPlaylist = playlist
                    } label: {
                        HStack(spacing: 12) {
                            MixtapeQuickPlaylistArt(playlist: playlist, size: 56)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(playlist.name)
                                    .font(.headline)
                                    .lineLimit(1)
                                if playlist.isPinned == true {
                                    Label("Épinglée", systemImage: "pin.fill").font(.caption2).foregroundStyle(MixtapePalette.accent)
                                }
                                Text("\(playlist.songs.count) titre(s) · téléchargés et streaming")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 6)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(11)
                        .mixtapeCard()
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { quickPlaylists.togglePin(id: playlist.id) } label: {
                            Label(playlist.isPinned == true ? "Désépingler" : "Épingler", systemImage: playlist.isPinned == true ? "pin.slash" : "pin")
                        }
                        Button(role: .destructive) {
                            quickPlaylists.delete(id: playlist.id)
                        } label: {
                            Label("Supprimer la playlist", systemImage: "trash")
                        }
                    }
                }
            }
            if !Container.shared.downloadManager().downloads.isEmpty {
                Button {
                    let songs = Container.shared.downloadManager().downloads.map(\.song)
                    let newID = quickPlaylists.create(name: "Mes téléchargements", songs: songs)
                    selectedQuickPlaylist = quickPlaylists.playlists.first { $0.id == newID }
                } label: {
                    Label("Créer avec tous mes téléchargements", systemImage: "square.and.arrow.down")
                }
                .font(.subheadline)
            }
        }
    }

    @ViewBuilder
    private var downloadsSection: some View {
        if viewModel.hasDownloads {
            Button {
                viewModel.didSelectDownloads()
            } label: {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Downloads")
                            .font(.title2)
                            .fontWeight(.semibold)

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    downloadsThumbnailRow

                    HStack(spacing: 4) {
                        Text("\(viewModel.downloadCount) songs")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("·")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                        Text(viewModel.downloadSizeDisplay)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if viewModel.activeDownloadCount > 0 {
                            Text("·")
                                .font(.subheadline)
                                .foregroundStyle(.tertiary)
                            Text("\(viewModel.activeDownloadCount) downloading")
                                .font(.subheadline)
                                .foregroundStyle(MixtapePalette.accent)
                        }
                    }
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var downloadsThumbnailRow: some View {
        let thumbnails = viewModel.recentDownloadThumbnails
        if !thumbnails.isEmpty {
            HStack(spacing: 8) {
                ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, url in
                    RemoteImage(url: url) {
                        Rectangle().fill(.quaternary)
                    }
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 64, height: 64)
                    .clipShape(.rect(cornerRadius: 8))
                }
            }
        }
    }

    @ViewBuilder
    private var playlistsSection: some View {
        sectionHeader("Playlists")
        if viewModel.playlists.isEmpty {
            emptyStateView(icon: "music.note.list", title: "No playlists yet", message: "Create playlists on \(ytmDisplayName) to see them here.")
        } else {
            LazyVGrid(columns: gridColumns, spacing: 16) {
                ForEach(viewModel.playlists.filter { MixtapeLibraryText.matches(query, fields: [$0.title, $0.author ?? ""]) }) { playlist in
                    Button {
                        viewModel.didSelectPlaylist(playlist)
                    } label: {
                        PlaylistCard(playlist: playlist)
                    }
                    .buttonStyle(.interactiveCard)
                    .hoverPlay {
                        Task { await viewModel.playPlaylist(playlist) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var albumsSection: some View {
        sectionHeader("Albums")
        if viewModel.albums.isEmpty {
            emptyStateView(icon: "square.stack", title: "No albums yet", message: "Save albums on \(ytmDisplayName) to see them here.")
        } else {
            LazyVGrid(columns: gridColumns, spacing: 16) {
                ForEach(viewModel.albums.filter { MixtapeLibraryText.matches(query, fields: [$0.title, $0.artistsDisplay]) }) { album in
                    Button {
                        let playlist = Playlist(
                            id: album.id,
                            title: album.title,
                            description: nil,
                            thumbnailURL: album.thumbnailURL,
                            trackCount: album.trackCount,
                            author: album.artistsDisplay
                        )
                        viewModel.didSelectPlaylist(playlist)
                    } label: {
                        AlbumCard(album: album)
                    }
                    .buttonStyle(.interactiveCard)
                    .hoverPlay {
                        Task { await viewModel.playAlbum(album) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var artistsSection: some View {
        sectionHeader("Artists")
        if viewModel.artists.isEmpty {
            emptyStateView(icon: "person.2", title: "No artists yet", message: "Subscribe to artists on \(ytmDisplayName) to see them here.")
        } else {
            LazyVGrid(columns: gridColumns, spacing: 16) {
                ForEach(viewModel.artists.filter { MixtapeLibraryText.matches(query, fields: [$0.name]) }) { artist in
                    Button {
                        viewModel.didSelectArtist(artist)
                    } label: {
                        ArtistCard(artist: artist)
                    }
                    .buttonStyle(.interactiveCard)
                }
            }
        }
    }

    @ViewBuilder
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.title2)
            .fontWeight(.semibold)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
    }

    @ViewBuilder
    private func emptyStateView(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(.secondary)

            Text(title)
                .font(.headline)
                .foregroundStyle(.secondary)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity)
    }

}

// MARK: - Mixtape local playlists (downloaded and streaming tracks)

struct MixtapeQuickPlaylist: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var songs: [Song]
    var createdAt: Date
    /// Optional for backwards-compatible decoding of v40 playlists.
    var isPinned: Bool? = nil
}

@MainActor
@Observable
final class MixtapeQuickPlaylists {
    static let shared = MixtapeQuickPlaylists()
    private static let storageKey = "mixtape.localPlaylists.v1"

    private(set) var playlists: [MixtapeQuickPlaylist] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([MixtapeQuickPlaylist].self, from: data) {
            playlists = saved
        }
        WidgetSnapshotBridge.shared.updatePlaylists(playlists)
    }

    private func save() {
        guard let encoded = try? JSONEncoder().encode(playlists) else { return }
        UserDefaults.standard.set(encoded, forKey: Self.storageKey)
        WidgetSnapshotBridge.shared.updatePlaylists(playlists)
    }

    @discardableResult
    func create(name: String, songs: [Song] = []) -> UUID {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "Nouvelle playlist" : trimmed
        let id = UUID()
        let uniqueSongs = songs.reduce(into: [Song]()) { result, song in
            if !result.contains(where: { $0.videoId == song.videoId }) {
                result.append(song)
            }
        }
        playlists.insert(MixtapeQuickPlaylist(id: id, name: title, songs: uniqueSongs, createdAt: Date()), at: 0)
        save()
        return id
    }

    func add(_ song: Song, to playlistID: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        guard !playlists[idx].songs.contains(where: { $0.videoId == song.videoId }) else { return }
        playlists[idx].songs.append(song)
        save()
    }

    func remove(videoId: String, from playlistID: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[idx].songs.removeAll { $0.videoId == videoId }
        save()
    }

    /// Reorders songs persistently (does not download, delete or modify audio).
    /// The destination row can receive the song above or below its midpoint.
    func move(videoId: String, near targetID: String, after: Bool, in playlistID: UUID) {
        guard videoId != targetID,
              let idx = playlists.firstIndex(where: { $0.id == playlistID }),
              let source = playlists[idx].songs.firstIndex(where: { $0.videoId == videoId })
        else { return }

        let moved = playlists[idx].songs.remove(at: source)
        guard let target = playlists[idx].songs.firstIndex(where: { $0.videoId == targetID }) else {
            playlists[idx].songs.insert(moved, at: source)
            return
        }
        playlists[idx].songs.insert(moved, at: target + (after ? 1 : 0))
        save()
    }

    /// Native SwiftUI List reorder: preserve all tracks and persist ordering.
    func move(from source: IndexSet, to destination: Int, in playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].songs.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func rename(id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[idx].name = trimmed
        save()
    }

    func delete(id: UUID) {
        playlists.removeAll { $0.id == id }
        save()
    }

    func togglePin(id: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].isPinned = !(playlists[index].isPinned == true)
        save()
    }

    /// One publication/write after the backup importer has validated the file.
    func replaceAll(_ restored: [MixtapeQuickPlaylist]) {
        var seenPlaylists = Set<UUID>()
        playlists = restored.filter { seenPlaylists.insert($0.id).inserted }.map { playlist in
            var value = playlist
            value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.name.isEmpty { value.name = "Playlist" }
            var seenSongs = Set<String>()
            value.songs = value.songs.filter {
                !$0.videoId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seenSongs.insert($0.videoId).inserted
            }
            return value
        }
        save()
    }

    func replace(videoId: String, with replacement: Song, in playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        var seen = Set<String>()
        playlists[index].songs = playlists[index].songs.map { $0.videoId == videoId ? replacement : $0 }
            .filter { seen.insert($0.videoId).inserted }
        save()
    }
}

/// This menu works with downloaded AND streaming songs, without downloading
/// or requiring the title to be in an existing YouTube Music playlist.
struct MixtapeQuickAddMenu: View {
    let song: Song
    @State private var store = MixtapeQuickPlaylists.shared

    var body: some View {
        Menu {
            ForEach(store.playlists) { playlist in
                Button {
                    store.add(song, to: playlist.id)
                } label: {
                    Label(playlist.name, systemImage: "music.note.list")
                }
            }
            if !store.playlists.isEmpty { Divider() }
            Button {
                _ = store.create(name: "Playlist \(store.playlists.count + 1)", songs: [song])
            } label: {
                Label("Créer une playlist avec ce titre", systemImage: "plus.circle")
            }
        } label: {
            Label("Ajouter à une playlist", systemImage: "text.badge.plus")
        }
    }
}

struct MixtapeQuickPlaylistDetailView: View {
    let playlistID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var store = MixtapeQuickPlaylists.shared
    @State private var showRename = false
    @State private var newName = ""
    @State private var editMode: EditMode = .inactive
    @State private var query = ""
    @State private var versionSong: Song?
    @State private var downloadedOnly = false
    @State private var sort: MixtapeSongSort = .recent
    @State private var network = Container.shared.networkMonitor()
    @State private var downloads = Container.shared.downloadManager()

    private var playlist: MixtapeQuickPlaylist? { store.playlists.first { $0.id == playlistID } }

    private var visibleSongs: [Song] {
        let songs = (playlist?.songs ?? []).filter {
            MixtapeLibraryText.matches(query, fields: [$0.title, $0.artistsDisplay])
                && (!downloadedOnly || downloads.isDownloaded(videoId: $0.videoId))
        }
        switch sort {
        case .recent: return songs
        case .title: return songs.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist: return songs.sorted {
            let result = $0.artistsDisplay.localizedStandardCompare($1.artistsDisplay)
            return result == .orderedSame ? $0.title.localizedStandardCompare($1.title) == .orderedAscending : result == .orderedAscending
        }
        }
    }

    private var playableSongs: [Song] {
        let songs = visibleSongs
        let downloadedIDs: Set<String> = downloadedOnly || !network.isConnected
            ? Set(songs.filter { downloads.isDownloaded(videoId: $0.videoId) }.map(\.videoId)) : []
        let playable = Set(MixtapeLibraryPlaybackPolicy.playableIDs(songs.map(\.videoId), downloadedIDs: downloadedIDs,
            downloadedOnly: downloadedOnly, networkAvailable: network.isConnected))
        return songs.filter { playable.contains($0.videoId) }
    }

    private var canReorder: Bool { query.isEmpty && !downloadedOnly && sort == .recent }

    var body: some View {
        playlistList
            .listStyle(.plain)
            .mixtapeScrollAbovePlayer()
            .mixtapeScreenStyle()
            .searchable(text: $query, prompt: "Titre ou artiste dans la playlist")
            .navigationTitle(playlist?.name ?? "Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { playlistToolbar }
            .environment(\.editMode, $editMode)
            .onChange(of: canReorder) { _, allowed in if !allowed { editMode = .inactive } }
            .sheet(item: $versionSong) { source in
                NavigationStack {
                    OtherSongVersionsView(song: source) { replacement in
                        store.replace(videoId: source.videoId, with: replacement, in: playlistID)
                    }
                }
            }
            .alert("Renommer la playlist", isPresented: $showRename) {
                TextField("Nom", text: $newName)
                Button("Enregistrer") { store.rename(id: playlistID, to: newName) }
                Button("Annuler", role: .cancel) {}
            }
    }

    private var playlistList: some View {
        List {
            if let playlist {
                Section {
                    playlistHeader(playlist)
                        .frame(maxWidth: .infinity).padding(.vertical, 18)
                        .listRowBackground(Color.clear)
                }
                playlistFilters
                if playlist.songs.isEmpty {
                    Text("Aucun titre. Dans Rechercher, maintenez un titre puis choisissez Ajouter à une playlist.")
                        .foregroundStyle(.secondary)
                } else {
                    songSection(playlist)
                }
            } else {
                Text("Cette playlist n’est plus disponible.").foregroundStyle(.secondary)
            }
        }
    }

    private func playlistHeader(_ playlist: MixtapeQuickPlaylist) -> some View {
        VStack(spacing: 12) {
            MixtapeQuickPlaylistArt(playlist: playlist, size: 156)
                .shadow(color: .black.opacity(0.14), radius: 16, y: 8)
            Text(playlist.name).font(.title2.weight(.bold)).multilineTextAlignment(.center)
            Text("\(playlist.songs.count) titres · playlist Mixtape").font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                Button {
                    let songs = playableSongs
                    guard !songs.isEmpty else { return }
                    Task { await Container.shared.playerManager().playQueue(songs) }
                } label: {
                    Label("Lire", systemImage: "play.fill").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent)
                Button {
                    let songs = playableSongs.shuffled()
                    guard !songs.isEmpty else { return }
                    Task { await Container.shared.playerManager().playQueue(songs) }
                } label: {
                    Label("Aléatoire", systemImage: "shuffle").frame(maxWidth: .infinity)
                }.buttonStyle(.bordered)
            }
            .disabled(playableSongs.isEmpty).padding(.top, 8)
        }
    }

    private var playlistFilters: some View {
        Section {
            Toggle("Téléchargés uniquement", isOn: $downloadedOnly)
            Picker("Trier les titres", selection: $sort) {
                ForEach(MixtapeSongSort.allCases) { value in Text(value.label).tag(value) }
            }
        } footer: {
            if !network.isConnected {
                Text("Hors ligne : seuls les fichiers téléchargés peuvent être lus. Les autres titres restent dans la playlist.")
            } else if !canReorder {
                Text("Pour réorganiser, rétablissez l’ordre d’ajout et effacez les filtres.")
            }
        }
    }

    private func songSection(_ playlist: MixtapeQuickPlaylist) -> some View {
        Section {
            ForEach(visibleSongs, id: \.videoId) { song in
                songRow(song)
                    .moveDisabled(!canReorder)
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            Container.shared.playerManager().insertNextInQueue([song])
                        } label: { Label("Lire ensuite", systemImage: "text.insert") }
                            .tint(MixtapePalette.accent)
                    }
            }
            .onMove { source, destination in
                guard canReorder else { return }
                store.move(from: source, to: destination, in: playlistID)
            }
            if visibleSongs.isEmpty { Text("Aucun titre avec ces filtres.").foregroundStyle(.secondary) }
        } header: {
            let count = playlist.songs.filter { downloads.isDownloaded(videoId: $0.videoId) }.count
            Text("\(visibleSongs.count) titres · \(count) disponibles hors ligne")
        } footer: {
            if playlist.songs.count > 1 && canReorder {
                Text("Touchez Réorganiser, puis maintenez la poignée d’un titre. L’ordre est enregistré automatiquement.")
            }
        }
    }

    private func songRow(_ song: Song) -> some View {
        HStack(spacing: 12) {
            Button { play(song) } label: {
                RemoteImage(url: song.thumbnailURL) {
                    RoundedRectangle(cornerRadius: 7).fill(.quaternary).overlay { Image(systemName: "music.note") }
                }
                .aspectRatio(contentMode: .fill).frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .disabled(!network.isConnected && !downloads.isDownloaded(videoId: song.videoId))
            songMetadata(song)
            if downloads.isDownloaded(videoId: song.videoId) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(MixtapePalette.accent).accessibilityLabel("Téléchargé")
            } else {
                Image(systemName: network.isConnected ? "wifi" : "wifi.slash")
                    .foregroundStyle(.secondary).accessibilityLabel(network.isConnected ? "Streaming" : "Indisponible hors ligne")
            }
            songMenu(song)
        }
        .padding(.vertical, 5).contentShape(Rectangle())
    }

    private func songMetadata(_ song: Song) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { play(song) } label: {
                Text(song.title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .disabled(!network.isConnected && !downloads.isDownloaded(videoId: song.videoId))
            ArtistLinksView(artists: song.artists, onNavigate: { dismiss() })
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func songMenu(_ song: Song) -> some View {
        Menu {
            QueueContextMenuItems(song: song)
            ChooseSongVersionMenuItem(song: song) { versionSong = song }
            ArtistContextMenuItems(artists: song.artists, onNavigate: { dismiss() })
            DownloadContextMenuItems(song: song)
            Button(role: .destructive) { store.remove(videoId: song.videoId, from: playlistID) } label: {
                Label("Retirer de la playlist", systemImage: "minus.circle")
            }
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel("Options pour \(song.title)")
    }

    @ToolbarContentBuilder
    private var playlistToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { Button("Fermer") { dismiss() } }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button(editMode == .active ? "Terminer" : "Réorganiser") {
                withAnimation(.easeInOut(duration: 0.18)) { editMode = editMode == .active ? .inactive : .active }
            }
            .disabled((playlist?.songs.count ?? 0) < 2 || !canReorder)
            Button { store.togglePin(id: playlistID) } label: {
                Image(systemName: playlist?.isPinned == true ? "pin.slash" : "pin")
            }.accessibilityLabel(playlist?.isPinned == true ? "Désépingler" : "Épingler")
            Button { newName = playlist?.name ?? ""; showRename = true } label: { Image(systemName: "pencil") }
        }
    }

    private func play(_ song: Song) {
        let songs = playableSongs
        guard let index = songs.firstIndex(where: { $0.videoId == song.videoId }) else { return }
        Task { await Container.shared.playerManager().playQueue(songs, startingAt: index) }
    }
}

// MARK: - Covers for local mixed playlists

private struct MixtapeQuickPlaylistArt: View {
    let playlist: MixtapeQuickPlaylist
    let size: CGFloat

    private var artworks: [URL] {
        Array(playlist.songs.compactMap(\.thumbnailURL).prefix(4))
    }

    private func cover(_ url: URL, dimension: CGFloat) -> some View {
        RemoteImage(url: url) {
            Rectangle().fill(.quaternary)
        }
        .aspectRatio(contentMode: .fill)
        .frame(width: dimension, height: dimension)
        .clipped()
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.accentColor.opacity(0.14))

            if artworks.count == 4 {
                VStack(spacing: 1) {
                    HStack(spacing: 1) {
                        cover(artworks[0], dimension: (size - 1) / 2)
                        cover(artworks[1], dimension: (size - 1) / 2)
                    }
                    HStack(spacing: 1) {
                        cover(artworks[2], dimension: (size - 1) / 2)
                        cover(artworks[3], dimension: (size - 1) / 2)
                    }
                }
            } else if let first = artworks.first {
                cover(first, dimension: size)
            } else {
                Image(systemName: "music.note.list")
                    .font(.system(size: size * 0.31, weight: .light))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityHidden(true)
    }
}
