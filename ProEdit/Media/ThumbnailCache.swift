import AVFoundation
import UIKit

/// Small frames for the timeline and trim strip. Memory first, then disk (Caches/thumbs), then a
/// fast decode near the asked time. At most 3 decodes run at once. `onChange` fires when new
/// frames arrive so the timeline can redraw.
@MainActor
final class ThumbnailCache {
    nonisolated static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private let memory = NSCache<NSString, UIImage>()
    private var pending = Set<String>()
    private var queue: [(key: String, uri: String, ms: Int64, isImage: Bool)] = []
    private var running = 0
    private var generators: [String: AVAssetImageGenerator] = [:]
    var onChange: (() -> Void)?

    init() {
        memory.totalCostLimit = 48 * 1024 * 1024
    }

    /// The frame if it is ready; otherwise nil now and onChange later.
    func get(_ uri: String, ms: Int64, isImage: Bool = false) -> UIImage? {
        let key = isImage ? "\(uri)#img" : "\(uri)#\(ms)"
        if let img = memory.object(forKey: key as NSString) { return img }
        if !pending.contains(key) {
            pending.insert(key)
            queue.append((key, uri, isImage ? 0 : ms, isImage))
            pump()
        }
        return nil
    }

    func clear() {
        memory.removeAllObjects()
        generators.removeAll()
    }

    private func pump() {
        while running < 3, !queue.isEmpty {
            // Newest asks first: those are what the user is looking at now.
            let job = queue.removeLast()
            running += 1
            Task {
                let img = await self.load(job.uri, ms: job.ms, isImage: job.isImage, key: job.key)
                if let img { self.memory.setObject(img, forKey: job.key as NSString, cost: Int(img.size.width * img.size.height * 4)) }
                self.pending.remove(job.key)
                self.running -= 1
                if img != nil { self.onChange?() }
                self.pump()
            }
        }
        if queue.count > 120 { // Too far behind (fast scrolling): drop the oldest asks.
            for job in queue.prefix(queue.count - 120) { pending.remove(job.key) }
            queue.removeFirst(queue.count - 120)
        }
    }

    private func diskURL(_ key: String) -> URL {
        let safe = key.data(using: .utf8)!.base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return Self.dir.appendingPathComponent(String(safe.suffix(120)) + ".jpg")
    }

    private func load(_ uri: String, ms: Int64, isImage: Bool, key: String) async -> UIImage? {
        let file = diskURL(key)
        if let data = try? Data(contentsOf: file), let img = UIImage(data: data) { return img }
        var result: UIImage?
        if isImage {
            if let cg = await MediaLibrary.shared.image(for: uri, maxSide: 240) { result = UIImage(cgImage: cg) }
        } else {
            let gen: AVAssetImageGenerator
            if let g = generators[uri] {
                gen = g
            } else {
                guard let asset = await MediaLibrary.shared.asset(for: uri) else { return nil }
                gen = AVAssetImageGenerator(asset: asset)
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 240, height: 240)
                // Nearest key frame is fine for a tiny picture and much faster.
                gen.requestedTimeToleranceBefore = CMTime(value: 500, timescale: 1000)
                gen.requestedTimeToleranceAfter = CMTime(value: 500, timescale: 1000)
                generators[uri] = gen
            }
            if let cg = try? await gen.image(at: cmTime(ms)).image { result = UIImage(cgImage: cg) }
        }
        if let result, let data = result.jpegData(compressionQuality: 0.7) {
            try? data.write(to: file, options: .atomic)
        }
        return result
    }

    /// Remove all saved thumbnails. Returns the bytes freed.
    nonisolated static func clearDisk() -> Int64 {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var bytes: Int64 = 0
        for f in files {
            bytes += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            try? fm.removeItem(at: f)
        }
        return bytes
    }
}
