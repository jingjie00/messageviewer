import ExportCore
import SwiftUI
import UniformTypeIdentifiers

extension Color {
    static let viewerAccent = Color(red: 0.13, green: 0.49, blue: 0.40)
}

extension View {
    @ViewBuilder
    func viewerControlSurface(interactive: Bool = false) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            glassEffect(.regular.interactive(interactive), in: Capsule())
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }
}

@main
struct ExportViewerApp: App {
    var body: some Scene {
        #if os(macOS)
        Window("Message Viewer", id: "library") {
            ViewerRoot()
                .frame(minWidth: 640, minHeight: 480)
        }
        .defaultSize(width: 1050, height: 720)
        #else
        WindowGroup {
            ViewerRoot()
        }
        #endif
    }
}

struct ViewerRoot: View {
    @State private var model = ViewerModel()
    @State private var isPicking = false
    @State private var isDropTarget = false
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar

    private static let importDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "dd/MM/yyyy HH:mm"
        return formatter
    }()

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            List(selection: $model.selectedID) {
                ForEach(model.snapshots) { snapshot in
                    NavigationLink(value: snapshot.id) {
                        snapshotRow(snapshot)
                    }
                    .contextMenu {
                        Button("Delete Import", role: .destructive) { model.deletion = snapshot }
                    }
                }
            }
            .navigationTitle("Chats")
            #if os(macOS)
            .navigationSplitViewColumnWidth(min: 205, ideal: 248, max: 310)
            #endif
            .toolbar {
                ToolbarItem {
                    Button("Import ZIP", systemImage: "square.and.arrow.down") { isPicking = true }
                        .labelStyle(.iconOnly)
                        .keyboardShortcut("o")
                        .disabled(!model.canImport)
                        .help("Import ZIP")
                }
            }
            .overlay {
                if model.snapshots.isEmpty, !model.isStarting {
                    Text("No imported chats")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let progress = model.importProgress { importProgress(progress) }
            }
        } detail: {
            if let snapshot = model.selected {
                if model.loadedID == snapshot.id, let conversation = model.conversation {
                    ConversationView(snapshot: snapshot, chat: conversation, store: model.store) {
                        model.setOwnSender($0, for: snapshot)
                    } onDelete: {
                        model.deletion = snapshot
                    } onError: {
                        model.error = $0
                    }
                    .id(snapshot.id)
                } else if let error = model.loadError {
                    ContentUnavailableView("Couldn’t Open Chat", systemImage: "exclamationmark.bubble", description: Text(error))
                } else {
                    ProgressView("Opening chat…")
                }
            } else if model.isStarting {
                ProgressView("Opening library…")
            } else {
                ContentUnavailableView {
                    Label("Open a WhatsApp Export", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    #if os(macOS)
                    Text("Choose a ZIP file or drop it here.")
                    #else
                    Text("Choose a ZIP file from Files.")
                    #endif
                } actions: {
                    importButton
                }
            }
        }
        .tint(.viewerAccent)
        #if os(macOS)
        .dropDestination(for: URL.self) { urls, _ in
            guard let archive = urls.first(where: { $0.isFileURL && $0.pathExtension.lowercased() == "zip" }),
                  model.canImport else { return false }
            model.importZIP(archive)
            return true
        } isTargeted: { isDropTarget = $0 }
        .overlay {
            if isDropTarget && model.canImport {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.viewerAccent, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        #endif
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.zip]) { result in
            switch result {
            case .success(let url): model.importZIP(url)
            case .failure(let error): model.error = error.localizedDescription
            }
        }
        .sheet(item: Binding(get: { model.draft }, set: {
            if $0 == nil, model.draft != nil { model.cancelImport() }
        })) { draft in
            ImportOptions(draft: draft) { candidate, order, sender in
                model.saveImport(draft, path: candidate.path, order: order, ownSender: sender)
            } onCancel: {
                model.cancelImport()
            }
            .interactiveDismissDisabled()
        }
        .alert("Delete Import?", isPresented: Binding(get: { model.deletion != nil }, set: {
            if !$0 { model.deletion = nil }
        }), presenting: model.deletion) { snapshot in
            Button("Delete Import", role: .destructive) { model.delete(snapshot) }
            Button("Cancel", role: .cancel) {}
        } message: { snapshot in
            Text("This removes the local copy of “\(snapshot.displayTitle)” and its previews.")
        }
        .alert("Message Viewer", isPresented: Binding(get: { model.error != nil }, set: {
            if !$0 { model.error = nil }
        }), presenting: model.error) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error)
        }
        .task { await model.start() }
        .onChange(of: model.selectedID) {
            model.loadSelection()
            #if os(iOS)
            compactColumn = model.selectedID == nil ? .sidebar : .detail
            #endif
        }
    }

    @ViewBuilder
    private var importButton: some View {
        let button = Button("Import ZIP…") { isPicking = true }
            .disabled(!model.canImport)
        if #available(macOS 26.0, iOS 26.0, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    private func snapshotRow(_ snapshot: Snapshot) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "bubble.left.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.viewerAccent)
                .frame(width: 35, height: 35)
                .background(Color.viewerAccent.opacity(0.13), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(snapshot.displayTitle).fontWeight(.medium).lineLimit(1)
                if let sender = snapshot.ownSender {
                    Text("From \(sender)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(Self.importDateFormatter.string(from: snapshot.importedAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
    }

    private func importProgress(_ progress: Double) -> some View {
        HStack {
            if progress < 1 {
                ProgressView("Copying ZIP…", value: progress)
            } else {
                ProgressView("Reading transcript…").controlSize(.small)
            }
            Button("Cancel", systemImage: "xmark.circle") { model.cancelImport() }
                .labelStyle(.iconOnly)
                .help("Cancel import")
        }
        .padding(12)
        .viewerControlSurface(interactive: true)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }
}

private struct ImportOptions: View {
    let draft: ImportDraft
    let onImport: (TranscriptCandidate, DateOrder, String?) -> Void
    let onCancel: () -> Void
    @State private var transcriptPath: String
    @State private var chosenOrder: DateOrder?
    @State private var ownSender: String?

    init(draft: ImportDraft, onImport: @escaping (TranscriptCandidate, DateOrder, String?) -> Void,
         onCancel: @escaping () -> Void) {
        self.draft = draft
        self.onImport = onImport
        self.onCancel = onCancel
        _transcriptPath = State(initialValue: draft.transcripts.first?.path ?? "")
    }

    private var candidate: TranscriptCandidate? { draft.transcripts.first { $0.path == transcriptPath } }
    private var order: DateOrder? {
        guard let choices = candidate?.dateOrders else { return nil }
        return choices.count == 1 ? choices.first : chosenOrder
    }
    private var senders: [String] {
        guard let candidate, let order else { return [] }
        return candidate.senders(for: order)
    }

    var body: some View {
        NavigationStack {
            Form {
                if draft.transcripts.count > 1 {
                    Picker("Transcript", selection: $transcriptPath) {
                        ForEach(draft.transcripts) { Text($0.path).tag($0.path) }
                    }
                    .onChange(of: transcriptPath) {
                        chosenOrder = nil
                        ownSender = nil
                    }
                }
                if let candidate, candidate.dateOrders.count > 1 {
                    Picker("Date order", selection: $chosenOrder) {
                        Text("Choose a date order").tag(nil as DateOrder?)
                        ForEach(candidate.dateOrders) { Text($0.label).tag(Optional($0)) }
                    }
                }
                if order != nil {
                    Section("Who are you in this chat?") {
                        if senders.isEmpty {
                            Text("This export has no named senders.")
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Your name", selection: $ownSender) {
                                Text("Choose your name").tag(nil as String?)
                                ForEach(senders, id: \.self) { Text($0).tag(Optional($0)) }
                            }
                            Text("Your messages will appear on the right.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if ownSender == nil, let candidate, let order {
                                Button("Import Without Choosing") { onImport(candidate, order, nil) }
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .onChange(of: senders) {
                if let ownSender, !senders.contains(ownSender) { self.ownSender = nil }
            }
            .navigationTitle("Import Chat")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        if let candidate, let order { onImport(candidate, order, ownSender) }
                    }
                    .disabled(order == nil || !senders.isEmpty && ownSender == nil)
                }
            }
        }
        #if os(macOS)
        .frame(width: 500, height: 300)
        #endif
    }
}
