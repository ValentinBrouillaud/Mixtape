#if !IOS18_COMPAT
import FoundationModels
#endif
import SwiftUI
import UniformTypeIdentifiers
import FactoryKit
import os

/// Right sidebar panel displaying lyrics for the current track.
struct LyricsView: View {
    @Injected(\.playerManager) private var playerManager
    @Injected(\.ytMusicClient) private var client

    @State private var lyrics: Lyrics?
    @State private var isLoading = false
    @State private var lastLoadedVideoId: String?
    @State private var timedLines: [MixtapeTimedLyricLine] = []
    @State private var hasImportedLyrics = false
    @State private var followLyrics = true
    @State private var showLyricsImport = false
    @State private var importingVideoID: String?
    @State private var importError: String?
    @State private var showImportError = false

#if !IOS18_COMPAT
    // AI explanation state
    @State private var lyricsSummary: LyricsSummary?
    @State private var partialSummary: LyricsSummary.PartiallyGenerated?
    @State private var isExplaining = false
    @State private var showExplanation = false
    @State private var explanationError: String?

#endif
    private let logger = DiagnosticsLogger.ai

    var body: some View {
        VStack(spacing: 0) {
            // Header
            self.headerView

            // Content
            self.contentView
        }
        #if os(macOS)
        .frame(minWidth: 280, maxWidth: 280)
        #endif
        .onChange(of: playerManager.currentTrack?.videoId) { _, newVideoId in
            if newVideoId == nil {
                timedLines = []; lyrics = nil; lastLoadedVideoId = nil
                hasImportedLyrics = false; isLoading = false
            }
            if let videoId = newVideoId, videoId != lastLoadedVideoId {
#if !IOS18_COMPAT
                // Reset explanation when track changes
                self.lyricsSummary = nil
                self.partialSummary = nil
                self.showExplanation = false
                self.explanationError = nil
#endif
                Task {
                    await self.loadLyrics(for: videoId)
                }
            }
        }
        .task {
            if let videoId = playerManager.currentTrack?.videoId {
                await self.loadLyrics(for: videoId)
            }
        }
        .fileImporter(isPresented: $showLyricsImport, allowedContentTypes: [.data, .plainText]) { result in
            do {
                guard let videoID = importingVideoID else { return }
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= MixtapeTimedLyrics.maximumBytes else { throw MixtapeTimedLyrics.InvalidLyrics.tooLarge }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: MixtapeTimedLyrics.maximumBytes + 1) ?? Data()
                guard data.count <= MixtapeTimedLyrics.maximumBytes else { throw MixtapeTimedLyrics.InvalidLyrics.tooLarge }
                guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                let parsed = try MixtapeTimedLyricsStore.save(text, for: videoID)
                if playerManager.currentTrack?.videoId == videoID {
                    timedLines = parsed
                    hasImportedLyrics = true
                }
            } catch {
                importError = error.localizedDescription
                showImportError = true
            }
        }
        .alert("Paroles synchronisées", isPresented: $showImportError) { Button("OK") {} } message: {
            Text(importError ?? "")
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack {
            Text("Lyrics")
                .font(.headline)
                .foregroundStyle(.primary)
            Spacer()
            Menu {
                Toggle("Suivre la lecture", isOn: $followLyrics)
                Button("Importer un fichier LRC", systemImage: "square.and.arrow.down") {
                    importingVideoID = playerManager.currentTrack?.videoId
                    showLyricsImport = importingVideoID != nil
                }
                if hasImportedLyrics {
                    Button("Retirer les paroles importées", role: .destructive) {
                        guard let id = playerManager.currentTrack?.videoId else { return }
                        do {
                            try MixtapeTimedLyricsStore.remove(for: id)
                            timedLines = []; hasImportedLyrics = false
                            Task { await loadLyrics(for: id) }
                        } catch { importError = error.localizedDescription; showImportError = true }
                    }
                }
            } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
            .accessibilityLabel("Options des paroles")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    // MARK: - Content

    @ViewBuilder
    private var contentView: some View {
        if !timedLines.isEmpty {
            synchronizedLyricsView
        } else if self.isLoading {
            self.loadingView
        } else if let lyrics, lyrics.isAvailable {
            self.lyricsContentView(lyrics)
        } else {
            self.noLyricsView
        }
    }

    private var activeTimedLine: Int? {
        MixtapeTimedLyrics.activeIndex(in: timedLines, position: playerManager.progress)
    }

    private var synchronizedLyricsView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    Text("Paroles horodatées · toucher une ligne pour écouter ce passage")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(timedLines) { line in
                        Button {
                            Task { await playerManager.seek(to: line.time) }
                        } label: {
                            Text(line.text.isEmpty ? "♪" : line.text)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(activeTimedLine == line.id ? MixtapePalette.accent : Color.secondary)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain).id(line.id)
                        .accessibilityAddTraits(activeTimedLine == line.id ? .isSelected : [])
                    }
                }.padding(16)
            }
            .onChange(of: activeTimedLine, initial: true) { _, id in
                if followLyrics, let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
            .onChange(of: followLyrics) { _, value in
                if value, let id = activeTimedLine { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }

    private var loadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.regular)
                .frame(width: 20, height: 20)
            Text("Loading lyrics...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func lyricsContentView(_ lyrics: Lyrics) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Lyrics text
                Text(lyrics.text)
                    .font(.body).fontWeight(.medium)
                    .lineSpacing(8)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 20)

                // Source attribution
                if let source = lyrics.source {
                    Divider()
                        .padding(.horizontal, 16)

                    Text(source)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
            }
            .scrollClipDisabled()
        }
        .scrollContentBackground(.hidden)
    }

