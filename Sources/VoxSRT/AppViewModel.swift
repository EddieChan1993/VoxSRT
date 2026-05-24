import Foundation
import AVFoundation
import AppKit
import UniformTypeIdentifiers

// Input mode: free text OR SRT file
enum InputMode {
    case freeText(String)
    case srtFile(entries: [SRTEntry], fileName: String)

    var isEmpty: Bool {
        switch self {
        case .freeText(let t): return t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .srtFile(let e, _): return e.isEmpty
        }
    }
    var entryCount: Int {
        if case .srtFile(let e, _) = self { return e.count }
        return 0
    }
}

@MainActor
class AppViewModel: ObservableObject {
    // MARK: - Input
    @Published var inputMode: InputMode = .freeText("")
    @Published var controlInstruction = "纪录片旁白风格，男声，语速适中，沉稳清晰，富有感染力"
    @Published var refAudioURL: URL?   = nil
    @Published var refAudioName        = ""

    // MARK: - API Settings
    @Published var apiBase: String {
        didSet { UserDefaults.standard.set(apiBase, forKey: "apiBase") }
    }
    @Published var cfgValue: Double = 2.0
    @Published var serverStatus: ServerStatus = .unknown

    // MARK: - Audio save path
    @Published var audioSavePath: String {
        didSet { UserDefaults.standard.set(audioSavePath, forKey: "audioSavePath") }
    }
    /// 实际存储目录（空路径时退回 Documents/VoxSRT）
    var audioSaveDir: URL {
        guard !audioSavePath.isEmpty else {
            return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("VoxSRT")
        }
        return URL(fileURLWithPath: (audioSavePath as NSString).expandingTildeInPath)
    }

    // MARK: - Advanced
    @Published var ultimateCloningMode = false
    @Published var denoiseRef          = false
    @Published var normalizeText       = false
    @Published var asrTranscript       = ""
    @Published var isRunningASR        = false

    // MARK: - Generation state
    @Published var isGenerating      = false
    @Published var generationProgress: Double = 0
    @Published var statusMessage     = "就绪"

    // MARK: - Results
    @Published var currentRecord: GenerationRecord? = nil
    @Published var history: [GenerationRecord]      = []

    // MARK: - Ref audio waveform (for player preview)
    @Published var refAudioSamples: [Float] = []
    @Published var refAudioDuration: Double = 0

    // MARK: - Private
    private let engine = VoxCPMEngine()
    private var genTask: Task<Void, Never>?
    private var nextIndex: Int {
        get { max(1, UserDefaults.standard.integer(forKey: "nextAudioIndex")) }
        set { UserDefaults.standard.set(newValue, forKey: "nextAudioIndex") }
    }

