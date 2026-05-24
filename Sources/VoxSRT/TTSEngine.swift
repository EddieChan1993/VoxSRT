import Foundation
import AVFoundation

// Wraps AVSpeechSynthesizer; each generateBuffer call uses a dedicated
// synthesizer instance so it can be in-flight concurrently. The instance is
// kept alive inside the dictionary until the zero-length completion buffer arrives.
class TTSEngine: @unchecked Sendable {
    private var active: [ObjectIdentifier: AVSpeechSynthesizer] = [:]
    private let lock = NSLock()

    func generateBuffer(
        text: String,
        voice: AVSpeechSynthesisVoice,
        rate: Float
    ) async throws -> AVAudioPCMBuffer? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.main.async {
                let synth = AVSpeechSynthesizer()
                let key = ObjectIdentifier(synth)
                self.lock.withLock { self.active[key] = synth }

                let utterance = AVSpeechUtterance(string: clean)
                utterance.voice = voice
                utterance.rate  = rate
                utterance.volume = 1.0
                utterance.preUtteranceDelay  = 0
                utterance.postUtteranceDelay = 0

                var chunks: [AVAudioPCMBuffer] = []
                var done = false

                synth.write(utterance) { buffer in
                    guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                    if pcm.frameLength > 0 {
                        chunks.append(pcm)
                    } else if !done {
                        done = true
                        self.lock.withLock { self.active.removeValue(forKey: key) }
                        continuation.resume(returning: TTSEngine.combine(chunks))
                    }
                }
            }
        }
    }

    static func combine(_ buffers: [AVAudioPCMBuffer]) -> AVAudioPCMBuffer? {
        guard let fmt = buffers.first?.format else { return nil }
        let total = buffers.reduce(0) { $0 + $1.frameLength }
        guard let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: total) else { return nil }
        out.frameLength = total
        var offset = AVAudioFrameCount(0)
        for buf in buffers {
            guard let src = buf.floatChannelData,
                  let dst = out.floatChannelData else { continue }
            for ch in 0..<Int(fmt.channelCount) {
                memcpy(
                    dst[ch].advanced(by: Int(offset)),
                    src[ch],
                    Int(buf.frameLength) * MemoryLayout<Float>.size
                )
            }
            offset += buf.frameLength
        }
        return out
    }
}

private extension NSLock {
    @discardableResult
    func withLock<T>(_ body: () -> T) -> T {
        lock(); defer { unlock() }
        return body()
    }
}