#if !IOS18_COMPAT
    private func explanationSection(_ summary: LyricsSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Mood
            HStack(spacing: 8) {
                Image(systemName: "heart.circle.fill")
                    .foregroundStyle(.pink)
                Text(summary.mood.capitalized)
                    .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            // Themes
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(summary.themes, id: \.self) { theme in
                        Text(theme)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(MixtapePalette.accent.opacity(0.2))
                            .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 16)
            }

            // Explanation
            Text(summary.explanation)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
        .background(MixtapePalette.accent.opacity(0.05))
    }

    /// Shows partial content as it streams in from the AI.
    private func streamingExplanationSection(_ partial: LyricsSummary.PartiallyGenerated) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Mood (shows when available)
            HStack(spacing: 8) {
                Image(systemName: "heart.circle.fill")
                    .foregroundStyle(.pink)
                if let mood = partial.mood {
                    Text(mood.capitalized)
                        .font(.subheadline.weight(.medium))
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                        .frame(width: 10, height: 10)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            // Themes (shows as they arrive)
            if let themes = partial.themes, !themes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(themes, id: \.self) { theme in
                            Text(theme)
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(MixtapePalette.accent.opacity(0.2))
                                .clipShape(Capsule())
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }

            // Explanation (shows progressively)
            if let explanation = partial.explanation {
                Text(explanation)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                        .frame(width: 10, height: 10)
                    Text("Analyzing...")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
        .background(MixtapePalette.accent.opacity(0.05))
    }

#endif
    private var noLyricsView: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)

            Text("No Lyrics Available")
                .font(.headline)
                .foregroundStyle(.secondary)

            Text("There aren't any lyrics available for this song.")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Data Loading

    private func loadLyrics(for videoId: String) async {
        self.isLoading = true
        self.lastLoadedVideoId = videoId
        self.lyrics = nil
        let savedLines = MixtapeTimedLyricsStore.load(for: videoId)
        self.timedLines = savedLines ?? []
        self.hasImportedLyrics = savedLines != nil
        if savedLines != nil { self.isLoading = false; return }

        do {
            let fetchedLyrics = try await client.getLyrics(videoId: videoId)
            // Only update if still relevant (user hasn't changed tracks)
            if playerManager.currentTrack?.videoId == videoId, !hasImportedLyrics {
                self.lyrics = fetchedLyrics
                if let parsed = try? MixtapeTimedLyrics.parse(fetchedLyrics.text) { timedLines = parsed }
            }
        } catch {
            DiagnosticsLogger.api.error("Failed to load lyrics: \(error.localizedDescription)")
            if playerManager.currentTrack?.videoId == videoId { self.lyrics = .unavailable }
        }

        if playerManager.currentTrack?.videoId == videoId { self.isLoading = false }
    }

}
