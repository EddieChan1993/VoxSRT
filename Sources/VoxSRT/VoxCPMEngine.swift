import Foundation
import AVFoundation

struct VoxCPMConfig {
    var apiBase: String            = "http://localhost:8000"
    var controlInstruction: String = "纪录片旁白风格，男声，语速适中，沉稳清晰，富有感染力"
    var cfgValue: Double           = 2.0
    var refAudioURL: URL?          = nil
    // Ultimate cloning
    var ultimateCloning: Bool      = false
    var promptText: String         = ""   // ASR transcript of ref audio
    // Advanced
    var denoiseRef: Bool           = false
    var normalizeText: Bool        = false
}

enum VoxCPMError: LocalizedError {
    case badURL
    case httpError(Int, String)
    case emptyResponse
    case decodeFailed(String)

    var errorDescription: String? {
        switch self {
        case .badURL:             return "API 地址格式无效"
        case .httpError(let c, let m): return "服务器错误 \(c): \(m)"
        case .emptyResponse:      return "服务器返回空响应"
        case .decodeFailed(let r): return "音频解码失败: \(r)"
        }
    }
}

class VoxCPMEngine {
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest  = 120
        cfg.timeoutIntervalForResource = 300
        session = URLSession(configuration: cfg)
    }

    // Generate one PCM buffer for a single subtitle entry.
    func generateBuffer(text: String, config: VoxCPMConfig) async throws -> AVAudioPCMBuffer? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }

        guard let url = URL(string: config.apiBase.trimmingCharacters(in: .init(charactersIn: "/")) + "/generate") else {
            throw VoxCPMError.badURL
        }

        // Build JSON payload
        var payload: [String: Any] = [
            "target_text":  clean,
            "cfg_value":    config.cfgValue,
            "do_normalize": config.normalizeText,
            "denoise":      config.denoiseRef,
        ]

        if let refURL = config.refAudioURL,
           let refData = try? Data(contentsOf: refURL) {
            let fmt = refURL.pathExtension.lowercased().isEmpty
                ? "wav" : refURL.pathExtension.lowercased()

            if config.ultimateCloning && !config.promptText.isEmpty {
                // Ultimate Cloning: full voice/rhythm/emotion replication
                payload["prompt_wav_base64"] = refData.base64EncodedString()
                payload["prompt_wav_format"] = fmt
                payload["prompt_text"]       = config.promptText
                payload["use_prompt_text"]   = true
            } else {
                // Controllable Cloning: ref audio + style instruction
                payload["ref_audio_wav_base64"] = refData.base64EncodedString()
                payload["ref_audio_wav_format"] = fmt
                if !config.controlInstruction.isEmpty {
                    payload["control_instruction"] = config.controlInstruction
                }
            }
        } else if !config.controlInstruction.isEmpty {
            // Voice Design: instruction only, no reference
            payload["control_instruction"] = config.controlInstruction
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: req)

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw VoxCPMError.httpError(http.statusCode, msg)
        }
        guard !data.isEmpty else { throw VoxCPMError.emptyResponse }

        return try mp3DataToPCM(data)
    }

    // Write audio bytes to a temp file, decode to float PCM with AVAudioFile.
    private func mp3DataToPCM(_ data: Data) throws -> AVAudioPCMBuffer {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("voxsrt_\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try data.write(to: tmp)

        let file = try AVAudioFile(forReading: tmp)
        // processingFormat is always a canonical PCM format (Float32, non-interleaved)
        let fmt = file.processingFormat
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0 else { throw VoxCPMError.decodeFailed("zero frames") }
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frameCount) else {
            throw VoxCPMError.decodeFailed("buffer alloc failed")
        }
        try file.read(into: buf)
        return buf
    }

    // ASR: transcribe reference audio → returns transcript string.
    func performASR(audioURL: URL, apiBase: String) async throws -> String {
        let data = try Data(contentsOf: audioURL)
        guard let url = URL(string: apiBase.trimmingCharacters(in: .init(charactersIn: "/")) + "/asr") else {
            throw VoxCPMError.badURL
        }
        let payload: [String: Any] = [
            "wav_base64": data.base64EncodedString(),
            "wav_format": audioURL.pathExtension.lowercased().isEmpty
                ? "wav" : audioURL.pathExtension.lowercased(),
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (respData, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw VoxCPMError.httpError(http.statusCode, String(data: respData, encoding: .utf8) ?? "")
        }
        guard let json = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
              let text = json["text"] as? String else { return "" }
        return text
    }

    // Quick health-check — calls GET /info and expects 200.
    func checkConnection(apiBase: String) async -> Bool {
        guard let url = URL(string: apiBase.trimmingCharacters(in: .init(charactersIn: "/")) + "/info") else {
            return false
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        let ok = (try? await session.data(for: req))
            .flatMap { _, resp in (resp as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } }
            ?? false
        return ok
    }
}
