import AVFoundation

/// Records the microphone to an AAC file in the media folder.
@MainActor
final class VoiceRecorder {
    private var recorder: AVAudioRecorder?
    private var current: (uri: String, url: URL)?
    private var startedAt = Date()

    var isRecording: Bool { recorder?.isRecording ?? false }

    static func askPermission() async -> Bool {
        await withCheckedContinuation { cont in
            AVAudioSession.sharedInstance().requestRecordPermission { cont.resume(returning: $0) }
        }
    }

    func start() -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
        } catch {
            return false
        }
        let file = MediaLibrary.newFile(ext: "m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 96_000,
        ]
        guard let r = try? AVAudioRecorder(url: file.url, settings: settings), r.record() else { return false }
        recorder = r
        current = file
        startedAt = Date()
        return true
    }

    /// Stop. Returns the file's uri, or nil when it was too short to keep.
    func stop() -> String? {
        guard let r = recorder, let file = current else { return nil }
        r.stop()
        recorder = nil
        current = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        if Date().timeIntervalSince(startedAt) < 0.5 {
            try? FileManager.default.removeItem(at: file.url)
            return nil
        }
        return file.uri
    }
}
