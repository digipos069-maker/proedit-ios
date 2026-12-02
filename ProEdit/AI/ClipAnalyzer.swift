import AVFoundation
import CoreImage
import Foundation
import Speech
import UIKit
import Vision

// The careful part of a pro edit runs on the phone, for free: it looks at every clip like an
// editor would (sharp or blurry, steady or shaky, faces, new scenes, good light) and listens for
// speech and for the beat of the music. The AI then gets this summary plus a few frames and only
// has to make the creative choices.

/// One moment of a clip that was looked at.
struct FrameSample {
    /// Time in the source file.
    let timeMs: Int64
    var sharpness: Float = 0
    var faces: Int = 0
    /// Biggest face, part of the frame height (0 when none).
    var faceSize: Float = 0
    /// How much the camera moved since the last sample (part of the frame width).
    var motion: Float = 0
    /// Sudden changes in the movement: hand shake.
    var shake: Float = 0
    var brightness: Float = 0.5
    /// How different the picture is from the last sample (0 = same).
    var change: Float = 0
    var sceneCut = false
    /// 0...1, how good this moment looks.
    var score: Float = 0
    /// Small picture, kept so the best ones can be sent to the AI.
    var jpeg: Data?
}

/// Part of a clip worth using.
struct Moment {
    let startMs: Int64
    let endMs: Int64
    let score: Float
    let faces: Int
}

/// Words spoken in a clip, with times in the source file.
struct SpeechLine {
    let startMs: Int64
    let endMs: Int64
    let text: String
}

struct ClipAnalysis {
    let index: Int
    let isImage: Bool
    var samples: [FrameSample] = []
    var best: [Moment] = []
    /// Parts to avoid (blurry, shaky or too dark).
    var bad: [Moment] = []
    var sceneCuts: [Int64] = []
    var speech: [SpeechLine] = []
    var brightness: Float = 0.5
    var hasAudio = false
}

struct MusicBeats {
    /// Beat times on the timeline (ms).
    let beats: [Int64]
    let bpm: Double
}

struct ProjectAnalysis {
    var clips: [ClipAnalysis]
    var music: MusicBeats?
}

enum ClipAnalyzer {
    static let sampleSide: CGFloat = 384
    /// Upper limits so a long project still finishes quickly.
    static let maxSamplesPerClip = 40
    static let maxSpeechSeconds: Int64 = 90

    private static let ci = CIContext(options: [.workingColorSpace: NSNull()])

    static func analyze(_ project: Project, listen: Bool,
                        onProgress: @escaping @MainActor (String) -> Void) async -> ProjectAnalysis {
        var result: [ClipAnalysis] = []
        let speechOK = listen ? await speechAllowed() : false
        for (i, clip) in project.clips.enumerated() {
            if Task.isCancelled { break }
            await onProgress("Looking at clip \(i + 1) of \(project.clips.count)...")
            var a = await (clip.isImage ? analyzePhoto(clip, index: i) : analyzeVideo(clip, index: i))
            if speechOK, !clip.isImage, a.hasAudio, clip.volume > 0 {
                await onProgress("Listening to clip \(i + 1)...")
                a.speech = await transcribe(clip)
            }
            result.append(a)
        }
        var music: MusicBeats?
        if let track = project.audio.first(where: { $0.kind == .music }) {
            await onProgress("Finding the beat of the music...")
            music = await BeatDetector.beats(for: track)
        }
        return ProjectAnalysis(clips: result, music: music)
    }

    // MARK: Photos

