import ExportCore
import SwiftUI

struct GalleryView: View {
    let snapshot: Snapshot
    let store: SnapshotStore
    let loader: ThumbnailLoader

    @Environment(\.dismiss) private var dismiss
    @State private var preview = MediaPreview()
    @State private var error: String?
    @State private var section: Section = .media

    private enum Section: String, CaseIterable { case media = "Media", files = "Files" }

    private let media: [ArchivedFile]
    private let documents: [ArchivedFile]

    init(snapshot: Snapshot, chat: Conversation, store: SnapshotStore, loader: ThumbnailLoader) {
        self.snapshot = snapshot
        self.store = store
        self.loader = loader
        let unlinked = Set(chat.unlinkedFiles.map(\.id))
        media = chat.files.filter { MediaKind($0) == .image || MediaKind($0) == .video }
        documents = chat.files.filter { unlinked.contains($0.id) || (MediaKind($0) != .image && MediaKind($0) != .video) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Browse", selection: $section) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding()

                switch section {
                case .media:
                    if media.isEmpty {
                        ContentUnavailableView("No Photos or Videos", systemImage: "photo.on.rectangle")
                    } else {
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 5)], spacing: 5) {
                                ForEach(media) { file in
                                    Button { open(file) } label: {
                                        Thumbnail(file: file, loader: loader)
                                            .frame(height: 96)
                                            .overlay(alignment: .bottomTrailing) {
                                                if MediaKind(file) == .video {
                                                    Image(systemName: "play.fill")
                                                        .foregroundStyle(.white)
                                                        .font(.caption2)
                                                        .padding(6)
                                                        .background(.black.opacity(0.55), in: Circle())
                                                        .padding(5)
                                                }
                                            }
                                            .clipShape(.rect(cornerRadius: 6))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Open \(file.name)")
                                    .help(file.name)
                                }
                            }
                            .padding(.horizontal)
                            .padding(.bottom)
                        }
                    }
                case .files:
                    if documents.isEmpty {
                        ContentUnavailableView("No Other Files", systemImage: "doc")
                    } else {
                        List(documents) { file in
                            Button { open(file) } label: {
                                HStack {
                                    Image(systemName: MediaKind(file).symbol)
                                        .foregroundStyle(Color.viewerAccent)
                                    Text(file.name).lineLimit(2)
                                    Spacer()
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: file.size), countStyle: .file))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("Media Gallery")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .modifier(MediaPreviewHost(preview: preview))
        .alert("Couldn’t Open Attachment", isPresented: Binding(get: { error != nil }, set: {
            if !$0 { error = nil }
        }), presenting: error) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        #if os(macOS)
        .frame(minWidth: 540, minHeight: 460)
        #endif
    }

    private func open(_ file: ArchivedFile) {
        preview.open(file, in: media, snapshot: snapshot, store: store, loader: loader) { error = $0 }
    }
}
