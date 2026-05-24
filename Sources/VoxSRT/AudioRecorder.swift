import Foundation
import AVFoundation

@MainActor
class AudioRecorder: NSObject, ObservableObject {
    @Published var isRecording   = false
    @Published var elapsedSeconds = 0
    @Published var permissionDenied = false

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private(set) var lastRecordedURL: URL?

    func requestAndStart() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                if granted { self.start() }
                else { self.permissionDenied = true }
            }
        }
    }

    func stop() -> URL? {
        recorder?.stop()
        timer?.invalidate()
        timer = nil
        isRecording = false
        lastRecordedURL = recorder?.url
        return lastRecordedURL
    }

    private func start() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("voxsrt_rec_\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey:            kAudioFormatMPEG4AAC,
            AVSampleRateKey:          44100,
            AVNumberOfChannelsKey:    1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        guard let rec = try? AVAudioRecorder(url: tmp, settings: settings) else { return }
        recorder = rec
        rec.record()
        isRecording    = true
        elapsedSeconds = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.elapsedSeconds += 1 }
        }
    }
}
