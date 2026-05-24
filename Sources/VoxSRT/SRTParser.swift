import Foundation

struct SRTEntry: Identifiable {
    let id = UUID()
    let index: Int
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String

    var startFormatted: String { formatTime(startTime) }
    var endFormatted: String   { formatTime(endTime) }
    var duration: TimeInterval { endTime - startTime }

    private func formatTime(_ t: TimeInterval) -> String {
        let m = Int(t) / 60
        let s = Int(t) % 60
        let cs = Int((t - Double(Int(t))) * 100)
        return String(format: "%02d:%02d.%02d", m, s, cs)
    }
}

enum SRTParser {
    static func parse(_ content: String) -> [SRTEntry] {
        let blocks = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")

        return blocks.compactMap { block in
            let lines = block
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: "\n")
            guard lines.count >= 3 else { return nil }

            guard let idx = Int(lines[0].trimmingCharacters(in: .whitespaces)) else { return nil }

            let timeParts = lines[1].components(separatedBy: " --> ")
            guard timeParts.count == 2,
                  let start = parseTime(timeParts[0]),
                  let end   = parseTime(timeParts[1]) else { return nil }

            let text = lines[2...].joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }

            return SRTEntry(index: idx, startTime: start, endTime: end, text: text)
        }
        .sorted { $0.startTime < $1.startTime }
    }

    private static func parseTime(_ raw: String) -> TimeInterval? {
        let s = raw
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        let parts = s.components(separatedBy: ":")
        guard parts.count == 3,
              let h   = Double(parts[0]),
              let m   = Double(parts[1]),
              let sec = Double(parts[2]) else { return nil }
        return h * 3600 + m * 60 + sec
    }
}