    private static func analyzePhoto(_ clip: Clip, index: Int) async -> ClipAnalysis {
        var a = ClipAnalysis(index: index, isImage: true)
        guard let cg = await MediaLibrary.shared.image(for: clip.uri, maxSide: sampleSide) else { return a }
        var s = FrameSample(timeMs: 0)
        measure(cg, into: &s)
        s.score = 0.6 + 0.2 * min(1, s.sharpness * 4) + (s.faces > 0 ? 0.2 : 0)
        s.jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.6)
        a.samples = [s]
        a.brightness = s.brightness
        a.best = [Moment(startMs: 0, endMs: clip.durationMs, score: s.score, faces: s.faces)]
        return a
    }

    // MARK: Videos

    private static func analyzeVideo(_ clip: Clip, index: Int) async -> ClipAnalysis {
        var a = ClipAnalysis(index: index, isImage: false)
        guard let asset = await MediaLibrary.shared.asset(for: clip.uri) else { return a }
        a.hasAudio = !((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty

        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: sampleSide, height: sampleSide)
        let tol = CMTime(value: 100, timescale: 1000)
        gen.requestedTimeToleranceBefore = tol
        gen.requestedTimeToleranceAfter = tol

        let span = max(1, clip.endMs - clip.startMs)
        // Every half second, fewer for long clips.
        let step = max(500, span / Int64(maxSamplesPerClip))
        var t = clip.startMs + min(step / 2, 250)
        var prevImage: CGImage?
        var prevPrint: VNFeaturePrintObservation?
        var prevMove = CGPoint.zero

        while t < clip.endMs {
            if Task.isCancelled { break }
            guard let cg = try? await gen.image(at: cmTime(t)).image else { t += step; continue }
            var s = FrameSample(timeMs: t)
            measure(cg, into: &s)

            let print = featurePrint(cg)
            if let p = print, let q = prevPrint {
                var d: Float = 0
                if (try? p.computeDistance(&d, to: q)) != nil { s.change = d }
            }
            if let prev = prevImage {
                let move = cameraMove(from: prev, to: cg)
                let w = CGFloat(cg.width)
                s.motion = Float(hypot(move.x, move.y) / w)
                s.shake = Float(hypot(move.x - prevMove.x, move.y - prevMove.y) / w)
                prevMove = move
            }
            s.jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.55)
            a.samples.append(s)
            prevImage = cg
            prevPrint = print
            t += step
        }
        score(&a)
        return a
    }

    /// Sharpness, faces and light of one picture.
    private static func measure(_ cg: CGImage, into s: inout FrameSample) {
        let img = CIImage(cgImage: cg)
        s.brightness = average(img)
        if let edges = CIFilter(name: "CIEdges", parameters: [kCIInputImageKey: img, kCIInputIntensityKey: 4])?.outputImage {
            s.sharpness = average(edges.cropped(to: img.extent))
        }
        let faces = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: cg).perform([faces])
        let found = faces.results ?? []
        s.faces = found.count
        s.faceSize = Float(found.map(\.boundingBox.height).max() ?? 0)
    }

    private static func average(_ img: CIImage) -> Float {
        guard let f = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: img, kCIInputExtentKey: CIVector(cgRect: img.extent)]),
              let out = f.outputImage else { return 0 }
        var px = [UInt8](repeating: 0, count: 4)
        ci.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return (0.299 * Float(px[0]) + 0.587 * Float(px[1]) + 0.114 * Float(px[2])) / 255
    }

    private static func featurePrint(_ cg: CGImage) -> VNFeaturePrintObservation? {
        let r = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: cg).perform([r])
        return r.results?.first
    }

    /// How far the camera moved between two pictures (in pixels).
    private static func cameraMove(from a: CGImage, to b: CGImage) -> CGPoint {
        let r = VNTranslationalImageRegistrationRequest(targetedCGImage: b)
        try? VNImageRequestHandler(cgImage: a).perform([r])
        guard let t = r.results?.first?.alignmentTransform else { return .zero }
        return CGPoint(x: t.tx, y: t.ty)
    }

    /// Scores every sample against the rest of its clip, then finds the best and the bad parts.
    private static func score(_ a: inout ClipAnalysis) {
        let n = a.samples.count
        guard n > 0 else { return }
        let sharp = a.samples.map(\.sharpness)
        let maxSharp = max(sharp.max() ?? 1, 0.0001)
        let changes = a.samples.map(\.change).filter { $0 > 0 }
        let meanChange = changes.isEmpty ? 0 : changes.reduce(0, +) / Float(changes.count)
        let sd = changes.isEmpty ? 0 : sqrt(changes.map { ($0 - meanChange) * ($0 - meanChange) }.reduce(0, +) / Float(changes.count))

        for i in 0..<n {
            var s = a.samples[i]
            let sharpN = s.sharpness / maxSharp
            let steady = 1 - min(1, s.shake * 12)
            let calm = 1 - min(1, max(0, s.motion - 0.04) * 6)
            let light: Float = s.brightness < 0.12 ? 0.2 : (s.brightness > 0.92 ? 0.4 : 1)
            let face: Float = s.faces == 0 ? 0 : min(1, 0.5 + s.faceSize * 2)
            s.score = 0.32 * sharpN + 0.22 * steady + 0.1 * calm + 0.14 * light + 0.22 * face
            if i > 0, changes.count >= 3, s.change > meanChange + 2 * sd, s.change > 0.3 { s.sceneCut = true }
            a.samples[i] = s
        }
        a.sceneCuts = a.samples.filter(\.sceneCut).map(\.timeMs)
        a.brightness = a.samples.map(\.brightness).reduce(0, +) / Float(n)

        // Sliding windows of about 2.5 s; keep the best three that do not overlap.
        let windowMs: Int64 = 2_500
        var windows: [Moment] = []
        for i in 0..<n {
            let start = a.samples[i].timeMs
            let inside = a.samples[i...].prefix { $0.timeMs < start + windowMs }
            guard !inside.isEmpty else { continue }
            let avg = inside.map(\.score).reduce(0, +) / Float(inside.count)
            // A scene cut inside the window means two different shots: not one clean moment.
            let cut = inside.dropFirst().contains(where: \.sceneCut)
            windows.append(Moment(startMs: start, endMs: (inside.last?.timeMs ?? start) + 500,
                                  score: cut ? avg * 0.8 : avg, faces: inside.map(\.faces).max() ?? 0))
        }
        for w in windows.sorted(by: { $0.score > $1.score }) {
            if a.best.count >= 3 { break }
            if a.best.contains(where: { w.startMs < $0.endMs && $0.startMs < w.endMs }) { continue }
            a.best.append(w)
        }
        a.best.sort { $0.startMs < $1.startMs }

        // Bad parts: runs of samples that are blurry, shaky or dark.
        var runStart: Int64?
        var last: Int64 = 0
        for s in a.samples {
            let isBad = s.sharpness / maxSharp < 0.3 || s.shake > 0.06 || s.brightness < 0.08
            if isBad { if runStart == nil { runStart = s.timeMs }; last = s.timeMs }
            else if let r = runStart { a.bad.append(Moment(startMs: r, endMs: last + 500, score: 0, faces: 0)); runStart = nil }
        }
        if let r = runStart { a.bad.append(Moment(startMs: r, endMs: last + 500, score: 0, faces: 0)) }
    }

    // MARK: Speech

    private static func speechAllowed() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }

    /// Speech in the used part of a clip, as short caption lines.
    private static func transcribe(_ clip: Clip) async -> [SpeechLine] {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable,
              let asset = await MediaLibrary.shared.asset(for: clip.uri),
              let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { return [] }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("speech-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let length = min(clip.endMs - clip.startMs, maxSpeechSeconds * 1000)
        export.outputURL = url
        export.outputFileType = .m4a
        export.timeRange = CMTimeRange(start: cmTime(clip.startMs), duration: cmTime(length))
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously { cont.resume() }
        }
        guard export.status == .completed else { return [] }

        let req = SFSpeechURLRecognitionRequest(url: url)
        req.shouldReportPartialResults = false
        req.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }

        let segments: [SFTranscriptionSegment] = await withCheckedContinuation { cont in
            var done = false
            _ = recognizer.recognitionTask(with: req) { result, error in
                if done { return }
                if let result, result.isFinal {
                    done = true
                    cont.resume(returning: result.bestTranscription.segments)
                } else if error != nil {
                    done = true
                    cont.resume(returning: [])
                }
            }
        }

        // Group words into lines of up to 6 words, breaking at pauses.
        var lines: [SpeechLine] = []
        var words: [String] = []
        var lineStart: TimeInterval = 0
        var lineEnd: TimeInterval = 0
        func flush() {
            guard !words.isEmpty else { return }
            lines.append(SpeechLine(startMs: clip.startMs + Int64(lineStart * 1000),
                                    endMs: clip.startMs + Int64(lineEnd * 1000),
                                    text: words.joined(separator: " ")))
            words = []
        }
        for seg in segments {
            if !words.isEmpty && (seg.timestamp - lineEnd > 0.6 || words.count >= 6) { flush() }
            if words.isEmpty { lineStart = seg.timestamp }
            words.append(seg.substring)
            lineEnd = seg.timestamp + seg.duration
        }
        flush()
        return lines
    }
}

