import ExportCore
import Foundation
import Observation

func offMain<Result: Sendable>(_ operation: @escaping @Sendable () async throws -> Result) async throws -> Result {
    let work = Task.detached(priority: .userInitiated, operation: operation)
    return try await withTaskCancellationHandler {
        try await work.value
    } onCancel: {
        work.cancel()
    }
}

@MainActor
@Observable
final class ViewerModel {
    let store = SnapshotStore.device
    var snapshots: [Snapshot] = []
    var selectedID: Snapshot.ID?
    var loadedID: Snapshot.ID?
    var conversation: Conversation?
    var loadError: String?
    var error: String?
    var draft: ImportDraft?
    var deletion: Snapshot?
    var importProgress: Double?
    var isStarting = true
    @ObservationIgnored private var importTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    var selected: Snapshot? { snapshots.first { $0.id == selectedID } }
    var canImport: Bool { !isStarting && importProgress == nil && draft == nil }

    func start() async {
        guard !started else { return }
        started = true
        defer { isStarting = false }
        do {
            let store = store
            snapshots = try await offMain { try store.start() }
            #if os(macOS)
            selectedID = snapshots.first?.id
            #endif
        } catch {
            self.error = error.localizedDescription
        }
    }

    func loadSelection() {
        loadTask?.cancel()
        loadedID = nil
        conversation = nil
        loadError = nil
        guard let selected else { return }
        let store = store
        loadTask = Task {
            do {
                let chat = try await offMain { try store.conversation(selected) }
                try Task.checkCancellation()
                if let sender = selected.ownSender,
                   let index = snapshots.firstIndex(where: { $0.id == selected.id }) {
                    var updated = snapshots[index]
                    updated.chooseOwnSender(sender, in: chat)
                    if updated != snapshots[index] {
                        snapshots[index] = updated
                        try? store.save(updated)
                    }
                }
                conversation = chat
                loadedID = selected.id
            } catch {
                if !Task.isCancelled { loadError = error.localizedDescription }
            }
        }
    }

    func importZIP(_ url: URL) {
        guard canImport else { return }
        importProgress = 0
        let store = store
        importTask = Task {
            defer { importProgress = nil }
            do {
                let draft = try await offMain {
                    try store.stage(url) { [weak self] amount in
                        Task { @MainActor [weak self] in
                            if self?.importProgress != nil { self?.importProgress = amount }
                        }
                    }
                }
                if Task.isCancelled {
                    store.discard(draft)
                } else {
                    self.draft = draft
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancelImport() {
        importTask?.cancel()
        if let draft {
            store.discard(draft)
            self.draft = nil
        }
    }

    func saveImport(_ draft: ImportDraft, path: String, order: DateOrder, ownSender: String?) {
        self.draft = nil
        do {
            let snapshot = try store.finish(draft, transcriptPath: path, dateOrder: order, ownSender: ownSender)
            snapshots.insert(snapshot, at: 0)
            selectedID = snapshot.id
        } catch {
            store.discard(draft)
            self.error = error.localizedDescription
        }
    }

    func setOwnSender(_ name: String?, for snapshot: Snapshot) {
        guard loadedID == snapshot.id, let conversation,
              let index = snapshots.firstIndex(where: { $0.id == snapshot.id }) else { return }
        var updated = snapshots[index]
        updated.chooseOwnSender(name, in: conversation)
        do {
            try store.save(updated)
            snapshots[index] = updated
        } catch {
            self.error = error.localizedDescription
        }
    }

    func delete(_ snapshot: Snapshot) {
        deletion = nil
        do {
            try store.delete(snapshot)
            snapshots.removeAll { $0.id == snapshot.id }
            if selectedID == snapshot.id {
                selectedID = nil
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
