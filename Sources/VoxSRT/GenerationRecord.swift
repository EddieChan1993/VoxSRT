import Foundation

struct GenerationRecord: Identifiable, Codable {
    let id: UUID
    let index: Int              // 全局递增编号，从 1 开始
    let date: Date
    let textPreview: String
    let audioURL: URL
    let waveformSamples: [Float]   // normalized 0…1, ~150 samples
    let duration: TimeInterval
    let sourceFileName: String     // SRT filename or ""

    init(index: Int, date: Date, textPreview: String, audioURL: URL,
         waveformSamples: [Float], duration: TimeInterval, sourceFileName: String) {
        self.id             = UUID()
        self.index          = index
        self.date           = date
        self.textPreview    = textPreview
        self.audioURL       = audioURL
        self.waveformSamples = waveformSamples
        self.duration       = duration
        self.sourceFileName = sourceFileName
    }

    var indexLabel: String { String(format: "#%03d", index) }

    var durationFormatted: String {
        let m = Int(duration) / 60, s = Int(duration) % 60
        return m > 0 ? "\(m)'\(s)\"" : "\(s)s"
    }

    var dateFormatted: String {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }

    var suggestedFileName: String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmmss"
        return "VoxSRT_\(indexLabel)_\(f.string(from: date)).wav"
    }
}
