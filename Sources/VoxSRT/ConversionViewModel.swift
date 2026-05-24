import Foundation
import AVFoundation
import AppKit
import UniformTypeIdentifiers

@MainActor
class ConversionViewModel: ObservableObject {
    // MARK: - State
    @Published var entries: [SRTEntry] = []
    @Published var fileName = ""
    @Published var isConverting = false
    @Published var progress: Double = 0
    @Published var statusMessage = "拖入 .srt 文件，或点击「打开文件」"
    @Published var convertedBuffer: AVAudioPCMBuffer? = nil
    @Published var isDragTargeted = false

    // MARK: - Settings
    @Published var selectedVoiceID: String = {
        // Default: first Chinese voice, fallback to any available
        let voices = AVSpeechSynthesisVoice.speechVoices()
        let zh = voices.first { $0.language.hasPrefix("zh") }
        return zh?.identifier ?? voices.first?.identifier ?? ""
    }()

    @Published var speechRate: Float = AVSpeechUtteranceDefaultSpeechRate

    // MARK: - Derived
    var availableVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().sorted { a, b in
            let aZh = a.language.hasPrefix("zh"), bZh = b.language.hasPrefix("zh")
            if aZh != bZh { return aZh }
            return a.name < b.name
        }
    }

    var selectedVoice: AVSpeechSynthesisVoice {
        availableVoices.first { $0.identifier == selectedVoiceID }
            ?? AVSpeechSynthesisVoice(language: "zh-CN")
            ?? availableVoices[0]
    }

    var totalDurationText: String {
        guard let last = entries.last else { return "--" }
        let t = last.endTime
        let m = Int(t) / 60, s = Int(t) % 60
        return String(format: "%d:%02d", m, s)
    }

    // MARK: - Private
    private let tts = TTSEngine()
    private var convertTask: Task<Void, Never>? = nil

    // MARK: - File loading
    func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadSRT(from: url)
    }

    func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
            guard let url, url.pathExtension.lowercased() == "srt" else { return }
            DispatchQueue.main.async { self?.loadSRT(from: url) }
        }
        return true
    }

    func loadSRT(from url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            statusMessage = "无法读取文件（请确保是 UTF-8 编码）"
            return
        }
        entries = SRTParser.parse(content)
        fileName = url.lastPathComponent
        convertedBuffer = nil
        convertTask?.cancel()
        progress = 0
        statusMessage = entries.isEmpty
            ? "未找到有效字幕条目"
            : "已加载 \(entries.count) 条字幕，总时长约 \(totalDurationText)"
    }

    // MARK: - Conversion
    func convert() {
        guard !entries.isEmpty else { return }
        convertTask?.cancel()
        isConverting = true
        progress = 0
        convertedBuffer = nil
        statusMessage = "开始转换..."

        convertTask = Task {
            var pairs: [(entry: SRTEntry, buffer: AVAudioPCMBuffer)] = []
            let total = entries.count

            for (i, entry) in entries.enumerated() {
                guard !Task.isCancelled else { break }

                statusMessage = "合成第 \(i + 1)/\(total) 条…"
                do {
                    if let buf = try await tts.generateBuffer(
                        text: entry.text,
                        voice: selectedVoice,
                        rate: speechRate
                    ) {
                        pairs.append((entry: entry, buffer: buf))
                    }
                } catch {
                    // Skip failed entry; silence fills the gap
                }
                progress = Double(i + 1) / Double(total)
            }

            if Task.isCancelled {
                isConverting = false
                statusMessage = "已取消"
                return
            }

            if let assembled = AudioAssembler.assemble(pairs: pairs) {
                convertedBuffer = assembled
                statusMessage = "转换完成！点击「导出音频」保存文件"
            } else {
                statusMessage = "合成失败，请检查语音是否已下载"
            }
            isConverting = false
        }
    }

    func cancelConversion() {
        convertTask?.cancel()
        convertTask = nil
        isConverting = false
        statusMessage = "已取消"
    }

    // MARK: - Export
    func exportAudio() {
        guard let buffer = convertedBuffer else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        let base = fileName.hasSuffix(".srt")
            ? String(fileName.dropLast(4))
            : fileName
        panel.nameFieldStringValue = base.isEmpty ? "output" : base
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try AudioAssembler.writeWAV(buffer, to: url)
            statusMessage = "已导出：\(url.lastPathComponent)"
        } catch {
            statusMessage = "导出失败：\(error.localizedDescription)"
        }
    }
}