// MARK: - Beat detection

/// Finds the tempo and the beats of a song from its loudness changes (no internet needed).
enum BeatDetector {
    private static let rate: Double = 11_025
    private static let hop = 256

    static func beats(for track: AudioTrack) async -> MusicBeats? {
        guard let asset = await MediaLibrary.shared.asset(for: track.uri),
              let audio = try? await asset.loadTracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let usedMs = min(track.durationMs, 180_000)
        reader.timeRange = CMTimeRange(start: cmTime(track.startMs), duration: cmTime(usedMs))
        let out = AVAssetReaderTrackOutput(track: audio, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        guard reader.canAdd(out) else { return nil }
        reader.add(out)
        guard reader.startReading() else { return nil }

        // Loudness in small steps.
        var energy: [Float] = []
        var acc: Float = 0
        var count = 0
        while let buf = out.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buf) {
            let len = CMBlockBufferGetDataLength(block)
            var data = [Float](repeating: 0, count: len / 4)
            if data.isEmpty { continue }
            _ = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            for v in data {
                acc += v * v
                count += 1
                if count == hop { energy.append(sqrt(acc / Float(hop))); acc = 0; count = 0 }
            }
        }
        guard energy.count > 200 else { return nil }

        // Onsets: where it gets louder.
        var onset = [Float](repeating: 0, count: energy.count)
        for i in 1..<energy.count { onset[i] = max(0, energy[i] - energy[i - 1]) }
        let mean = onset.reduce(0, +) / Float(onset.count)
        onset = onset.map { max(0, $0 - mean) }

        // Tempo: the repeat distance (70-180 BPM) where onsets line up best.
        let fps = rate / Double(hop)
        let minLag = Int(fps * 60 / 180), maxLag = Int(fps * 60 / 70)
        var bestLag = minLag
        var bestScore: Float = -1
        for lag in minLag...maxLag {
            var s: Float = 0
            for i in lag..<onset.count { s += onset[i] * onset[i - lag] }
            // Gently prefer tempos near 120 BPM, like most pop music.
            let bpm = 60 * fps / Double(lag)
            let w = Float(exp(-pow(log2(bpm / 120), 2) / 2))
            if s * w > bestScore { bestScore = s * w; bestLag = lag }
        }
        // Phase: the start that hits the most onsets.
        var bestPhase = 0
        var phaseScore: Float = -1
        for p in 0..<bestLag {
            var s: Float = 0
            var i = p
            while i < onset.count { s += onset[i]; i += bestLag }
            if s > phaseScore { phaseScore = s; bestPhase = p }
        }
        var beats: [Int64] = []
        var i = bestPhase
        while i < onset.count {
            beats.append(track.offsetMs + Int64(Double(i) / fps * 1000))
            i += bestLag
        }
        return MusicBeats(beats: beats, bpm: 60 * fps / Double(bestLag))
    }
}
