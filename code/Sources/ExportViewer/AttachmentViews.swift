import ExportCore
import SwiftUI

@MainActor
@Observable
final class AttachmentDownload {
    struct Notice: Identifiable {
        let id = UUID()
        let text: String
        let icon: String
    }

    var activeFileID: ArchivedFile.ID?
    var notice: Notice?
    #if os(iOS)
    private var preparedExport: PreparedAttachmentExport?
    var exportURL: URL? { preparedExport?.file.url }
    var showingPicker = false
    #endif

    func save(_ file: ArchivedFile, from snapshot: Snapshot, using store: SnapshotStore) {
        guard activeFileID == nil else { return }
        activeFileID = file.id
        notice = nil
        Task {
            do {
                #if os(macOS)
                let saved = try await offMain {
                    try store.saveAttachment(file, from: snapshot, to: .downloadsDirectory)
                }
                notice = Notice(text: "Saved \(saved.lastPathComponent) to Downloads", icon: "checkmark.circle")
                activeFileID = nil
                #else
                let extracted = try await offMain { try store.extract(file, from: snapshot) }
                preparedExport = PreparedAttachmentExport(file: extracted)
                showingPicker = true
                #endif
            } catch {
                showError(error)
            }
        }
    }

    #if os(iOS)
    func finishExport(_ result: Result<URL, Error>? = nil) {
        preparedExport = nil
        activeFileID = nil
        switch result {
        case .success(let url):
            notice = Notice(text: "Saved \(url.lastPathComponent) to Files", icon: "checkmark.circle")
        case .failure(let error):
            showError(error)
        case nil:
            break
        }
    }

    #endif

    private func showError(_ error: Error) {
        activeFileID = nil
        notice = Notice(text: "Couldn’t save attachment. \(error.localizedDescription)", icon: "exclamationmark.circle")
    }
}

#if os(iOS)
private final class PreparedAttachmentExport {
    let file: ExtractedFile

    init(file: ExtractedFile) { self.file = file }

    deinit { file.remove() }
}
#endif

struct AttachmentDownloadHost: ViewModifier {
    @Bindable var downloads: AttachmentDownload

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .fileMover(isPresented: $downloads.showingPicker, file: downloads.exportURL) {
                downloads.finishExport($0)
            } onCancellation: {
                downloads.finishExport()
            }
            #endif
            .overlay(alignment: .bottom) {
                if let notice = downloads.notice {
                    Label(notice.text, systemImage: notice.icon)
                        .font(.callout)
                        .padding(12)
                        .viewerControlSurface()
                        .padding()
                        .allowsHitTesting(false)
                }
            }
            .task(id: downloads.notice?.id) {
                guard let notice = downloads.notice else { return }
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled, downloads.notice?.id == notice.id { downloads.notice = nil }
            }
    }
}

struct AttachmentDownloadButton: View {
    let file: ArchivedFile
    let snapshot: Snapshot
    let store: SnapshotStore
    let downloads: AttachmentDownload

    var body: some View {
        Button {
            downloads.save(file, from: snapshot, using: store)
        } label: {
            Group {
                if downloads.activeFileID == file.id {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.down.to.line")
                        .font(.callout.weight(.semibold))
                }
            }
            .frame(width: 32, height: 32)
            .background(.regularMaterial, in: Circle())
            .padding(4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(downloads.activeFileID != nil)
        #if os(macOS)
        .accessibilityLabel("Download \(file.name)")
        .help("Save to Downloads")
        #else
        .accessibilityLabel("Save \(file.name) to Files")
        #endif
    }
}

struct FileAttachmentCard: View {
    let file: ArchivedFile
    let title: Text
    let download: AttachmentDownloadButton
    let open: () -> Void

    private var fileType: String { (file.name as NSString).pathExtension.uppercased() }

    private var details: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: file.size), countStyle: .file)
        return fileType.isEmpty ? size : "\(size) · \(fileType)"
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: open) {
                HStack(spacing: 8) {
                    ZStack(alignment: .bottom) {
                        Image(systemName: "doc.fill")
                            .font(.system(size: 32, weight: .medium))
                            .foregroundStyle(Color.viewerAccent)
                        if !fileType.isEmpty {
                            Text(String(fileType.prefix(4)))
                                .font(.system(size: 7, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.bottom, 5)
                        }
                    }
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        title.font(.callout.weight(.medium)).lineLimit(2)
                        Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open \(file.name)")
            .accessibilityValue(details)
            .help(file.name)

            download
        }
        .padding(.vertical, 5)
        .padding(.leading, 8)
        .padding(.trailing, 3)
        .background(.quaternary.opacity(0.65), in: .rect(cornerRadius: 10))
    }
}