    /// 历史记录 JSON 持久化路径（Application Support/VoxSRT/history.json）
    private var historyFileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoxSRT")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    private func saveHistory() {
        guard let data = try? JSONEncoder().encode(history) else { return }
        try? data.write(to: historyFileURL)
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyFileURL),
              let records = try? JSONDecoder().decode([GenerationRecord].self, from: data)
        else { return }
        let fm = FileManager.default
        // 只保留音频文件仍然存在的记录，最新 30 条
        history = Array(
            records.filter { fm.fileExists(atPath: $0.audioURL.path) }.prefix(30)
        )
    }

    init() {
        apiBase       = UserDefaults.standard.string(forKey: "apiBase")       ?? "http://localhost:8000"
        audioSavePath = UserDefaults.standard.string(forKey: "audioSavePath") ?? ""
        loadHistory()
    }

    // MARK: - Computed helpers
    var freeText: String {
        get { if case .freeText(let t) = inputMode { return t }; return "" }
        set { inputMode = .freeText(newValue) }
    }

    var voxConfig: VoxCPMConfig {
        VoxCPMConfig(
            apiBase:            apiBase,
            controlInstruction: controlInstruction,
            cfgValue:           cfgValue,
            refAudioURL:        refAudioURL,
            ultimateCloning:    ultimateCloningMode,
            promptText:         asrTranscript,
            denoiseRef:         denoiseRef,
            normalizeText:      normalizeText
        )
    }

    // MARK: - Reference audio
    func loadRefAudio(from url: URL) {
        refAudioURL      = url
        refAudioName     = url.lastPathComponent
        asrTranscript    = ""
        refAudioSamples  = []
        refAudioDuration = 0
        Task {
            refAudioSamples = await extractRefSamples(from: url)
            // 读取时长（不依赖播放器，加载即可用）
            if let file = try? AVAudioFile(forReading: url) {
                let dur = Double(file.length) / file.processingFormat.sampleRate
                await MainActor.run { self.refAudioDuration = dur }
            }
        }
        if ultimateCloningMode { runASR() }
    }

    func clearRefAudio() {
        refAudioURL      = nil
        refAudioName     = ""
        asrTranscript    = ""
        refAudioSamples  = []
        refAudioDuration = 0
    }

    nonisolated private func extractRefSamples(from url: URL) async -> [Float] {
        guard let file = try? AVAudioFile(forReading: url) else { return [] }
        let fmt = file.processingFormat
        let frameCount = AVAudioFrameCount(min(file.length, 600_000))
        guard frameCount > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frameCount),
              (try? file.read(into: buf)) != nil
        else { return [] }
        return WaveformView.extractSamples(buf)
    }

    func toggleUltimateCloning(_ on: Bool) {
        ultimateCloningMode = on
        if on, refAudioURL != nil, asrTranscript.isEmpty { runASR() }
    }

    func runASR() {
        guard let url = refAudioURL else { return }
        isRunningASR  = true
        asrTranscript = ""
        statusMessage  = "正在识别参考音频文本…"
        Task {
            do {
                let text = try await engine.performASR(audioURL: url, apiBase: apiBase)
                asrTranscript      = text
                controlInstruction = text   // 填入控制指令，方便查看和编辑
                statusMessage = "参考音频识别完成"
            } catch {
                statusMessage = "ASR 失败：\(error.localizedDescription)"
            }
            isRunningASR = false
        }
    }

    func openRefAudioPicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .wav, .mp3,
            UTType(filenameExtension: "m4a") ?? .audio]
        panel.canChooseFiles = true; panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadRefAudio(from: url)
    }

    // MARK: - Target text / SRT
    func openSRTPicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText]
        panel.canChooseFiles = true; panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadSRT(from: url)
    }

    func loadSRT(from url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            statusMessage = "无法读取 SRT（请确保 UTF-8 编码）"; return
        }
        let entries = SRTParser.parse(content)
        guard !entries.isEmpty else { statusMessage = "SRT 中无有效字幕"; return }
        inputMode = .srtFile(entries: entries, fileName: url.lastPathComponent)
        statusMessage = "已加载 \(entries.count) 条字幕"
    }

    func clearInput() { inputMode = .freeText("") }

    // MARK: - File management
    func openAudioFolder() {
        let dir = audioSaveDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    func selectAudioSaveDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "选择"
        panel.message = "选择音频文件存储目录"
        // 默认打开当前已设置的路径
        let current = audioSaveDir
        try? FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        panel.directoryURL = current
        guard panel.runModal() == .OK, let url = panel.url else { return }
        audioSavePath = url.path
    }

    func revealInFinder(_ record: GenerationRecord) {
        NSWorkspace.shared.activateFileViewerSelecting([record.audioURL])
    }

    /// 按比例裁剪参考音频，并重新加载
    func trimRefAudio(startFraction: Double, endFraction: Double) async {
        guard let url = refAudioURL,
              let file = try? AVAudioFile(forReading: url) else { return }

        let total      = file.length
        let startFrame = AVAudioFramePosition(startFraction * Double(total))
        let endFrame   = AVAudioFramePosition(endFraction   * Double(total))
        let count      = AVAudioFrameCount(max(0, endFrame - startFrame))
        guard count > 0 else { return }

        let fmt = file.processingFormat
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: count) else { return }
        file.framePosition = startFrame
        guard (try? file.read(into: buf, frameCount: count)) != nil else { return }

        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("trim_\(UUID().uuidString).wav")
        guard let outFile = try? AVAudioFile(forWriting: out,
                                              settings: fmt.settings,
                                              commonFormat: fmt.commonFormat,
                                              interleaved: fmt.isInterleaved) else { return }
        guard (try? outFile.write(from: buf)) != nil else { return }

        await MainActor.run { loadRefAudio(from: out) }
    }

    func deleteRecord(_ record: GenerationRecord) {
        history.removeAll { $0.id == record.id }
        if currentRecord?.id == record.id { currentRecord = nil }
        try? FileManager.default.removeItem(at: record.audioURL)
        saveHistory()
    }

    // MARK: - Generation
    func generate() {
        guard !isGenerating, !inputMode.isEmpty else { return }
        isGenerating = true
        generationProgress = 0
        currentRecord = nil   // 重置结果区
        let cfg  = voxConfig
        let mode = inputMode
        genTask = Task {
            do {
                let buf = try await buildBuffer(mode: mode, config: cfg)
                guard !Task.isCancelled else { finishCancel(); return }
                if let buf {
                    let rec = try saveRecord(buffer: buf, mode: mode)
                    currentRecord = rec
                    history.insert(rec, at: 0)
                    if history.count > 30 { history = Array(history.prefix(30)) }
                    saveHistory()
                    statusMessage = "生成完成  \(rec.durationFormatted)"
                } else {
                    statusMessage = "生成失败，请检查服务器连接"
                }
            } catch is CancellationError {
                // finishCancel() 已处理，忽略
            } catch {
                statusMessage = "错误：\(error.localizedDescription)"
            }
            isGenerating = false
        }
    }

    func cancelGeneration() { genTask?.cancel(); finishCancel() }

    private func finishCancel() {
        isGenerating = false
        generationProgress = 0
        statusMessage = "已取消"
    }

    private func buildBuffer(mode: InputMode, config: VoxCPMConfig) async throws -> AVAudioPCMBuffer? {
        switch mode {
        case .freeText(let text):
            generationProgress = 0
            // 轮询 /progress 拿真实推理步骤进度
            // 注意：使用 detached task，避免与 MainActor 上的 generateBuffer 竞争同一个 actor
            let pollTask = Task.detached { [weak self] in
                guard let self else { return }
                let base = config.apiBase.trimmingCharacters(in: .init(charactersIn: "/"))
                guard let url = URL(string: "\(base)/progress") else { return }
                let cfg = URLSessionConfiguration.default
                cfg.timeoutIntervalForRequest = 2
                let sess = URLSession(configuration: cfg)
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 300_000_000)   // 0.3s 轮询一次
                    guard !Task.isCancelled else { break }
                    if let (data, _) = try? await sess.data(from: url),
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let p = json["progress"] as? Double,
                       p > 0 {
                        await MainActor.run { self.generationProgress = p }
                    }
                }
            }
            do {
                let buf = try await engine.generateBuffer(text: text, config: config)
                pollTask.cancel()
                generationProgress = 1.0
                // 让 SwiftUI 渲染一帧 100% 状态，再切到结果视图
                try? await Task.sleep(nanoseconds: 300_000_000)
                return buf
            } catch {
                pollTask.cancel()
                throw error
            }

        case .srtFile(let entries, _):
            var pairs: [(entry: SRTEntry, buffer: AVAudioPCMBuffer)] = []
            for (i, entry) in entries.enumerated() {
                guard !Task.isCancelled else { return nil }
                statusMessage = "合成 \(i+1)/\(entries.count)…"
                if let b = try? await engine.generateBuffer(text: entry.text, config: config) {
                    pairs.append((entry: entry, buffer: b))
                }
                generationProgress = Double(i + 1) / Double(entries.count)
            }
            return AudioAssembler.assemble(pairs: pairs)
        }
    }

    private func saveRecord(buffer: AVAudioPCMBuffer, mode: InputMode) throws -> GenerationRecord {
        let dir = audioSaveDir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let idx = nextIndex
        nextIndex = idx + 1
        let ts  = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = dir.appendingPathComponent(String(format: "%03d_%@.wav", idx, ts))
        try AudioAssembler.writeWAV(buffer, to: url)

        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        let (preview, srcName): (String, String) = {
            switch mode {
            case .freeText(let t):
                return (String(t.prefix(30)), "")
            case .srtFile(let entries, let fn):
                return (entries.first.map { String($0.text.prefix(30)) } ?? "", fn)
            }
        }()

        return GenerationRecord(
            index:           idx,
            date:            Date(),
            textPreview:     preview,
            audioURL:        url,
            waveformSamples: WaveformView.extractSamples(buffer),
            duration:        duration,
            sourceFileName:  srcName
        )
    }

    // MARK: - Export
    func exportRecord(_ record: GenerationRecord) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = record.suggestedFileName
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        try? FileManager.default.copyItem(at: record.audioURL, to: dest)
    }

    // MARK: - Server check
    func checkServer() {
        serverStatus = .checking
        Task {
            let ok = await engine.checkConnection(apiBase: apiBase)
            serverStatus = ok ? .ok : .error
        }
    }
}

enum ServerStatus { case unknown, checking, ok, error
    var label: String {
        switch self {
        case .unknown:  return "未检测"
        case .checking: return "检测中…"
        case .ok:       return "已连接"
        case .error:    return "连接失败"
        }
    }
    var color: String { // SwiftUI Color name-ish, used in view
        switch self { case .ok: return "green"; case .error: return "red"; default: return "secondary" }
    }
}
