import Foundation
import SwiftUI

/// A simulator-only fixture for shared Mixtape layouts and Apple's native bars.
/// It has no audio backend, account, network access, widget extension or library.
/// Screenshots from this harness must be identified separately from the real app.
@main
@MainActor
struct MixtapeGlassPreviewApp: App {
    private let options = GlassPreviewOptions(arguments: ProcessInfo.processInfo.arguments)

    var body: some Scene {
        WindowGroup {
            GlassPreviewRoot(options: options)
                .preferredColorScheme(options.isDark ? .dark : .light)
                .environment(\.mixtapePreviewReduceTransparency, options.reduceTransparency)
                .environment(\.dynamicTypeSize, options.largeText ? .accessibility2 : .large)
        }
    }
}

private struct GlassPreviewOptions {
    let isDark: Bool
    let screen: String
    let reduceTransparency: Bool
    let largeText: Bool
    let hasTrack: Bool
    let panel: GlassPreviewPanel?

    init(arguments: [String]) {
        func value(after option: String) -> String? {
            guard let index = arguments.firstIndex(of: option), arguments.indices.contains(index + 1),
                  !arguments[index + 1].hasPrefix("--") else { return nil }
            return arguments[index + 1]
        }
        isDark = value(after: "--theme") != "light"
        screen = value(after: "--screen") ?? "home"
        if arguments.contains("--reduce-transparency") {
            reduceTransparency = value(after: "--reduce-transparency") != "false"
        } else {
            reduceTransparency = false
        }
        largeText = arguments.contains("--large-text")
        hasTrack = !arguments.contains("--no-track")
        switch value(after: "--panel") {
        case "queue": panel = .queue
        case "lyrics": panel = .lyrics
        default: panel = nil
        }
    }
}

private enum GlassPreviewTab: Hashable {
    case home, discovery, library, search

    init(screen: String) {
        switch screen {
        case "discovery": self = .discovery
        case "library": self = .library
        case "search": self = .search
        default: self = .home
        }
    }
}

private enum GlassPreviewPanel: Equatable {
    case lyrics, queue
}

private struct GlassPreviewRoot: View {
    let options: GlassPreviewOptions
    @State private var selectedTab: GlassPreviewTab
    @State private var isPlaying = true
    @State private var hasTrack: Bool
    @State private var currentIndex = 0
    @State private var showPlayer = false
    @State private var panel: GlassPreviewPanel?
    @State private var progress = 0.3
    @State private var shuffle = false
    @State private var repeatEnabled = false
    @State private var query = ""
    private let titles = ["Minuit sur la route", "Écho", "Les jours bleus", "Au grand air"]

    init(options: GlassPreviewOptions) {
        self.options = options
        _selectedTab = State(initialValue: GlassPreviewTab(screen: options.screen))
        _hasTrack = State(initialValue: options.hasTrack)
        _panel = State(initialValue: options.panel)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Accueil", systemImage: "house", value: GlassPreviewTab.home) {
                home
            }
            Tab("Découverte", systemImage: "safari", value: GlassPreviewTab.discovery) {
                collection(title: "Découverte", heading: "Pour vos prochaines écoutes")
            }
            Tab("Bibliothèque", systemImage: "square.stack.fill", value: GlassPreviewTab.library) {
                collection(title: "Bibliothèque", heading: "Vos favoris")
            }
            Tab("Recherche", systemImage: "magnifyingglass", value: GlassPreviewTab.search, role: .search) {
                collection(title: "Recherche", heading: query.isEmpty ? "À découvrir" : "Résultats")
                    .searchable(text: $query, prompt: "Titres, artistes et playlists")
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .modifier(GlassPreviewAccessory(isEnabled: hasTrack) {
            GlassPreviewMiniPlayer(title: titles[currentIndex], isPlaying: isPlaying,
                currentIndex: currentIndex, onOpen: { showPlayer = true },
                onPlayPause: { isPlaying.toggle() }, onNext: nextTrack)
        })
        .tint(MixtapePalette.accent)
        .fullScreenCover(isPresented: $showPlayer) {
            fullPlayer
                .preferredColorScheme(options.isDark ? .dark : .light)
                .environment(\.mixtapePreviewReduceTransparency, options.reduceTransparency)
                .environment(\.dynamicTypeSize, options.largeText ? .accessibility2 : .large)
        }
        .task {
            if options.screen == "player" { showPlayer = true }
        }
    }

