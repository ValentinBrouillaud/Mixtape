import SwiftUI

struct DownloadMissingSongsView: View {
    @Bindable var viewModel: DownloadsViewModel
    let playlist: DownloadedPlaylist
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if viewModel.recoveringPlaylists.contains(playlist.id) {
                        ProgressView("Récupération de la liste…")
                    } else {
                        Button("Télécharger les titres manquants", systemImage: "arrow.down.circle") {
                            viewModel.recoverMissingSongs(for: playlist)
                        }
                        .disabled(viewModel.missingSongs(for: playlist).isEmpty)
                    }
                    if let error = viewModel.recoveryError {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Les titres introuvables restent signalés. La limite de stockage et l’option Wi-Fi s’appliquent.")
                }
                Section {
                    ForEach(viewModel.missingSongs(for: playlist)) { song in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(song.title)
                            if !song.artist.isEmpty { Text(song.artist).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                } header: { Text("Titres absents de cet iPhone") }
            }
            .mixtapeScreenStyle()
            .navigationTitle(playlist.title)
            .task { await viewModel.loadMissingSongMetadata(for: playlist) }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Terminé") { dismiss() } } }
        }
    }
}
