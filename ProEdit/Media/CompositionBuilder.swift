import AVFoundation
import CoreImage
import UIKit

/// Tracks used to rebuild an `AVAudioMix` in-place when only volumes change.
struct AudioMixPlan {
    let mainTrack: AVCompositionTrack?
    let boostTrack: AVCompositionTrack?
    let audioTracks: [(id: String, layer0: AVCompositionTrack, layer1: AVCompositionTrack)]
}

/// A built edit, ready for AVPlayer (preview) or AVAssetReader (export).
struct BuiltComposition {
    let composition: AVComposition
    let videoComposition: AVVideoComposition
    let audioMix: AVAudioMix
    let audioMixPlan: AudioMixPlan
    let context: RenderContext
}

enum BuildError: LocalizedError {
    case noClips
    case missing(String)

    var errorDescription: String? {
        switch self {
        case .noClips: return "Add a clip first."
        case .missing: return "A clip could not be opened. Was it deleted from Photos?"
        }
    }
}

func cmTime(_ ms: Int64) -> CMTime { CMTime(value: ms, timescale: 1000) }

/// Turns a project into an AVFoundation composition:
/// - clips back to back on one video track (photos use a short black video stretched to length,
///   the compositor draws the photo on top),
/// - speed with scaleTimeRange (the player keeps the voice pitch),
/// - clip sound on one audio track, plus a second copy for volume over 100%,
/// - each music and voice track on its own audio track with volume and fades,
/// - a custom compositor for looks, rotation, transitions, canvas and text.
enum CompositionBuilder {
    static func build(project: Project, shortSide: Int, fps: Int, drawTexts: Bool, photoMaxSide: CGFloat) async throws -> BuiltComposition {
        guard !project.clips.isEmpty else { throw BuildError.noClips }
        let library = MediaLibrary.shared
        let comp = AVMutableComposition()
        guard let videoTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let clipAudio = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
              let clipBoost = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw BuildError.noClips }

        let renderSize = outputSize(aspect: project.canvasAspect(), shortSide: shortSide)
        var photos: [String: CIImage] = [:]
        var pending: [(range: CMTimeRange, clip: Clip, track: CMPersistentTrackID?, transform: CGAffineTransform)] = []
        var usedAudio = false

        var cursor = CMTime.zero
        for clip in project.clips {
            let timelineDur = cmTime(clip.durationMs)
            if clip.isImage {
                if photos[clip.uri] == nil {
                    guard let cg = await library.image(for: clip.uri, maxSide: photoMaxSide) else { throw BuildError.missing(clip.uri) }
                    photos[clip.uri] = CIImage(cgImage: cg)
                }
                let blank = try await BlankVideo.asset()
                guard let blankTrack = try await blank.loadTracks(withMediaType: .video).first else { throw BuildError.noClips }
                let one = CMTimeRange(start: .zero, duration: cmTime(1000))
                try videoTrack.insertTimeRange(one, of: blankTrack, at: cursor)
                videoTrack.scaleTimeRange(CMTimeRange(start: cursor, duration: one.duration), toDuration: timelineDur)
                pending.append((CMTimeRange(start: cursor, duration: timelineDur), clip, nil, .identity))
            } else {
                guard let asset = await library.asset(for: clip.uri),
                      let srcVideo = try await asset.loadTracks(withMediaType: .video).first
                else { throw BuildError.missing(clip.uri) }
                let transform = try await srcVideo.load(.preferredTransform)
                let range = CMTimeRange(start: cmTime(clip.startMs), duration: cmTime(clip.sourceSpanMs))
                try videoTrack.insertTimeRange(range, of: srcVideo, at: cursor)
                let srcAudio = try await asset.loadTracks(withMediaType: .audio).first
                if let srcAudio {
                    // Always keep both clip audio tracks populated so volume changes (0%..200%)
                    // can update AVAudioMix in-place without rebuilding the composition.
                    try clipAudio.insertTimeRange(range, of: srcAudio, at: cursor)
                    try clipBoost.insertTimeRange(range, of: srcAudio, at: cursor)
                    usedAudio = true
                }
                if clip.speed != 1 {
                    let inserted = CMTimeRange(start: cursor, duration: range.duration)
                    videoTrack.scaleTimeRange(inserted, toDuration: timelineDur)
                    if srcAudio != nil {
                        clipAudio.scaleTimeRange(inserted, toDuration: timelineDur)
                        clipBoost.scaleTimeRange(inserted, toDuration: timelineDur)
                    }
                }
                pending.append((CMTimeRange(start: cursor, duration: timelineDur), clip, videoTrack.trackID, transform))
            }
            cursor = cursor + timelineDur
        }

        if !usedAudio {
            comp.removeTrack(clipAudio)
            comp.removeTrack(clipBoost)
        }

