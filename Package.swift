// swift-tools-version: 6.2
import PackageDescription

// HTTP and AVFoundation decoding tests run on macOS without a simulator,
// signing, audio hardware or an external music-service account.
let package = Package(
    name: "NativeAudioTransport",
    platforms: [.macOS(.v15)],
    products: [.library(name: "NativeAudioTransport", targets: ["NativeAudioTransport"])],
    targets: [
        .target(
            name: "NativeAudioTransport",
            path: ".",
            sources: [
                "Services/Player/HTTPAudioRangeClient.swift",
                "Services/Player/HTTPAudioResourceLoader.swift",
                "Services/Player/MixtapeHTTPAudioTransfer.swift",
                "Services/API/Models/PlayerResponse.swift",
                "Services/Charts/RegionalChartDirectory.swift",
                "Services/History/ListeningHistoryPolicy.swift",
                "Services/History/HistoryThumbnail.swift",
                "Services/Download/DownloadedAudioProcessor.swift",
                "Models/PlaybackQueue.swift",
                "Models/MixtapeBackupArchive.swift",
                "Models/MixtapeTimedLyrics.swift",
                "Models/PlaybackComfortPolicy.swift",
                "Models/MixtapeLibraryPolicy.swift",
                "Services/Download/DownloadAdmissionPolicy.swift",
                "Services/Download/DownloadPreferences.swift",
            ]
        ),
        .testTarget(
            name: "NativeAudioTransportTests",
            dependencies: ["NativeAudioTransport"],
            path: "Tests/NativeAudioTransportTests",
            exclude: ["Fixtures"]
        ),
        .target(name: "ArtistNavigation", path: "Models/YTMusic", sources: ["Artist.swift", "Song.swift", "Album.swift", "LikeStatus.swift"]),
        .testTarget(name: "ArtistNavigationTests", dependencies: ["ArtistNavigation"], path: "Tests/ArtistNavigationTests"),
        .target(name: "SharedWidgetModel", path: "SharedWidgets"),
        .testTarget(name: "WidgetSnapshotTests", dependencies: ["SharedWidgetModel"], path: "Tests/WidgetSnapshotTests"),
    ]
)
