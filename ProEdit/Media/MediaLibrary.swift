import AVFoundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

/// Finds the media behind a clip's uri:
/// - "ph://<local id>" is an item in the Photos library (nothing is copied).
/// - "file://<name>" is a file the user brought in with Browse files, music or a voiceover;
///   it is copied into Documents/media so it keeps working after the picker closes.
actor MediaLibrary {
    static let shared = MediaLibrary()

    static let mediaDir: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("media", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var assets: [String: AVAsset] = [:]
    private var images: [String: CGImage] = [:]

    // MARK: Uris

    static func photosUri(_ localId: String) -> String { "ph://" + localId }

    static func fileUri(_ name: String) -> String { "file://" + name }

    static func fileURL(for uri: String) -> URL? {
        guard uri.hasPrefix("file://") else { return nil }
        return mediaDir.appendingPathComponent(String(uri.dropFirst("file://".count)))
    }

    static func localId(for uri: String) -> String? {
        uri.hasPrefix("ph://") ? String(uri.dropFirst("ph://".count)) : nil
    }

    /// Copy a picked file into the media folder. Returns its uri.
    static func importFile(_ url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.isEmpty ? "bin" : url.pathExtension
        let name = UUID().uuidString + "." + ext
        let dest = mediaDir.appendingPathComponent(name)
        try FileManager.default.copyItem(at: url, to: dest)
        return fileUri(name)
    }

    /// A new file in the media folder (for voice recordings).
    static func newFile(ext: String) -> (uri: String, url: URL) {
        let name = UUID().uuidString + "." + ext
        return (fileUri(name), mediaDir.appendingPathComponent(name))
    }

    static func isImageFile(_ url: URL) -> Bool {
        (UTType(filenameExtension: url.pathExtension)?.conforms(to: .image)) ?? false
    }

    // MARK: Video and audio

    func asset(for uri: String) async -> AVAsset? {
        if let a = assets[uri] { return a }
        var result: AVAsset?
        if let url = Self.fileURL(for: uri) {
            result = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        } else if let id = Self.localId(for: uri),
                  let ph = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject {
            result = await withCheckedContinuation { (cont: CheckedContinuation<AVAsset?, Never>) in
                let opts = PHVideoRequestOptions()
                opts.isNetworkAccessAllowed = true // download from iCloud if needed
                opts.deliveryMode = .highQualityFormat
                opts.version = .current
                PHImageManager.default().requestAVAsset(forVideo: ph, options: opts) { @Sendable asset, _, _ in
                    cont.resume(returning: asset)
                }
            }
        }
        if let result { assets[uri] = result }
        return result
    }

    // MARK: Photos

    /// The photo, upright, with its long side at most `maxSide` pixels.
    func image(for uri: String, maxSide: CGFloat = 2160) async -> CGImage? {
        let key = "\(uri)#\(Int(maxSide))"
        if let i = images[key] { return i }
        var result: CGImage?
        if let url = Self.fileURL(for: uri) {
            result = Self.downsample(url: url, maxSide: maxSide)
        } else if let id = Self.localId(for: uri),
                  let ph = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject {
            result = await withCheckedContinuation { (cont: CheckedContinuation<CGImage?, Never>) in
                let opts = PHImageRequestOptions()
                opts.isNetworkAccessAllowed = true
                opts.deliveryMode = .highQualityFormat
                opts.resizeMode = .exact
                opts.isSynchronous = false
                let target = CGSize(width: maxSide, height: maxSide)
                PHImageManager.default().requestImage(for: ph, targetSize: target, contentMode: .aspectFit, options: opts) { @Sendable img, _ in
                    cont.resume(returning: img.flatMap(Self.uprightCGImage))
                }
            }
        }
        if let result, maxSide >= 1000 { images[key] = result }
        return result
    }

    /// Small pictures only need a small decode.
    static func downsample(url: URL, maxSide: CGFloat) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, // upright
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// UIImage keeps orientation separately; bake it in so Core Image sees the photo upright.
    static func uprightCGImage(_ image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cg = image.cgImage { return cg }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }.cgImage
    }

    // MARK: Reading clips

    /// Make a clip for a video or photo. nil if it cannot be opened.
    func readClip(uri: String, isImage: Bool) async -> Clip? {
        if isImage {
            var w = 0, h = 0
            if let id = Self.localId(for: uri),
               let ph = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject {
                w = ph.pixelWidth; h = ph.pixelHeight
            } else if let img = await image(for: uri, maxSide: 4096) {
                w = img.width; h = img.height
            } else {
                return nil
            }
            var clip = Clip(uri: uri, sourceDurationMs: imageMaxMs, endMs: imageDefaultMs, width: w, height: h, isImage: true)
            clip.volume = 0
            return clip
        }
        guard let asset = await asset(for: uri) else { return nil }
        do {
            let duration = try await asset.load(.duration)
            let ms = Int64((duration.seconds * 1000).rounded())
            guard ms > 0 else { return nil }
            var w = 0, h = 0
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
                let r = CGRect(origin: .zero, size: size).applying(transform)
                w = Int(abs(r.width).rounded()); h = Int(abs(r.height).rounded())
            } else {
                return nil
            }
            return Clip(uri: uri, sourceDurationMs: ms, width: w, height: h)
        } catch {
            return nil
        }
    }

    func audioDurationMs(uri: String) async -> Int64? {
        guard let asset = await asset(for: uri),
              let d = try? await asset.load(.duration), d.seconds.isFinite, d.seconds > 0 else { return nil }
        return Int64((d.seconds * 1000).rounded())
    }

    /// Is this Photos item a video? (Used when a picked item's type is not known.)
    static func isVideo(localId: String) -> Bool {
        PHAsset.fetchAssets(withLocalIdentifiers: [localId], options: nil).firstObject?.mediaType == .video
    }
}
