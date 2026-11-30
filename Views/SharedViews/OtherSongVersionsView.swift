import FactoryKit
import SwiftUI

/// The presentation belongs to the surrounding screen, not the transient menu.
struct ChooseSongVersionMenuItem: View {
    let song: Song
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) { Label("Choisir une autre version", systemImage: "arrow.triangle.2.circlepath") }
    }
}

struct OtherSongVersionsView: View {
    let song: Song
    var onSelect: ((Song) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var requestedQuery: String
    @State private var results: [Song] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @AppStorage("mixtape.v41.versions.preferredFilter") private var filterRaw = SongVersionFilter.all.rawValue

    init(song: Song, onSelect: ((Song) -> Void)? = nil) {
        self.song = song
        self.onSelect = onSelect
        let initialQuery = (song.title + " " + song.artistsDisplay).trimmingCharacters(in: .whitespacesAndNewlines)
        _query = State(initialValue: initialQuery)
        _requestedQuery = State(initialValue: initialQuery)
    }

    private var filteredResults: [Song] {
        let filter = SongVersionFilter(rawValue: filterRaw) ?? .all
        return results.filter { filter.includes($0) }
    }

    var body: some View {
        List {
            Section("Titre d’origine") { songDetails(song) }
            Section {
                HStack {
                    TextField("Titre et artiste", text: $query)
                        .submitLabel(.search).onSubmit { search() }
                    Button { search() } label: { Image(systemName: "magnifyingglass").frame(width: 40, height: 40) }
                        .accessibilityLabel("Rechercher d’autres versions")
                        .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Picker("Versions", selection: $filterRaw) {
                    ForEach(SongVersionFilter.allCases) { filter in Text(filter.label).tag(filter.rawValue) }
                }
            } footer: {
                Text("Audio et clip proviennent des métadonnées YouTube. Les mentions live et remix se basent sur le titre ; vérifiez la durée avant de choisir.")
            }
            Section(onSelect == nil ? "Choisir et écouter" : "Choisir la version à conserver") {
                if isLoading { HStack { Spacer(); ProgressView(); Spacer() } }
                else if let errorMessage {
                    Text(errorMessage).foregroundStyle(.secondary)
                    Button("Réessayer") { Task { await load() } }
                } else if filteredResults.isEmpty {
                    Text("Aucune autre version avec ce filtre.").foregroundStyle(.secondary)
                    if filterRaw != SongVersionFilter.all.rawValue {
                        Button("Afficher toutes les versions") { filterRaw = SongVersionFilter.all.rawValue }
                    }
                } else {
                    ForEach(filteredResults, id: \.videoId) { result in
                        Button { choose(result) } label: { songDetails(result) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                DownloadContextMenuItems(song: result)
                                QueueContextMenuItems(song: result)
                                MixtapeQuickAddMenu(song: result)
                            }
                    }
                }
            }
        }
        .listStyle(.plain)
        .mixtapeScreenStyle()
        .navigationTitle("Autres versions")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
        .task(id: requestedQuery) { await load() }
    }

    private func songDetails(_ value: Song) -> some View {
        HStack(spacing: 12) {
            RemoteImage(url: value.thumbnailURL) { Rectangle().fill(.quaternary) }
                .aspectRatio(contentMode: .fill).frame(width: 50, height: 50).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 4) {
                Text(value.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                Text(value.artistsDisplay).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 8) {
                    if let kind = SongVersionFilter.description(for: value) { Text(kind) }
                    if let duration = value.duration, duration.isFinite, duration >= 0 { Text(value.durationDisplay) }
                }.font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 4)
    }

    private func search() {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if value == requestedQuery {
            if !isLoading { Task { await load() } }
        }
        else { requestedQuery = value }
    }

    private func load() async {
        let requested = requestedQuery
        isLoading = true
        errorMessage = nil
        do {
            let response = try await Container.shared.ytMusicClient().search(query: requested)
            guard !Task.isCancelled, requestedQuery == requested else { return }
            var seen = Set<String>()
            results = response.songs.filter { $0.videoId != song.videoId && seen.insert($0.videoId).inserted }
        } catch {
            guard !Task.isCancelled, requestedQuery == requested else { return }
            errorMessage = "La recherche de versions est indisponible. Vérifiez la connexion puis réessayez."
        }
        if !Task.isCancelled, requestedQuery == requested { isLoading = false }
    }

    private func choose(_ chosen: Song) {
        if let onSelect { onSelect(chosen) }
        else { Task { await Container.shared.playerManager().play(song: chosen) } }
        dismiss()
    }
}

private enum SongVersionFilter: String, CaseIterable, Identifiable {
    case all, audio, clip, live, remix
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "Toutes"; case .audio: "Audio"; case .clip: "Clip officiel"
        case .live: "Mention live"; case .remix: "Mention remix"
        }
    }

    func includes(_ song: Song) -> Bool {
        let words = MixtapeLibraryText.normalized(song.title).components(separatedBy: CharacterSet.alphanumerics.inverted)
        switch self {
        case .all: return true
        case .audio: return song.videoType == .atv
        case .clip: return song.videoType == .omv
        case .live: return words.contains("live") || words.contains("concert")
        case .remix: return words.contains("remix")
        }
    }

    static func description(for song: Song) -> String? {
        switch song.videoType { case .atv: "Audio"; case .omv: "Clip officiel"; case .ugc: "Vidéo"; case nil: nil }
    }
}