        // Music and voiceover: one track up to 100%, a second copy for the part over 100%.
        var audioTrackPlans: [(id: String, layer0: AVCompositionTrack, layer1: AVCompositionTrack)] = []
        for a in project.audio where a.durationMs > 0 {
            guard let asset = await library.asset(for: a.uri),
                  let src = try await asset.loadTracks(withMediaType: .audio).first,
                  let layer0 = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
                  let layer1 = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            let range = CMTimeRange(start: cmTime(a.startMs), duration: cmTime(a.durationMs))
            let at = cmTime(a.offsetMs)
            try layer0.insertTimeRange(range, of: src, at: at)
            try layer1.insertTimeRange(range, of: src, at: at)
            audioTrackPlans.append((a.id, layer0, layer1))
        }

        let plan = AudioMixPlan(
            mainTrack: usedAudio ? clipAudio : nil,
            boostTrack: usedAudio ? clipBoost : nil,
            audioTracks: audioTrackPlans
        )
        let mix = makeAudioMix(for: project, plan: plan)

        let context = RenderContext(project: project, renderSize: renderSize, drawTexts: drawTexts, photos: photos)
        var instructions: [ClipInstruction] = pending.map {
            ClipInstruction(timeRange: $0.range, clipId: $0.clip.id, trackID: $0.track, sourceTransform: $0.transform, context: context)
        }
        // Instructions must cover the whole composition with no gaps.
        if let last = instructions.last, comp.duration > last.timeRange.end {
            instructions[instructions.count - 1] = ClipInstruction(
                timeRange: CMTimeRange(start: last.timeRange.start, end: comp.duration),
                clipId: last.clipId, trackID: last.trackID == kCMPersistentTrackID_Invalid ? nil : last.trackID,
                sourceTransform: pending.last?.transform ?? .identity, context: context)
        }

        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = ProCompositor.self
        vc.renderSize = renderSize
        vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        vc.instructions = instructions

        return BuiltComposition(composition: comp, videoComposition: vc, audioMix: mix, audioMixPlan: plan, context: context)
    }

    static func makeAudioMix(for project: Project, plan: AudioMixPlan) -> AVAudioMix {
        var mixParams: [AVAudioMixInputParameters] = []
        if plan.mainTrack != nil || plan.boostTrack != nil {
            let mainParams = plan.mainTrack.map { AVMutableAudioMixInputParameters(track: $0) }
            let boostParams = plan.boostTrack.map { AVMutableAudioMixInputParameters(track: $0) }
            var cursor = CMTime.zero
            for clip in project.clips {
                let timelineDur = cmTime(clip.durationMs)
                if clip.isImage {
                    mainParams?.setVolume(0, at: cursor)
                    boostParams?.setVolume(0, at: cursor)
                } else {
                    mainParams?.setVolume(min(clip.volume, 1), at: cursor)
                    boostParams?.setVolume(max(0, clip.volume - 1), at: cursor)
                }
                cursor = cursor + timelineDur
            }
            if let mainParams { mixParams.append(mainParams) }
            if let boostParams { mixParams.append(boostParams) }
        }

        let trackMap = Dictionary(uniqueKeysWithValues: plan.audioTracks.map { ($0.id, ($0.layer0, $0.layer1)) })
        for a in project.audio where a.durationMs > 0 {
            guard let (layer0, layer1) = trackMap[a.id] else { continue }
            let at = cmTime(a.offsetMs)
            let fadeIn = min(a.fadeInMs, a.durationMs / 2)
            let fadeOut = min(a.fadeOutMs, a.durationMs / 2)
            for (track, gain) in [(layer0, min(a.volume, 1)), (layer1, max(0, a.volume - 1))] {
                let p = AVMutableAudioMixInputParameters(track: track)
                if fadeIn > 0 {
                    p.setVolumeRamp(fromStartVolume: 0, toEndVolume: gain, timeRange: CMTimeRange(start: at, duration: cmTime(fadeIn)))
                } else {
                    p.setVolume(gain, at: at)
                }
                if fadeOut > 0 {
                    p.setVolumeRamp(fromStartVolume: gain, toEndVolume: 0,
                                    timeRange: CMTimeRange(start: cmTime(a.timelineEndMs - fadeOut), duration: cmTime(fadeOut)))
                }
                mixParams.append(p)
            }
        }

        let mix = AVMutableAudioMix()
        mix.inputParameters = mixParams
        return mix
    }
}

/// A one-second black video, made once and kept in Caches. Photo clips stand on it, so the
/// video track never has holes (players and encoders like that much better).
enum BlankVideo {
    private static let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("blank-v1.mp4")
    private static var cached: AVAsset?

    static func asset() async throws -> AVAsset {
        if let cached { return cached }
        if !FileManager.default.fileExists(atPath: url.path) { try await write() }
        let a = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        cached = a
        return a
    }

    private static func write() async throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent("blank-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        let size = 64
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size,
            AVVideoHeightKey: size,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size,
            kCVPixelBufferHeightKey as String: size,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, size, size, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let buffer else { throw BuildError.noClips }
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), 0, CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        // 31 frames at 30 fps so the file is a full second long.
        for i in 0...30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 31, timescale: 30))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? BuildError.noClips }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: tmp, to: url)
    }
}
