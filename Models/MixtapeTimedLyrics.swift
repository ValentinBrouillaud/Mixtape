import Foundation

nonisolated struct MixtapeTimedLyricLine: Codable, Equatable, Identifiable, Sendable {
    let id: Int
    let time: TimeInterval
    let text: String
}

nonisolated enum MixtapeTimedLyrics {
    static let maximumBytes = 256 * 1024
    enum InvalidLyrics: LocalizedError {
        case tooLarge, noTimestamps
        var errorDescription: String? {
            switch self {
            case .tooLarge: "Le fichier de paroles dépasse 256 Ko."
            case .noTimestamps: "Aucune ligne horodatée valide n’a été trouvée dans ce fichier LRC."
            }
        }
    }

    static func parse(_ text: String) throws -> [MixtapeTimedLyricLine] {
        guard text.utf8.count <= maximumBytes else { throw InvalidLyrics.tooLarge }
        let regex = try NSRegularExpression(pattern: #"\[(\d{1,3}):([0-5]\d)(?:[.:](\d{1,3}))?\]"#)
        let offsetRegex = try NSRegularExpression(pattern: #"(?i)\[offset:\s*([+-]?\d+)\s*\]"#)
        let range = NSRange(text.startIndex..., in: text)
        var offset: Double = 0
        if let match = offsetRegex.firstMatch(in: text, range: range),
           let r = Range(match.range(at: 1), in: text), let milliseconds = Double(text[r]), abs(milliseconds) <= 60000 {
            offset = milliseconds / 1000
        }
        var values: [(Double, String, Int)] = []
        for raw in text.components(separatedBy: .newlines) {
            let matches = regex.matches(in: raw, range: NSRange(raw.startIndex..., in: raw))
            guard let last = matches.last, let end = Range(last.range, in: raw)?.upperBound else { continue }
            let caption = String(raw[end...]).trimmingCharacters(in: .whitespacesAndNewlines)
            for match in matches {
                guard let minuteRange = Range(match.range(at: 1), in: raw),
                      let secondRange = Range(match.range(at: 2), in: raw),
                      let minutes = Double(raw[minuteRange]), let seconds = Double(raw[secondRange]) else { continue }
                var fraction: Double = 0
                if let r = Range(match.range(at: 3), in: raw), let value = Double(raw[r]) {
                    fraction = value / pow(10, Double(raw[r].count))
                }
                values.append((max(0, minutes * 60 + seconds + fraction + offset), caption, values.count))
            }
        }
        guard !values.isEmpty else { throw InvalidLyrics.noTimestamps }
        values.sort { $0.0 == $1.0 ? $0.2 < $1.2 : $0.0 < $1.0 }
        // Multiple captions sharing one timestamp remain visible together.
        var grouped: [(Double, String)] = []
        for value in values {
            if let last = grouped.last, last.0 == value.0 {
                grouped[grouped.count - 1].1 += "\n" + value.1
            } else { grouped.append((value.0, value.1)) }
        }
        return grouped.enumerated().map { .init(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }

    static func activeIndex(in lines: [MixtapeTimedLyricLine], position: TimeInterval) -> Int? {
        guard position.isFinite, !lines.isEmpty, position >= lines[0].time else { return nil }
        var low = 0, high = lines.count
        while low < high {
            let mid = low + (high - low) / 2
            if lines[mid].time <= position { low = mid + 1 } else { high = mid }
        }
        return low - 1
    }
}
