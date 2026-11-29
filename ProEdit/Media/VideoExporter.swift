import AVFoundation
import Photos
import UIKit

struct ExportSettings: Equatable {
    /// Short side of the video: 720, 1080 or 2160 (4K).
    var shortSide: Int = 1080
    var fps: Int = 30

    /// Same bitrates as the Android app.
    var videoBitrate: Int {
        let base: Double = shortSide >= 2160 ? 35 : shortSide >= 1080 ? 10 : 5
        return Int(base * Double(fps) / 30 * 1_000_000)
    }

    func estimateSizeMb(durationMs: Int64) -> Int {
        let totalMbps = Double(videoBitrate) / 1_000_000 + 0.128
        return max(1, Int((totalMbps * Double(durationMs) / 1000 / 8).rounded()))
    }
}

enum ExportPhase: Equatable {
    case idle
    case running(progress: Double, secondsLeft: Int?, step: String)
    case done(URL)
    case failed(String)
}

/// Renders the edit to an MP4 and saves it to Photos.
///
/// AVAssetReader pulls finished frames from the same composition and GPU compositor as the
/// preview (now with titles drawn in), plus the mixed sound. AVAssetWriter encodes H.264 and AAC
/// on the phone's media engine (VideoToolbox), so it is fast and keeps the phone cool.
@MainActor
final class VideoExporter: ObservableObject {
    @Published private(set) var phase: ExportPhase = .idle
    private var task: Task<Void, Never>?
    private var reader: AVAssetReader?
    private var writer: AVAssetWriter?

    func start(_ project: Project, settings: ExportSettings, onSaved: ((URL) -> Void)? = nil) {
        if case .running = phase { return }
        phase = .running(progress: 0, secondsLeft: nil, step: "Getting ready")
        task = Task {
            do {
                try await Self.askPhotosAccess()
                let url = try await self.render(project, settings)
                self.phase = .running(progress: 1, secondsLeft: 0, step: "Saving to Photos")
                try await Self.saveToPhotos(url)
                self.phase = .done(url)
                onSaved?(url)
            } catch is CancellationError {
                self.phase = .idle
            } catch {
                self.phase = Task.isCancelled ? .idle : .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        reader?.cancelReading()
        writer?.cancelWriting()
        phase = .idle
    }

    func reset() {
        if case .running = phase { return }
        phase = .idle
    }

    private func render(_ project: Project, _ settings: ExportSettings) async throws -> URL {
        let built = try await CompositionBuilder.build(project: project, shortSide: settings.shortSide, fps: settings.fps,
                                                       drawTexts: true, photoMaxSide: CGFloat(max(2160, settings.shortSide * 2)))
        try Task.checkCancellation()
        let comp = built.composition
        let size = built.videoComposition.renderSize
        let total = comp.duration.seconds

        let out = FileManager.default.temporaryDirectory.appendingPathComponent("ProEdit-\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: out)

        let reader = try AVAssetReader(asset: comp)
        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        self.reader = reader
        self.writer = writer

        let videoTracks = try await comp.loadTracks(withMediaType: .video)
        let videoOut = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        videoOut.videoComposition = built.videoComposition
        videoOut.alwaysCopiesSampleData = false
        reader.add(videoOut)

        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: settings.videoBitrate,
                AVVideoExpectedSourceFrameRateKey: settings.fps,
                AVVideoMaxKeyFrameIntervalKey: settings.fps * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ] as [String: Any],
        ])
        videoIn.expectsMediaDataInRealTime = false
        writer.add(videoIn)

        let audioTracks = try await comp.loadTracks(withMediaType: .audio)
        var audioOut: AVAssetReaderAudioMixOutput?
        var audioIn: AVAssetWriterInput?
        if !audioTracks.isEmpty {
            let o = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            o.audioMix = built.audioMix
            o.audioTimePitchAlgorithm = .spectral
            reader.add(o)
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
            ])
            i.expectsMediaDataInRealTime = false
            writer.add(i)
            audioOut = o
            audioIn = i
        }

        guard reader.startReading() else { throw reader.error ?? BuildError.noClips }
        guard writer.startWriting() else { throw writer.error ?? BuildError.noClips }
        writer.startSession(atSourceTime: .zero)

        let started = Date()
        let progress = ProgressBox()
        let pumps = DispatchGroup()

        pumps.enter()
        let vq = DispatchQueue(label: "export.video")
        videoIn.requestMediaDataWhenReady(on: vq) {
            while videoIn.isReadyForMoreMediaData {
                guard reader.status == .reading, let sample = videoOut.copyNextSampleBuffer() else {
                    videoIn.markAsFinished()
                    pumps.leave()
                    return
                }
                progress.seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if !videoIn.append(sample) {
                    reader.cancelReading()
                    videoIn.markAsFinished()
                    pumps.leave()
                    return
                }
            }
        }
        if let audioOut, let audioIn {
            pumps.enter()
            let aq = DispatchQueue(label: "export.audio")
            audioIn.requestMediaDataWhenReady(on: aq) {
                while audioIn.isReadyForMoreMediaData {
                    guard reader.status == .reading, let sample = audioOut.copyNextSampleBuffer() else {
                        audioIn.markAsFinished()
                        pumps.leave()
                        return
                    }
                    if !audioIn.append(sample) {
                        audioIn.markAsFinished()
                        pumps.leave()
                        return
                    }
                }
            }
        }

        // Report progress while the pumps run.
        let finished = ProgressBox()
        pumps.notify(queue: .main) { finished.seconds = 1 }
        while finished.seconds == 0 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if Task.isCancelled {
                reader.cancelReading()
                writer.cancelWriting()
                throw CancellationError()
            }
            let p = total > 0 ? min(0.99, progress.seconds / total) : 0
            let elapsed = Date().timeIntervalSince(started)
            let left: Int? = p > 0.05 ? Int(elapsed / p * (1 - p)) : nil
            phase = .running(progress: p, secondsLeft: left, step: "Making your video")
        }

        if reader.status == .failed || writer.status == .failed {
            writer.cancelWriting()
            throw writer.error ?? reader.error ?? BuildError.noClips
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? BuildError.noClips }
        return out
    }

    static func askPhotosAccess() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        if status != .authorized && status != .limited {
            throw NSError(domain: "ProEdit", code: 2, userInfo: [NSLocalizedDescriptionKey:
                "ProEdit needs permission to add videos to Photos. Turn it on in Settings > ProEdit > Photos."])
        }
    }

    static func saveToPhotos(_ url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            let opts = PHAssetResourceCreationOptions()
            opts.originalFilename = url.lastPathComponent
            req.addResource(with: .video, fileURL: url, options: opts)
        }
    }
}

/// A number shared between the encoder queues and the progress loop.
private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double = 0
    var seconds: Double {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}
