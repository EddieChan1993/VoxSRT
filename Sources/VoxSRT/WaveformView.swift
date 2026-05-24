import SwiftUI
import AVFoundation

struct WaveformView: View {
    let samples: [Float]
    var progress: Double = 0          // playback progress 0…1
    var barColor: Color = .accentColor
    var dimColor: Color = .secondary.opacity(0.3)

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                guard !samples.isEmpty else {
                    // Empty-state center line
                    let mid = size.height / 2
                    ctx.stroke(Path { p in p.move(to: CGPoint(x: 0, y: mid)); p.addLine(to: CGPoint(x: size.width, y: mid)) },
                               with: .color(.secondary.opacity(0.2)), lineWidth: 1)
                    return
                }
                let barW   = size.width / CGFloat(samples.count)
                let pivot  = size.width * progress
                for (i, sample) in samples.enumerated() {
                    let x = CGFloat(i) * barW
                    let h = max(2, CGFloat(sample) * size.height * 0.88)
                    let y = (size.height - h) / 2
                    let rect = CGRect(x: x + 0.5, y: y, width: max(1, barW - 1), height: h)
                    let color = x < pivot ? barColor : dimColor
                    ctx.fill(Path(rect), with: .color(color))
                }
            }
        }
    }

    // Downsample a PCM buffer to `count` amplitude peaks (normalized 0…1).
    nonisolated static func extractSamples(_ buffer: AVAudioPCMBuffer, count: Int = 150) -> [Float] {
        guard let data = buffer.floatChannelData?[0] else { return [] }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return [] }
        let step = max(1, frameCount / count)
        var result: [Float] = []
        var i = 0
        while i < frameCount && result.count < count {
            var peak: Float = 0
            for j in i..<min(i + step, frameCount) { peak = max(peak, abs(data[j])) }
            result.append(peak)
            i += step
        }
        let maxVal = result.max() ?? 1
        return maxVal > 0 ? result.map { $0 / maxVal } : result
    }
}
