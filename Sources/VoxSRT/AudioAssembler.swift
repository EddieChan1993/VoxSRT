import Foundation
import AVFoundation

enum AudioAssembler {
    // Place each speech buffer at the subtitle's start-time offset inside a
    // zero-filled (silent) buffer covering the full SRT duration + tail padding.
    static func assemble(
        pairs: [(entry: SRTEntry, buffer: AVAudioPCMBuffer)]
    ) -> AVAudioPCMBuffer? {
        guard let fmt = pairs.first?.buffer.format else { return nil }

        let lastEnd    = pairs.last?.entry.endTime ?? 0
        let totalSec   = lastEnd + 1.0
        let totalFrames = AVAudioFrameCount(totalSec * fmt.sampleRate)

        guard let output = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: totalFrames) else { return nil }
        output.frameLength = totalFrames

        // Zero-fill (silence)
        guard let dst = output.floatChannelData else { return nil }
        for ch in 0..<Int(fmt.channelCount) {
            memset(dst[ch], 0, Int(totalFrames) * MemoryLayout<Float>.size)
        }

        // Overlay each speech segment at its start-time offset
        for (entry, speech) in pairs {
            guard let src = speech.floatChannelData else { continue }
            let startFrame = AVAudioFrameCount(entry.startTime * fmt.sampleRate)
            guard startFrame < totalFrames else { continue }
            let toCopy = min(speech.frameLength, totalFrames - startFrame)
            for ch in 0..<Int(fmt.channelCount) {
                memcpy(
                    dst[ch].advanced(by: Int(startFrame)),
                    src[ch],
                    Int(toCopy) * MemoryLayout<Float>.size
                )
            }
        }

        return output
    }

    // Write PCM buffer to a WAV file at the given URL.
    static func writeWAV(_ buffer: AVAudioPCMBuffer, to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: buffer.format.settings)
        try file.write(from: buffer)
    }
}
