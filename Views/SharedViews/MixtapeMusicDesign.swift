import SwiftUI

private struct MixtapePreviewReduceTransparencyKey: EnvironmentKey {
    nonisolated static let defaultValue: Bool = false
}

extension EnvironmentValues {
    /// Fixture-only request to exercise the opaque presentation. A false value
    /// never overrides the user's actual Reduce Transparency setting.
    var mixtapePreviewReduceTransparency: Bool {
        get { self[MixtapePreviewReduceTransparencyKey.self] }
        set { self[MixtapePreviewReduceTransparencyKey.self] = newValue }
    }
}

enum MixtapeMainTab: String, CaseIterable, Identifiable {
    case home, discovery, library, search
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self { case .home: "Home"; case .discovery: "Discovery"; case .library: "Library"; case .search: "Search" }
    }
    func icon(selected: Bool) -> String {
        switch self {
        case .home: selected ? "house.fill" : "house"
        case .discovery: selected ? "safari.fill" : "safari"
        case .library: selected ? "square.stack.fill" : "square.stack"
        case .search: "magnifyingglass"
        }
    }
}

struct MixtapeRecentTile<Artwork: View>: View {
    let title: String
    let onPlay: () -> Void
    @ViewBuilder var artwork: () -> Artwork

    var body: some View {
        Button(action: onPlay) {
            HStack(spacing: 8) {
                artwork().frame(width: 52, height: 52).clipped()
                Text(title).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 8)
            }
            .mixtapeCard()
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct MixtapeBottomNavigation: View {
    @Environment(\.colorScheme) private var scheme
    let selected: MixtapeMainTab
    let onSelect: (MixtapeMainTab) -> Void
    var body: some View {
        HStack(spacing: 0) {
            ForEach(MixtapeMainTab.allCases) { tab in
                Button { onSelect(tab) } label: {
                    VStack(spacing: 5) {
                        Image(systemName: tab.icon(selected: tab == selected))
                            .font(.system(size: 21, weight: tab == selected ? .semibold : .regular))
                        Text(tab.title).font(.system(size: 10, weight: tab == selected ? .semibold : .medium))
                    }
                    .foregroundStyle(tab == selected ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 8)
        .background(MixtapePalette.background(scheme))
    }
}

/// The mini-player's actual layout, with callbacks supplied by the player view.
/// Keeping presentation independent makes light/dark layout previews possible.
struct MixtapeMiniPlayerLayout<Artwork: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let artist: String
    let isPlaying: Bool
    let fraction: Double
    let onOpen: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void
    var onError: (() -> Void)? = nil
    var onOpenWeb: (() -> Void)? = nil
    /// The native tab accessory supplies its own Liquid Glass background.
    var embeddedInSystemAccessory: Bool = false
    var isInline: Bool = false
    @ViewBuilder var artwork: () -> Artwork

    var body: some View {
        Group {
            if embeddedInSystemAccessory {
                playerContent
            } else {
                playerContent.mixtapeGlassSurface(cornerRadius: 28)
            }
        }
    }

    private var playerContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: isInline ? 8 : 10) {
                Button(action: onOpen) {
                    HStack(spacing: isInline ? 8 : 10) {
                        artwork().frame(width: isInline ? 28 : 40, height: isInline ? 28 : 40)
                            .clipShape(RoundedRectangle(cornerRadius: isInline ? 8 : 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title).font(.system(size: isInline ? 13 : 14, weight: .semibold))
                                .foregroundStyle(.primary).lineLimit(1)
                            if !isInline {
                                Text(artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if !isInline, let onError {
                    Button(action: onError) {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(MixtapePalette.accent)
                            .frame(width: 32, height: 44)
                    }
                        .accessibilityLabel("Diagnostic audio")
                }
                if !isInline, let onOpenWeb {
                    Button(action: onOpenWeb) {
                        Image(systemName: "globe").font(.system(size: 18)).frame(width: 32, height: 44)
                    }
                        .accessibilityLabel("Afficher YouTube Music")
                }
                if isInline, onError != nil || onOpenWeb != nil {
                    Menu {
                        if let onError {
                            Button(action: onError) { Label("Diagnostic audio", systemImage: "exclamationmark.circle") }
                        }
                        if let onOpenWeb {
                            Button(action: onOpenWeb) { Label("Afficher YouTube Music", systemImage: "globe") }
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 17)).frame(width: 32, height: 44)
                    }
                    .accessibilityLabel("Options du lecteur")
                }
                Button(action: onPlayPause) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: isInline ? 17 : 21, weight: .semibold)).frame(width: 44, height: 44)
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                }
                .accessibilityLabel(Text(isPlaying ? "Pause" : "Play", tableName: "MixtapeTheme"))
                if !isInline {
                    Button(action: onNext) {
                        Image(systemName: "forward.end.fill").font(.system(size: 17)).frame(width: 36, height: 44)
                    }.accessibilityLabel("Next")
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, isInline ? 12 : 14).padding(.vertical, isInline ? 0 : 5)
            if !isInline {
                GeometryReader { proxy in
                    Capsule().fill(Color.primary.opacity(0.12)).overlay(alignment: .leading) {
                        Capsule().fill(MixtapePalette.accent)
                            .frame(width: proxy.size.width * min(1, max(0, fraction.isFinite ? fraction : 0)))
                    }
                }
                .frame(height: 2).padding(.horizontal, 16)
                .padding(.bottom, 6).accessibilityHidden(true)
            }
        }
    }
}

struct MixtapeFullPlayerLayout<Artwork: View, Info: View, Progress: View, Controls: View, Actions: View, Panel: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.mixtapePreviewReduceTransparency) private var previewReduceTransparency
    let sourceTitle: String
    let showsPanel: Bool
    let onDismiss: () -> Void
    @ViewBuilder var artwork: () -> Artwork
    @ViewBuilder var info: () -> Info
    @ViewBuilder var progress: () -> Progress
    @ViewBuilder var controls: () -> Controls
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var panel: () -> Panel

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 700
            let size = max(120, min(min(proxy.size.width, 520) - 48, proxy.size.height - (compact ? 415 : 475)))
            Group {
                if typeSize.isAccessibilitySize || proxy.size.height < 530 {
                    ScrollView {
                        content(size: size, compact: compact,
                            panelHeight: max(240, min(420, proxy.size.height * 0.52)))
                    }
                } else {
                    content(size: size, compact: compact)
                }
            }
            .frame(maxWidth: 520, maxHeight: .infinity, alignment: .top)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            MixtapeImmersiveBackground(emphasized: true)
            if !(reduceTransparency || previewReduceTransparency) {
                GeometryReader { proxy in
                    artwork()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .blur(radius: 70)
                        .scaleEffect(1.15)
                        .opacity(scheme == .dark ? 0.24 : 0.10)
                }
                .clipped()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.9), value: showsPanel)
    }

    private func content(size: CGFloat, compact: Bool, panelHeight: CGFloat? = nil) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onDismiss) {
                    Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .mixtapeGlassSurface(cornerRadius: 22, interactive: true)
                .accessibilityLabel("Close")
                Spacer(minLength: 4)
                VStack(spacing: 2) {
                    Text("Now playing", tableName: "MixtapeTheme").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    Text(sourceTitle).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                }
                Spacer(minLength: 4)
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            }
            if showsPanel {
                HStack(spacing: 12) {
                    artwork().frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    info()
                }
                .padding(12)
                .mixtapeGlassSurface(cornerRadius: 24)
                .padding(.top, 12)
                Group {
                    if let panelHeight {
                        // List needs a finite viewport inside the outer
                        // accessibility/compact ScrollView.
                        panel().frame(height: panelHeight)
                    } else {
                        panel().frame(maxHeight: .infinity)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .padding(.top, 12)
            } else {
                artwork().frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.15), radius: 24, y: 12)
                    .padding(.top, compact ? 8 : 18)
                info().padding(.top, compact ? 12 : 20)
            }
            progress().padding(.top, compact ? 8 : 12)
            floatingControls(compact: compact).padding(.top, compact ? 10 : 16)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, compact ? 8 : 12)
    }

    @ViewBuilder
    private func floatingControls(compact: Bool) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            GlassEffectContainer(spacing: 12) {
                controlRows(compact: compact)
            }
        } else {
            controlRows(compact: compact)
        }
    }

    private func controlRows(compact: Bool) -> some View {
        VStack(spacing: compact ? 10 : 12) {
            controls().frame(maxWidth: .infinity).frame(height: compact ? 60 : 64)
                .padding(.horizontal, 8).padding(.vertical, compact ? 4 : 6)
                .mixtapeGlassSurface(cornerRadius: 40, interactive: true)
            actions().frame(maxWidth: .infinity).frame(height: 44)
                .padding(.horizontal, 8).padding(.vertical, compact ? 2 : 4)
                .mixtapeGlassSurface(cornerRadius: 28, interactive: true)
        }
    }
}

