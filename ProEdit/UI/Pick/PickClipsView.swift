import Photos
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// ProEdit's own Choose clips screen (instead of Apple's picker, so it matches the app).
/// Tap to select; the number shows the order in the video; the total length is always shown.
/// Browse files opens the Files app (iCloud Drive, Downloads, USB drives...).
struct PickClipsView: View {
    let nextLabel: String
    let onBack: () -> Void
    let onPicked: ([PickedMedia]) -> Void

    @StateObject private var model = PickClipsModel()
    @State private var browsing = false
    @State private var pickingVideos = false
    @State private var importing = false
    @State private var importError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.proIcon(size: 40))
                .accessibilityLabel("Back")
                Text("Choose clips").font(.system(size: 19, weight: .bold))
                Spacer()
                Button { browsing = true } label: {
                    Label("Browse files", systemImage: "folder").font(.system(size: 15, weight: .medium))
                }
                .padding(.trailing, 12)
            }
            .foregroundStyle(.white)
            .frame(height: 50)

            ZStack(alignment: .bottom) {
                content
                if model.access == .limited {
                    Button("Choose videos") { pickingVideos = true }
                        .buttonStyle(.pro(.secondary, size: .medium))
                        .padding(8)
                }
            }
            .frame(maxHeight: .infinity)

            footer
        }
        .background(Pro.black.ignoresSafeArea())
        .overlay {
            if importing {
                ZStack {
                    Color.black.opacity(0.6).ignoresSafeArea()
                    ProgressView("Copying files...").tint(Pro.coral).foregroundStyle(.white)
                }
            }
        }
        .fileImporter(isPresented: $browsing, allowedContentTypes: [.movie, .video], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            importFiles(urls)
        }
        .sheet(isPresented: $pickingVideos) {
            VideoPickerSheet { importProviders($0) }
                .ignoresSafeArea()
        }
        .alert("Could not open", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK") { importError = nil }
        } message: { Text(importError ?? "") }
        .onAppear { model.start() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.access {
        case .none where !model.loading, .denied:
            noAccess
        default:
            if model.loading {
                ProgressView().tint(Pro.coral).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.shown.isEmpty {
                Text("Nothing here yet. Tap Browse files to look in Files or iCloud Drive.")
                    .foregroundStyle(Pro.dim).multilineTextAlignment(.center).padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                grid
            }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 4)], spacing: 4) {
                ForEach(model.shown) { e in
                    MediaCell(entry: e, order: model.order(of: e), manager: model.imageManager)
                        .onTapGesture { model.toggle(e) }
                }
            }
            .padding(8)
            .padding(.bottom, model.access == .limited ? 56 : 0)
        }
    }

    private var noAccess: some View {
        VStack(spacing: 12) {
            Text("ProEdit needs to see your videos to show them here.")
                .multilineTextAlignment(.center).foregroundStyle(.white)
            Button("Allow access") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.pro(.primary, size: .large))
            Button("Browse files instead") { browsing = true }
                .buttonStyle(.pro(.outline, size: .medium))
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.picked.isEmpty ? "Tap clips to choose" : "\(model.picked.count) selected")
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                Text("Total \(formatDuration(model.totalMs))").font(.system(size: 14)).foregroundStyle(Pro.dim)
            }
            Spacer()
            Button(nextLabel) {
                let items = model.pickedMedia
                model.clear()
                onPicked(items)
            }
            .buttonStyle(.pro(.primary, size: .large))
            .disabled(model.picked.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Pro.panel.ignoresSafeArea(edges: .bottom))
    }

    private func importFiles(_ urls: [URL]) {
        importing = true
        Task.detached(priority: .userInitiated) {
            var items: [PickedMedia] = []
            for url in urls {
                if let uri = try? MediaLibrary.importFile(url) {
                    items.append(PickedMedia(uri: uri, isImage: MediaLibrary.isImageFile(url)))
                }
            }
            let got = items
            await MainActor.run {
                importing = false
                if got.isEmpty { importError = "Those files could not be copied. Try other files." } else { onPicked(got) }
            }
        }
    }

    private func importProviders(_ providers: [NSItemProvider]) {
        importing = true
        Task.detached(priority: .userInitiated) {
            var items: [PickedMedia] = []
            for provider in providers {
                if let uri = await Self.importVideo(from: provider) {
                    items.append(PickedMedia(uri: uri, isImage: false))
                }
            }
            let got = items
            await MainActor.run {
                importing = false
                if got.isEmpty { importError = "Those videos could not be opened. Try other videos." } else { onPicked(got) }
            }
        }
    }

    nonisolated private static func importVideo(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { cont in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
                let uri = url.flatMap { try? MediaLibrary.importFile($0) }
                cont.resume(returning: uri)
            }
        }
    }
}

private struct VideoPickerSheet: UIViewControllerRepresentable {
    let onPick: ([NSItemProvider]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick, dismiss: dismiss) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .videos
        config.selectionLimit = 0
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: ([NSItemProvider]) -> Void
        let dismiss: DismissAction

        init(onPick: @escaping ([NSItemProvider]) -> Void, dismiss: DismissAction) {
            self.onPick = onPick
            self.dismiss = dismiss
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            dismiss()
            guard !results.isEmpty else { return }
            onPick(results.map(\.itemProvider))
        }
    }
}

// MARK: - Media Cell

private struct MediaCell: View {
    let entry: MediaEntry
    let order: Int?
    let manager: PHCachingImageManager
    @State private var image: UIImage?

    var body: some View {
        Pro.panelRaised
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if entry.isVideo {
                    HStack(spacing: 3) {
                        Image(systemName: "video.fill").font(.system(size: 9))
                        Text(formatDuration(entry.durationMs)).font(.system(size: 11))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                    .padding(5)
                }
            }
            .overlay(alignment: .topTrailing) {
                ZStack {
                    Circle().fill(order != nil ? Pro.yellow : Color.black.opacity(0.3))
                    Circle().stroke(Color.white, lineWidth: 2)
                    if let order {
                        Text("\(order + 1)").font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
                            .transition(.scale(scale: 0.3).combined(with: .opacity))
                    }
                }
                .frame(width: 26, height: 26)
                .scaleEffect(order != nil ? 1.08 : 1)
                // The number pops in when a clip is picked.
                .animation(.spring(response: 0.28, dampingFraction: 0.55), value: order)
                .padding(6)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8).stroke(order != nil ? Pro.yellow : .clear, lineWidth: 3)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .task(id: entry.id) { await load() }
    }

    private func load() async {
        let scale: CGFloat = 3
        let size = CGSize(width: 120 * scale, height: 120 * scale)
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic
        opts.isNetworkAccessAllowed = true
        opts.resizeMode = .fast
        for await img in Self.images(manager, entry.asset, size, opts) {
            image = img
        }
    }

    /// Photos may call back twice (a quick blurry picture, then the sharp one).
    nonisolated private static func images(_ m: PHCachingImageManager, _ a: PHAsset, _ size: CGSize, _ opts: PHImageRequestOptions) -> AsyncStream<UIImage> {
        AsyncStream { cont in
            let id = m.requestImage(for: a, targetSize: size, contentMode: .aspectFill, options: opts) { @Sendable img, info in
                if let img { cont.yield(img) }
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if !degraded { cont.finish() }
            }
            cont.onTermination = { _ in m.cancelImageRequest(id) }
        }
    }
}
