import ExportCore
import SwiftUI

struct ConversationView: View {
    private static let linkDetector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    let snapshot: Snapshot
    let chat: Conversation
    let store: SnapshotStore
    let onChooseSender: (String?) -> Void
    let onDelete: () -> Void
    let onError: (String) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var loader: ThumbnailLoader
    @State private var preview = MediaPreview()
    @State private var showGallery = false
    @State private var isSearching = false
    @State private var query = ""
    @State private var matches: [Int] = []
    @State private var matchIndex = 0
    @State private var jump: ScrollJump?
    @FocusState private var searchFocused: Bool

    private struct ScrollJump: Equatable {
        let messageID: Int
        let anchor: UnitPoint
        let requestID = UUID()
    }

    init(snapshot: Snapshot, chat: Conversation, store: SnapshotStore,
         onChooseSender: @escaping (String?) -> Void, onDelete: @escaping () -> Void,
         onError: @escaping (String) -> Void) {
        self.snapshot = snapshot
        self.chat = chat
        self.store = store
        self.onChooseSender = onChooseSender
        self.onDelete = onDelete
        self.onError = onError
        _loader = State(initialValue: ThumbnailLoader(store: store, snapshot: snapshot))
    }

    var body: some View {
        let searchTerm = query.trimmingCharacters(in: .whitespacesAndNewlines)
        ScrollViewReader { proxy in
            conversationContent(searchTerm: searchTerm)
            .task(id: snapshot.id) {
                if let last = chat.messages.last { jump = ScrollJump(messageID: last.id, anchor: .bottom) }
            }
            .task(id: jump) {
                guard let jump else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(jump.messageID, anchor: jump.anchor)
                #if os(macOS)
                // The list initially estimates the heights of rows it has yet to display.
                try? await Task.sleep(for: .milliseconds(70))
                if !Task.isCancelled { proxy.scrollTo(jump.messageID, anchor: jump.anchor) }
                #endif
            }
            .task(id: searchTerm) {
                matches = []
                matchIndex = 0
                guard !searchTerm.isEmpty else { return }
                do {
                    try await Task.sleep(for: .milliseconds(150))
                    let chat = chat
                    let result = try await offMain { try chat.matchIDs(for: searchTerm) }
                    try Task.checkCancellation()
                    matches = result
                    if let latest = result.last {
                        matchIndex = result.count - 1
                        jump = ScrollJump(messageID: latest, anchor: .center)
                    }
                } catch {}
            }
        }
        .navigationTitle(snapshot.displayTitle)
        #if os(macOS)
        .navigationSubtitle(snapshot.ownSender.map { "From \($0)" } ?? "")
        #else
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            #if os(iOS)
            if let sender = snapshot.ownSender {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text(snapshot.displayTitle)
                            .font(.headline)
                            .lineLimit(1)
                        Text("From \(sender)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            #endif
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Search Chat", systemImage: "magnifyingglass") {
                    isSearching.toggle()
                    if !isSearching { query = "" }
                }
                .keyboardShortcut("f")
                .help("Search Chat")

                Button("Media Gallery", systemImage: "photo.on.rectangle") { showGallery = true }
                    .disabled(chat.files.isEmpty)
                    .help("Media Gallery")

                Menu {
                    Menu {
                        Button {
                            onChooseSender(nil)
                        } label: {
                            if snapshot.ownSender == nil { Label("No selection", systemImage: "checkmark") }
                            else { Text("No selection") }
                        }
                        Divider()
                        ForEach(chat.senders, id: \.self) { sender in
                            Button {
                                onChooseSender(sender)
                            } label: {
                                if snapshot.ownSender == sender { Label(sender, systemImage: "checkmark") }
                                else { Text(sender) }
                            }
                        }
                    } label: {
                        Label("Choose You", systemImage: "person.crop.circle")
                    }
                    .disabled(chat.senders.isEmpty)

                    Button("Delete Import", systemImage: "trash", role: .destructive, action: onDelete)
                } label: {
                    Label("Chat Options", systemImage: "ellipsis.circle")
                }
                .help("Chat Options")
            }
        }
        .modifier(MediaPreviewHost(preview: preview))
        .sheet(isPresented: $showGallery) {
            GalleryView(snapshot: snapshot, chat: chat, store: store, loader: loader)
        }
    }

    @ViewBuilder
    private func conversationContent(searchTerm: String) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            messageList(searchTerm: searchTerm)
                .safeAreaBar(edge: .top, spacing: 0) {
                    if isSearching {
                        searchBar
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .viewerControlSurface(interactive: true)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                    }
                }
                .background { canvas.backgroundExtensionEffect() }
        } else {
            VStack(spacing: 0) {
                if isSearching { searchBar.padding(12).background(.bar) }
                messageList(searchTerm: searchTerm)
            }
            .background(canvas)
        }
    }

    private func messageList(searchTerm: String) -> some View {
        List(chat.messages) { message in
            messageRow(message, searchTerm: searchTerm)
                .listRowInsets(EdgeInsets(top: 3, leading: 15, bottom: 3, trailing: 15))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private var canvas: Color {
        scheme == .dark ? Color(red: 0.075, green: 0.115, blue: 0.105)
                        : Color(red: 0.945, green: 0.944, blue: 0.917)
    }

    private var incoming: Color {
        scheme == .dark ? Color(red: 0.16, green: 0.20, blue: 0.19) : .white
    }

    private var outgoing: Color {
        scheme == .dark ? Color(red: 0.12, green: 0.28, blue: 0.24)
                        : Color(red: 0.83, green: 0.94, blue: 0.87)
    }

    private var selectedMatch: Int? { matches.indices.contains(matchIndex) ? matches[matchIndex] : nil }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search messages, senders, or files", text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit { goToMatch(1) }
            if !query.isEmpty {
                Text(matches.isEmpty ? "0 results" : "\(matchIndex + 1)/\(matches.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityLabel(matches.isEmpty ? "No results" : "Result \(matchIndex + 1) of \(matches.count)")
            }
            Button("Previous Match", systemImage: "chevron.up") { goToMatch(-1) }
                .disabled(matches.isEmpty)
            Button("Next Match", systemImage: "chevron.down") { goToMatch(1) }
                .disabled(matches.isEmpty)
            Button("Close Search", systemImage: "xmark") {
                isSearching = false
                query = ""
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .onAppear { searchFocused = true }
    }

    private func goToMatch(_ step: Int) {
        guard !matches.isEmpty else { return }
        matchIndex = (matchIndex + step + matches.count) % matches.count
        if let selectedMatch { jump = ScrollJump(messageID: selectedMatch, anchor: .center) }
    }

    private func messageRow(_ message: ChatMessage, searchTerm: String) -> some View {
        let previous = message.id > 0 ? chat.messages[message.id - 1] : nil
        let startsDay = previous?.timestamp.day != message.timestamp.day
        let sentByYou = message.sender != nil && message.sender == snapshot.ownSender
        let senderMatches = !searchTerm.isEmpty && message.sender?.localizedStandardContains(searchTerm) == true
        let showSender = senderMatches || (!sentByYou && (startsDay || previous?.isDeleted == true || previous?.sender != message.sender))
        return VStack(spacing: 6) {
            if startsDay {
                Text(message.timestamp.day.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(incoming.opacity(0.8), in: Capsule())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .accessibilityAddTraits(.isHeader)
            }
            if message.isDeleted || (message.isSystem && message.attachments.isEmpty) {
                VStack(spacing: 3) {
                    highlighted(message.text, matching: searchTerm, detectLinks: !message.isDeleted)
                        .font(.caption)
                        .multilineTextAlignment(.center)
                    if message.isDeleted {
                        Text(message.timestamp.time)
                            .font(.caption2.monospacedDigit())
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(box(selected: selectedMatch == message.id, color: incoming.opacity(0.6)))
                .frame(maxWidth: .infinity)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    if sentByYou || message.isSystem { Spacer(minLength: 35) }
                    VStack(alignment: .leading, spacing: 5) {
                        if showSender, let sender = message.sender {
                            highlighted(sender, matching: searchTerm)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(scheme == .dark ? Color.mint : Color.viewerAccent)
                        }
                        ForEach(message.attachments.indices, id: \.self) { index in
                            attachmentRow(message.attachments[index], searchTerm: searchTerm)
                        }
                        if !message.text.isEmpty {
                            highlighted(message.text, matching: searchTerm, detectLinks: true)
                                .lineSpacing(2)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(minWidth: 55, alignment: .leading)
                    .padding(.bottom, 14)
                    .overlay(alignment: .bottomTrailing) {
                        Text(message.timestamp.time)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(box(selected: selectedMatch == message.id, color: sentByYou ? outgoing : incoming))
                    .frame(maxWidth: 490, alignment: sentByYou ? .trailing : .leading)
                    if !sentByYou || message.isSystem { Spacer(minLength: 35) }
                }
            }
        }
    }

    private func highlighted(_ text: String, matching term: String, detectLinks: Bool = false) -> Text {
        let firstMatch = term.isEmpty ? nil : text.localizedStandardRange(of: term)
        guard detectLinks || firstMatch != nil else { return Text(verbatim: text) }
        var styled = AttributedString(text)
        if detectLinks {
            for match in Self.linkDetector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let url = match.url,
                      let sourceRange = Range(match.range, in: text),
                      let range = Range(sourceRange, in: styled) else { continue }
                styled[range].link = url
                styled[range].swiftUI.underlineStyle = .single
            }
        }
        var nextMatch = firstMatch
        while let match = nextMatch, !match.isEmpty {
            if let range = Range(match, in: styled) {
                styled[range].swiftUI.backgroundColor = .yellow
                styled[range].swiftUI.foregroundColor = .black
            }
            nextMatch = text[match.upperBound...].localizedStandardRange(of: term)
        }
        return Text(styled)
    }

    private func box(selected: Bool, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 13)
            .fill(color)
            .strokeBorder(selected ? Color.viewerAccent : Color.primary.opacity(0.06), lineWidth: selected ? 2 : 1)
    }

    @ViewBuilder private func attachmentRow(_ attachment: Attachment, searchTerm: String) -> some View {
        switch attachment {
        case .available(let file):
            let download = AttachmentDownloadButton(file: file, snapshot: snapshot, store: store, downloads: preview.downloads)
            if MediaKind(file) == .image {
                VStack(alignment: .leading, spacing: 4) {
                    Button { openAttachment(file) } label: {
                        Thumbnail(file: file, loader: loader)
                            .frame(width: 190, height: 128)
                            .clipShape(.rect(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open \(file.name)")
                    .help(file.name)
                    .overlay(alignment: .topTrailing) { download }

                    if !searchTerm.isEmpty && file.name.localizedStandardContains(searchTerm) {
                        highlighted(file.name, matching: searchTerm)
                            .font(.caption)
                            .lineLimit(2)
                    }
                }
            } else {
                FileAttachmentCard(file: file, title: highlighted(file.name, matching: searchTerm), download: download) {
                    openAttachment(file)
                }
            }
        case .missing(let name):
            fileLabel(Text("Missing · \(highlighted(name, matching: searchTerm))"), icon: "exclamationmark.circle")
                .foregroundStyle(.secondary)
        case .ambiguous(let name):
            fileLabel(Text("Multiple matches · \(highlighted(name, matching: searchTerm))"), icon: "questionmark.circle")
                .foregroundStyle(.secondary)
        case .omitted:
            fileLabel(highlighted(attachment.name, matching: searchTerm), icon: "paperclip")
                .foregroundStyle(.secondary)
        }
    }

    private func openAttachment(_ file: ArchivedFile) {
        preview.open(file, in: chat.files, snapshot: snapshot, store: store, loader: loader, onError: onError)
    }

    private func fileLabel(_ name: Text, icon: String) -> some View {
        Label { name } icon: { Image(systemName: icon) }
            .font(.callout)
            .lineLimit(2)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.65), in: .rect(cornerRadius: 7))
    }
}
