import AVFoundation
import AVKit
import ExportCore
import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

enum MediaKind {
    case image, video, audio, document

    init(_ file: ArchivedFile) {
        let ext = (file.name as NSString).pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        if type?.conforms(to: .image) == true || ext == "webp" { self = .image }
        else if type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true { self = .video }
        else if type?.conforms(to: .audio) == true || ["opus", "ogg"].contains(ext) { self = .audio }
        else { self = .document }
    }

    var symbol: String {
        switch self {
        case .image: "photo"
        case .video: "play.rectangle"
        case .audio: "waveform"
        case .document: "doc"
        }
    }
}

func downsamplePhoto(at url: URL, maxPixelSize: Int) -> CGImage? {
    let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
    let options = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        kCGImageSourceShouldCacheImmediately: true
    ] as CFDictionary
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
}

actor ThumbnailLoader {
    private struct Key: Hashable {
        let fileID: ArchivedFile.ID
        let maxPixelSize: Int
    }

    private struct Cached {
        let image: CGImage
        let cost: Int
        var used: Int
    }

    private let store: SnapshotStore
    private let snapshot: Snapshot
    private let capacity = 16 * 1024 * 1024
    private var cache: [Key: Cached] = [:]
    private var cacheCost = 0
    private var sequence = 0
    private var active = 0
    private var waiters: [(UUID, CheckedContinuation<Bool, Never>)] = []

    init(store: SnapshotStore, snapshot: Snapshot) {
        self.store = store
        self.snapshot = snapshot
    }

    func image(for file: ArchivedFile, maxPixelSize: Int) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let key = Key(fileID: file.id, maxPixelSize: maxPixelSize)
        if let image = cached(key) { return image }
        guard await acquire() else { return nil }
        defer { release() }
        guard !Task.isCancelled else { return nil }
        if let image = cached(key) { return image }
        let store = store
        let snapshot = snapshot
        do {
            let image = try await offMain { () -> CGImage? in
                let media = try store.extract(file, from: snapshot)
                defer { media.remove() }
                switch MediaKind(file) {
                case .image:
                    return downsamplePhoto(at: media.url, maxPixelSize: maxPixelSize)
                case .video:
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: media.url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
                    return try await generator.image(at: .zero).image
                case .audio, .document:
                    return nil
                }
            }
            try Task.checkCancellation()
            if let image { insert(image, for: key) }
            return image
        } catch {
            return nil
        }
    }

    private func cached(_ key: Key) -> CGImage? {
        guard var entry = cache[key] else { return nil }
        sequence += 1
        entry.used = sequence
        cache[key] = entry
        return entry.image
    }

    private func insert(_ image: CGImage, for key: Key) {
        let cost = image.bytesPerRow * image.height
        guard cost <= capacity else { return }
        if let old = cache.removeValue(forKey: key) { cacheCost -= old.cost }
        while cacheCost + cost > capacity,
              let oldest = cache.min(by: { $0.value.used < $1.value.used }) {
            cacheCost -= oldest.value.cost
            cache.removeValue(forKey: oldest.key)
        }
        sequence += 1
        cache[key] = Cached(image: image, cost: cost, used: sequence)
        cacheCost += cost
    }

    private func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if active < 2 {
            active += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: false) }
                else { waiters.append((id, continuation)) }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        if let index = waiters.firstIndex(where: { $0.0 == id }) {
            waiters.remove(at: index).1.resume(returning: false)
        }
    }

    private func release() {
        if waiters.isEmpty { active -= 1 }
        else { waiters.removeFirst().1.resume(returning: true) }
    }
}

struct Thumbnail: View {
    let file: ArchivedFile
    let loader: ThumbnailLoader
    var maxPixelSize = 768
    @State private var image: CGImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Rectangle().fill(.quaternary)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: MediaKind(file).symbol)
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .task(id: file.id) {
            let result = await loader.image(for: file, maxPixelSize: maxPixelSize)
            if !Task.isCancelled { image = result }
        }
        .onDisappear { image = nil }
        .accessibilityHidden(true)
    }
}

@MainActor
@Observable
final class MediaPreview {
    struct Playback: Identifiable {
        let url: URL
        let player: AVPlayer
        let isAudio: Bool
        var id: URL { url }
    }

    var quickLook: URL?
    var playback: Playback?
    var photoSelection: PhotoBrowser.Selection?
    var isOpening = false
    let downloads = AttachmentDownload()
    @ObservationIgnored private var file: ExtractedFile?
    @ObservationIgnored private var job: Task<Void, Never>?

    func open(_ attachment: ArchivedFile, in files: [ArchivedFile], snapshot: Snapshot,
              store: SnapshotStore, loader: ThumbnailLoader,
              onError: @escaping (String) -> Void) {
        guard !isOpening, file == nil, photoSelection == nil else { return }
        let kind = MediaKind(attachment)
        if kind == .image {
            let photos = files.filter { MediaKind($0) == .image }
            let index = photos.firstIndex { $0.id == attachment.id }
            photoSelection = PhotoBrowser.Selection(files: index == nil ? [attachment] : photos,
                                                    initialIndex: index ?? 0, snapshot: snapshot,
                                                    store: store, loader: loader)
            return
        }
        isOpening = true
        job = Task {
            defer { isOpening = false }
            do {
                let (extracted, playable) = try await offMain {
                    let media = try store.extract(attachment, from: snapshot)
                    let isPlayable: Bool
                    if kind == .audio || kind == .video {
                        isPlayable = (try? await AVURLAsset(url: media.url).load(.isPlayable)) == true
                    } else {
                        isPlayable = false
                    }
                    return (media, isPlayable)
                }
                guard !Task.isCancelled else {
                    extracted.remove()
                    return
                }
                file = extracted
                if playable {
                    playback = Playback(url: extracted.url, player: AVPlayer(url: extracted.url), isAudio: kind == .audio)
                } else {
                    quickLook = extracted.url
                }
            } catch {
                if !Task.isCancelled { onError(error.localizedDescription) }
            }
        }
    }

    func cleanup() {
        playback?.player.pause()
        file?.remove()
        file = nil
    }

    func stop() {
        job?.cancel()
        playback?.player.pause()
        playback = nil
        quickLook = nil
        photoSelection = nil
        cleanup()
    }
}

struct MediaPreviewHost: ViewModifier {
    @Bindable var preview: MediaPreview

    func body(content: Content) -> some View {
        content
            .quickLookPreview($preview.quickLook)
            .onChange(of: preview.quickLook) {
                if preview.quickLook == nil { preview.cleanup() }
            }
            .sheet(item: $preview.playback, onDismiss: preview.cleanup) { item in
                PlaybackView(item: item)
            }
            .sheet(item: $preview.photoSelection) { selection in
                PhotoBrowser(selection: selection)
            }
            .overlay(alignment: .bottom) {
                if preview.isOpening {
                    ProgressView("Opening attachment…")
                        .padding(12)
                        .viewerControlSurface()
                        .padding()
                }
            }
            .onDisappear { preview.stop() }
            .modifier(AttachmentDownloadHost(downloads: preview.downloads))
    }
}

private struct PlaybackView: View {
    let item: MediaPreview.Playback
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VideoPlayer(player: item.player)
                .frame(minHeight: item.isAudio ? 100 : 280)
                .navigationTitle(item.url.lastPathComponent)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
                .onAppear { item.player.play() }
                .onDisappear { item.player.pause() }
        }
        #if os(macOS)
        .frame(minWidth: 530, minHeight: item.isAudio ? 160 : 350)
        #endif
    }
}
