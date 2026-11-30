import CryptoKit
import Foundation

@MainActor
enum MixtapeTimedLyricsStore {
    private static func url(for videoID: String) -> URL {
        let name = SHA256.hash(data: Data(videoID.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mixtape/TimedLyrics", isDirectory: true).appendingPathComponent(name + ".lrc")
    }

    static func load(for videoID: String) -> [MixtapeTimedLyricLine]? {
        let file = url(for: videoID)
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= MixtapeTimedLyrics.maximumBytes,
              let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return try? MixtapeTimedLyrics.parse(text)
    }

    static func save(_ text: String, for videoID: String) throws -> [MixtapeTimedLyricLine] {
        let lines = try MixtapeTimedLyrics.parse(text)
        let file = url(for: videoID)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file, options: .atomic)
        return lines
    }

    static func remove(for videoID: String) throws {
        let file = url(for: videoID)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}
