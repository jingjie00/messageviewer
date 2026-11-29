import ExportCore
import QuickLook
import SwiftUI

struct PhotoBrowser: View {
    struct Selection: Identifiable {
        let id = UUID()
        let files: [ArchivedFile]
        let initialIndex: Int
        let snapshot: Snapshot
        let store: SnapshotStore
        let loader: ThumbnailLoader
    }

    private struct LoadedPhoto: Sendable {
        let id: ArchivedFile.ID
        let original: ExtractedFile
        let image: CGImage?
    }

    let selection: Selection
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @State private var loadedPhoto: LoadedPhoto?
    @State private var failedID: ArchivedFile.ID?
    @State private var originalURL: URL?
    @FocusState private var navigationFocused: Bool

    init(selection: Selection) {
        self.selection = selection
        _index = State(initialValue: selection.initialIndex)
    }

    private var current: ArchivedFile { selection.files[index] }
    private var currentPhoto: LoadedPhoto? { loadedPhoto?.id == current.id ? loadedPhoto : nil }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                photoStage
                if selection.files.count > 1 { photoStrip }
            }
            .navigationTitle(current.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .quickLookPreview($originalURL)
        .task(id: current.id) {
            navigationFocused = true
            await load(current)
        }
        .onDisappear { removeLoadedPhoto() }
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 740, minHeight: 430, idealHeight: 560)
        #endif
    }

    private var photoStage: some View {
        ZStack {
            Color(white: 0.09)
            if let image = currentPhoto?.image {
                Image(image, scale: 1, label: Text(current.name))
                    .resizable()
                    .scaledToFit()
                    .padding(selection.files.count > 1 ? 12 : 0)
            } else if failedID == current.id || currentPhoto != nil {
                Text("Photo preview unavailable")
                    .foregroundStyle(.white)
            } else {
                ProgressView().tint(.white).accessibilityLabel("Loading photo")
            }

            if selection.files.count > 1 {
                HStack {
                    navigationButton("Previous Photo", icon: "chevron.left", offset: -1)
                    Spacer()
                    navigationButton("Next Photo", icon: "chevron.right", offset: 1)
                }
                .padding(.horizontal, 10)
                .padding(.top, 32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .focusEffectDisabled()
        .focused($navigationFocused)
        .onKeyPress(.leftArrow) {
            select(index - 1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            select(index + 1)
            return .handled
        }
        .overlay(alignment: .top) {
            if selection.files.count > 1 {
                Text("\(index + 1) of \(selection.files.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.68), in: Capsule())
                    .padding(8)
                    .accessibilityLabel("Photo \(index + 1) of \(selection.files.count)")
            }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                originalURL = currentPhoto?.original.url
            } label: {
                photoControl("Quick Look Original", icon: "eye")
            }
            .buttonStyle(.plain)
            .disabled(currentPhoto == nil)
            .opacity(currentPhoto == nil ? 0.35 : 1)
            .help("Quick Look Original")
            .padding(10)
        }
    }

    private func navigationButton(_ title: String, icon: String, offset: Int) -> some View {
        let destination = index + offset
        let available = selection.files.indices.contains(destination)
        return Button { select(destination) } label: {
            photoControl(title, icon: icon)
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .opacity(available ? 1 : 0.35)
        .help(title)
    }

    private func photoControl(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .labelStyle(.iconOnly)
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(.black.opacity(0.68), in: Circle())
            .contentShape(Circle())
    }

    private var photoStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(selection.files.indices, id: \.self) { position in
                        let file = selection.files[position]
                        Button { select(position) } label: {
                            Thumbnail(file: file, loader: selection.loader, maxPixelSize: 160)
                                .frame(width: 58, height: 48)
                                .clipShape(.rect(cornerRadius: 7))
                                .padding(3)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 9)
                                        .strokeBorder(position == index ? Color.viewerAccent : .clear, lineWidth: 2)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Photo \(position + 1), \(file.name)")
                        .accessibilityAddTraits(position == index ? .isSelected : [])
                        .help(file.name)
                        .id(position)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            }
            .frame(height: 68)
            .background(.bar)
            .task(id: index) {
                await Task.yield()
                if !Task.isCancelled { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }

    private func select(_ position: Int) {
        guard selection.files.indices.contains(position), position != index else { return }
        originalURL = nil
        index = position
    }

    private func load(_ file: ArchivedFile) async {
        guard !Task.isCancelled, current.id == file.id else { return }
        removeLoadedPhoto()
        failedID = nil
        let store = selection.store
        let snapshot = selection.snapshot
        do {
            let photo = try await offMain {
                let source = try store.extract(file, from: snapshot)
                return LoadedPhoto(id: file.id, original: source,
                                   image: downsamplePhoto(at: source.url, maxPixelSize: 2560))
            }
            guard !Task.isCancelled, current.id == file.id else {
                photo.original.remove()
                return
            }
            loadedPhoto = photo
        } catch {
            if !Task.isCancelled, current.id == file.id { failedID = file.id }
        }
    }

    private func removeLoadedPhoto() {
        loadedPhoto?.original.remove()
        loadedPhoto = nil
    }
}
