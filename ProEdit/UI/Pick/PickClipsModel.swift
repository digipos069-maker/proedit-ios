import Photos
import PhotosUI
import UIKit

struct MediaEntry: Identifiable, Equatable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
    var isVideo: Bool { asset.mediaType == .video }
    var durationMs: Int64 { Int64((asset.duration * 1000).rounded()) }
    var uri: String { MediaLibrary.photosUri(asset.localIdentifier) }
}

enum PickTab: String, CaseIterable {
    case videos = "Videos", photos = "Photos", all = "All"
}

enum PhotoAccess { case none, denied, limited, full }

/// Reads the phone's videos and photos (newest first) for ProEdit's own Choose clips screen.
@MainActor
final class PickClipsModel: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    @Published private(set) var loading = true
    @Published private(set) var items: [MediaEntry] = []
    @Published var tab: PickTab = .all
    /// Picked items, in the order they were tapped.
    @Published private(set) var picked: [MediaEntry] = []
    @Published private(set) var access: PhotoAccess = .none

    let imageManager = PHCachingImageManager()

    var shown: [MediaEntry] {
        switch tab {
        case .videos: return items.filter { $0.isVideo }
        case .photos: return items.filter { !$0.isVideo }
        case .all: return items
        }
    }

    /// Photos count as 3 seconds, the default photo length.
    var totalMs: Int64 { picked.reduce(0) { $0 + ($1.isVideo ? $1.durationMs : imageDefaultMs) } }

    func order(of e: MediaEntry) -> Int? { picked.firstIndex { $0.id == e.id } }

    override init() {
        super.init()
        PHPhotoLibrary.shared().register(self)
    }

    deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }

    func start() {
        updateAccess(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        if access == .none {
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                Task { @MainActor in
                    self.updateAccess(status)
                    self.load()
                }
            }
        } else {
            load()
        }
    }

    private func updateAccess(_ s: PHAuthorizationStatus) {
        switch s {
        case .authorized: access = .full
        case .limited: access = .limited
        case .denied, .restricted: access = .denied
        default: access = .none
        }
    }

    func load() {
        guard access == .full || access == .limited else {
            loading = false
            return
        }
        Task.detached(priority: .userInitiated) {
            let opts = PHFetchOptions()
            opts.predicate = NSPredicate(format: "mediaType == %d || mediaType == %d", PHAssetMediaType.video.rawValue, PHAssetMediaType.image.rawValue)
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let result = PHAsset.fetchAssets(with: opts)
            var list: [MediaEntry] = []
            list.reserveCapacity(result.count)
            result.enumerateObjects { a, _, _ in list.append(MediaEntry(asset: a)) }
            await MainActor.run {
                // Keep earlier picks that still exist (for example after "Choose more").
                let ids = Set(list.map(\.id))
                self.items = list
                self.picked = self.picked.filter { ids.contains($0.id) }
                self.loading = false
            }
        }
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in
            self.updateAccess(PHPhotoLibrary.authorizationStatus(for: .readWrite))
            self.load()
        }
    }

    func toggle(_ e: MediaEntry) {
        if let i = order(of: e) { picked.remove(at: i) } else { picked.append(e) }
    }

    func clear() { picked = [] }

    var pickedMedia: [PickedMedia] { picked.map { PickedMedia(uri: $0.uri, isImage: !$0.isVideo) } }

    /// "Choose more" for limited access: Apple's own sheet to add items.
    func chooseMore() {
        guard let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return }
        var top = root
        while let p = top.presentedViewController { top = p }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
    }
}