    private var home: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Écoutés récemment").font(.title2.bold())
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            ForEach(titles.indices, id: \.self) { index in
                                MixtapeRecentTile(title: titles[index], onPlay: { selectTrack(index) }) {
                                    GlassPreviewArtwork(index: index)
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Pour vous").font(.title2.bold())
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 16) {
                                ForEach(1..<4) { index in
                                    artworkCard(index: index)
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Vos découvertes").font(.title2.bold())
                        ForEach(0..<8, id: \.self) { index in
                            trackRow(index: index % titles.count)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .mixtapeScreenStyle()
            .navigationTitle("Accueil")
            .toolbar { profileToolbar }
        }
    }

    private func collection(title: String, heading: String) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(heading).font(.title2.bold())
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 20) {
                        ForEach(titles.indices, id: \.self) { index in
                            artworkCard(index: index)
                        }
                    }
                    ForEach(0..<8, id: \.self) { index in
                        trackRow(index: index % titles.count)
                    }
                }
                .padding(20)
            }
            .mixtapeScreenStyle()
            .navigationTitle(title)
            .toolbar { profileToolbar }
        }
    }

    @ToolbarContentBuilder
    private var profileToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Accueil", systemImage: "house") { selectedTab = .home }
                Button("Bibliothèque", systemImage: "square.stack") { selectedTab = .library }
            } label: {
                Image(systemName: "person.crop.circle")
            }
            .accessibilityLabel("Profil")
        }
    }

    private func artworkCard(index: Int) -> some View {
        Button { selectTrack(index) } label: {
            VStack(alignment: .leading, spacing: 8) {
                GlassPreviewArtwork(index: index)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                Text(titles[index]).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("Nova").font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 156)
            .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
    }

    private func trackRow(index: Int) -> some View {
        Button { selectTrack(index) } label: {
            HStack(spacing: 12) {
                GlassPreviewArtwork(index: index).frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text(titles[index]).font(.subheadline.weight(.semibold))
                    Text("Nova").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "ellipsis").foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var fullPlayer: some View {
        MixtapeFullPlayerLayout(sourceTitle: "Les favoris", showsPanel: panel != nil,
            onDismiss: { showPlayer = false }) {
            GlassPreviewArtwork(index: currentIndex)
        } info: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(titles[currentIndex]).font(.title3.weight(.semibold)).lineLimit(1)
                    Text("Nova").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Menu {
                    Button("File d’attente", systemImage: "list.bullet") { panel = .queue }
                    Button("Paroles", systemImage: "quote.bubble") { panel = .lyrics }
                } label: {
                    Image(systemName: "ellipsis").font(.title3).frame(width: 36, height: 44)
                }
                .accessibilityLabel("Options du morceau")
            }
        } progress: {
            VStack(spacing: 4) {
                Slider(value: $progress, in: 0...1).tint(MixtapePalette.accent)
                HStack {
                    Text(time(progress * 210))
                    Spacer()
                    Text("−" + time((1 - progress) * 210))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        } controls: {
            HStack(spacing: 40) {
                Button { previousTrack() } label: {
                    Image(systemName: "backward.fill").font(.title2).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Précédent")
                Button { isPlaying.toggle() } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2.bold()).foregroundStyle(.white)
                        .frame(width: 60, height: 60)
                        .background(MixtapePalette.accent, in: Circle())
                }
                .accessibilityLabel(isPlaying ? "Pause" : "Lecture")
                Button { nextTrack() } label: {
                    Image(systemName: "forward.fill").font(.title2).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Suivant")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
        } actions: {
            HStack(spacing: 20) {
                actionButton("shuffle", label: "Aléatoire", selected: shuffle) { shuffle.toggle() }
                actionButton("quote.bubble.fill", label: "Paroles", selected: panel == .lyrics) {
                    panel = panel == .lyrics ? nil : .lyrics
                }
                actionButton("list.bullet", label: "File d’attente", selected: panel == .queue) {
                    panel = panel == .queue ? nil : .queue
                }
                actionButton("repeat", label: "Répétition", selected: repeatEnabled) { repeatEnabled.toggle() }
            }
        } panel: {
            if panel == .queue {
                List {
                    Section("À suivre") {
                        ForEach(0..<12, id: \.self) { index in
                            trackRow(index: index % titles.count)
                                .listRowBackground(Color.clear)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("La nuit nous emporte").foregroundStyle(MixtapePalette.accent)
                        Text("Les lumières défilent")
                        Text("Et la musique nous suit")
                    }
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
            }
        }
        .tint(MixtapePalette.accent)
    }

    private func actionButton(_ symbol: String, label: String, selected: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3)
                .foregroundStyle(selected ? MixtapePalette.accent : Color.secondary)
                .frame(width: 40, height: 40)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(selected ? "Activé" : "Désactivé")
    }

    private func selectTrack(_ index: Int) {
        currentIndex = index
        hasTrack = true
        isPlaying = true
        progress = 0.3
    }

    private func nextTrack() { selectTrack((currentIndex + 1) % titles.count) }
    private func previousTrack() { selectTrack((currentIndex + titles.count - 1) % titles.count) }

    private func time(_ seconds: Double) -> String {
        let value = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

private struct GlassPreviewMiniPlayer: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let title: String
    let isPlaying: Bool
    let currentIndex: Int
    let onOpen: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void

    var body: some View {
        MixtapeMiniPlayerLayout(title: title, artist: "Nova", isPlaying: isPlaying, fraction: 0.3,
            onOpen: onOpen, onPlayPause: onPlayPause, onNext: onNext,
            embeddedInSystemAccessory: true, isInline: placement == .inline) {
            GlassPreviewArtwork(index: currentIndex)
        }
    }
}

private struct GlassPreviewAccessory<Accessory: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder var accessory: () -> Accessory

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isEnabled, content: accessory)
        } else {
            content.tabViewBottomAccessory {
                if isEnabled { accessory() }
            }
        }
    }
}

private struct GlassPreviewArtwork: View {
    let index: Int
    private let colors: [Color] = [
        Color(red: 0.64, green: 0.14, blue: 0.21),
        Color(red: 0.18, green: 0.32, blue: 0.57),
        Color(red: 0.24, green: 0.40, blue: 0.33),
        Color(red: 0.59, green: 0.37, blue: 0.18)
    ]

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(colors: [colors[index % colors.count], colors[index % colors.count].opacity(0.65)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Circle().fill(.white.opacity(0.18))
                    .frame(width: proxy.size.width * 0.74, height: proxy.size.height * 0.74)
                    .offset(x: proxy.size.width * 0.1, y: proxy.size.height * 0.05)
                Rectangle().fill(.black.opacity(0.16))
                    .frame(width: proxy.size.width * 0.38)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "waveform")
                    .font(.system(size: max(14, proxy.size.width * 0.18), weight: .light))
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}