/// A quiet content backdrop gives floating glass a visible surface to sample.
/// WidgetKit keeps using its own system-managed container background.
struct MixtapeImmersiveBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.mixtapePreviewReduceTransparency) private var previewReduceTransparency
    var emphasized: Bool = false

    var body: some View {
        ZStack {
            MixtapePalette.background(scheme)
            if !(reduceTransparency || previewReduceTransparency) {
                RadialGradient(colors: [MixtapePalette.atmosphereAccent(scheme).opacity(emphasized ? 1 : 0.6), .clear],
                    center: .topLeading, startRadius: 0, endRadius: emphasized ? 720 : 540)
                RadialGradient(colors: [MixtapePalette.atmosphereSecondary(scheme).opacity(emphasized ? 1 : 0.65), .clear],
                    center: .bottomTrailing, startRadius: 0, endRadius: emphasized ? 650 : 500)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct MixtapeScreenStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background { MixtapeImmersiveBackground() }
            .tint(MixtapePalette.accent)
            #if os(iOS)
            .toolbarBackground(.automatic, for: .navigationBar)
            #endif
    }
}

extension View {
    func mixtapeScreenStyle() -> some View { modifier(MixtapeScreenStyle()) }
    func mixtapeCard() -> some View { modifier(MixtapeCardStyle()) }
    func mixtapeGlassSurface(cornerRadius: CGFloat = 24, interactive: Bool = false) -> some View {
        modifier(MixtapeGlassSurface(cornerRadius: cornerRadius, interactive: interactive))
    }
}

private struct MixtapeGlassSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.mixtapePreviewReduceTransparency) private var previewReduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    let cornerRadius: CGFloat
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency || previewReduceTransparency || contrast == .increased {
            content
                .background(MixtapePalette.surface(scheme), in: shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.4 : 0.14), lineWidth: 1) }
        } else if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(.regular.interactive(interactive && !reduceMotion), in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

private struct MixtapeCardStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background(MixtapePalette.surface(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
