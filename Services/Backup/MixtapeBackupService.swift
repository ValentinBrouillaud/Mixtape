import Foundation
import FactoryKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum MixtapeBackupService {
    static func snapshot() -> MixtapeBackupArchive {
        let settings = MixtapeBackupArchive.allowedSettings.reduce(into: [String: String]()) { result, item in
            let object = UserDefaults.standard.object(forKey: item.key)
            let value = (object as? String) ?? (object as? NSNumber)?.stringValue
            if let value, item.value.contains(value) { result[item.key] = value }
        }
        return MixtapeBackupArchive(createdAt: Date(),
            playlists: MixtapeQuickPlaylists.shared.playlists.map(backupPlaylist),
            history: ListeningHistoryStore.shared.entries.map {
                let credits = ($0.artistCredits ?? []).map { MixtapeBackupArtist(id: $0.id, name: $0.name) }
                let song = MixtapeBackupSong(videoID: $0.videoId, title: $0.title,
                    artists: credits.isEmpty && !$0.artist.isEmpty ? [.init(id: "", name: $0.artist)] : credits,
                    duration: $0.duration, artworkURL: MixtapeBackupArchive.safeArtwork($0.artworkURL))
                return .init(song: song, playedAt: $0.lastPlayedAt)
            }, settings: settings)
    }

    static func restore(_ archive: MixtapeBackupArchive) throws {
        try archive.validate()
        let merged = archive.mergingPlaylists(into: MixtapeQuickPlaylists.shared.playlists.map(backupPlaylist))
        // Validate the merged result before changing any store.
        var validation = archive
        validation.playlists = merged
        try validation.validate()
        let playlists = merged.map {
            MixtapeQuickPlaylist(id: $0.id, name: $0.name, songs: $0.songs.map(song),
                createdAt: $0.createdAt, isPinned: $0.isPinned)
        }
        let restoredHistory = archive.history.map {
            ListeningHistoryEntry(videoId: $0.song.videoID, title: $0.song.title,
                artist: $0.song.artists.map(\.name).joined(separator: ", "),
                artworkURL: $0.song.artworkURL, duration: $0.song.duration,
                lastPlayedAt: $0.playedAt,
                artistCredits: $0.song.artists.map { .init(id: $0.id, name: $0.name) })
        }
        MixtapeQuickPlaylists.shared.replaceAll(playlists)
        ListeningHistoryStore.shared.restore(restoredHistory)
        for (key, value) in archive.settings {
            if key == "mixtape.v41.downloads.storageLimitMegabytes" {
                UserDefaults.standard.set(Int(value) ?? 0, forKey: key)
            } else if MixtapeBackupArchive.allowedSettings[key] == Set(["0", "1"]) {
                UserDefaults.standard.set(value == "1", forKey: key)
            } else { UserDefaults.standard.set(value, forKey: key) }
        }
        WidgetSnapshotBridge.shared.updateAppearance(
            MixtapeAppearance(rawValue: UserDefaults.standard.string(forKey: MixtapeAppearance.defaultsKey) ?? "") ?? .system)
        WidgetSnapshotBridge.shared.refresh()
        Container.shared.downloadManager().refreshDownloadPolicy()
        Container.shared.playerManager().refreshPlaybackComfortPreferences()
    }

    private static func backupPlaylist(_ playlist: MixtapeQuickPlaylist) -> MixtapeBackupPlaylist {
        .init(id: playlist.id, name: playlist.name, songs: playlist.songs.map {
            .init(videoID: $0.videoId, title: $0.title,
                artists: $0.artists.map { .init(id: $0.id, name: $0.name) },
                duration: $0.duration, artworkURL: MixtapeBackupArchive.safeArtwork($0.thumbnailURL),
                likeStatus: $0.likeStatus?.rawValue)
        }, createdAt: playlist.createdAt, isPinned: playlist.isPinned == true)
    }

    private static func song(_ value: MixtapeBackupSong) -> Song {
        Song(id: value.videoID, title: value.title,
            artists: value.artists.map { Artist(id: $0.id, name: $0.name) },
            duration: value.duration, thumbnailURL: value.artworkURL, videoId: value.videoID,
            likeStatus: value.likeStatus.flatMap(LikeStatus.init(rawValue:)))
    }
}

nonisolated struct MixtapeBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct MixtapeBackupSettingsView: View {
    @State private var document: MixtapeBackupDocument?
    @State private var showExport = false
    @State private var showImport = false
    @State private var pending: MixtapeBackupArchive?
    @State private var message: String?
    @State private var showMessage = false

    var body: some View {
        Form {
            Section {
                Button("Exporter une sauvegarde", systemImage: "square.and.arrow.up") {
                    do {
                        document = MixtapeBackupDocument(data: try MixtapeBackupService.snapshot().encoded())
                        showExport = true
                    } catch { report(error.localizedDescription) }
                }
                Button("Restaurer une sauvegarde", systemImage: "square.and.arrow.down") { showImport = true }
            } footer: {
                Text("Playlists locales, épingles, historique et réglages. Les fichiers audio et les connexions aux comptes ne sont pas inclus.")
            }
            if let archive = pending {
                Section {
                    LabeledContent("Playlists", value: "\(archive.playlists.count)")
                    LabeledContent("Morceaux dans les playlists", value: "\(archive.playlists.reduce(0) { $0 + $1.songs.count })")
                    LabeledContent("Historique", value: "\(archive.history.count)")
                    Button("Fusionner avec mes données") {
                        do {
                            try MixtapeBackupService.restore(archive)
                            pending = nil
                            report("Sauvegarde restaurée. Les playlists existantes sont conservées.")
                        } catch { report(error.localizedDescription) }
                    }
                    Button("Annuler", role: .cancel) { pending = nil }
                } header: {
                    Text("Sauvegarde sélectionnée")
                } footer: {
                    Text("Les morceaux manquants seront ajoutés aux playlists correspondantes. Les réglages sauvegardés remplaceront les réglages actuels.")
                }
            }
        }
        .navigationTitle("Sauvegarde et restauration")
        .mixtapeScreenStyle()
        .fileExporter(isPresented: $showExport, document: document, contentType: .json,
            defaultFilename: "Mixtape-sauvegarde") { result in
                if case .failure(let error) = result { report(error.localizedDescription) }
            }
        .fileImporter(isPresented: $showImport, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= MixtapeBackupArchive.maximumBytes else { throw MixtapeBackupArchive.InvalidBackup.tooLarge }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: MixtapeBackupArchive.maximumBytes + 1) ?? Data()
                pending = try MixtapeBackupArchive.decode(data)
            } catch { report(error.localizedDescription) }
        }
        .alert("Sauvegarde Mixtape", isPresented: $showMessage) { Button("OK") {} } message: {
            Text(message ?? "")
        }
    }

    private func report(_ value: String) { message = value; showMessage = true }
}
