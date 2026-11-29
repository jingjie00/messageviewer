import Darwin
import Foundation
import ZIPFoundation

public struct ExtractedFile: Sendable {
    public let url: URL
    fileprivate let directory: URL

    public func remove() { try? FileManager.default.removeItem(at: directory) }
}

public struct SnapshotStore: Sendable {
    public let library: URL
    public let previews: URL
    private var manager: FileManager { .default }
    private static let transcriptLimit = 32 * 1024 * 1024

    public init(library: URL, previews: URL) {
        self.library = library
        self.previews = previews
    }

    public static var device: Self {
        let manager = FileManager.default
        return Self(
            library: manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ExportViewer/Library", isDirectory: true),
            previews: manager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ExportViewer/Previews", isDirectory: true)
        )
    }

    public func start() throws -> [Snapshot] {
        try manager.createDirectory(at: library, withIntermediateDirectories: true)
        #if os(iOS)
        var url = library
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try url.setResourceValues(resources)
        #endif
        removeIfPresent(library.appendingPathComponent(".staging", isDirectory: true))
        removeIfPresent(previews)
        return try manager.contentsOfDirectory(at: library, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .compactMap { directory in
                guard let id = UUID(uuidString: directory.lastPathComponent),
                      let data = try? Data(contentsOf: manifest(in: directory)),
                      let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
                      snapshot.id == id, snapshot.version == 1 else { return nil }
                return snapshot
            }
            .sorted { $0.importedAt > $1.importedAt }
    }

    public func stage(_ source: URL, progress: @Sendable (Double) -> Void = { _ in }) throws -> ImportDraft {
        try Task.checkCancellation()
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let id = UUID()
        let directory = staging(id)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let archiveURL = archive(in: directory)
            try copy(source, to: archiveURL, progress: progress)
            let archive = try openArchive(archiveURL)
            let entries = try indexedEntries(in: archive)
            let textEntries = entries.filter { $0.file.path.lowercased().hasSuffix(".txt") }
            let pathCounts = Dictionary(grouping: textEntries, by: { $0.file.path })
            var candidates: [TranscriptCandidate] = []
            var preferredError: Error?
            for item in textEntries where pathCounts[item.file.path]?.count == 1 {
                try Task.checkCancellation()
                do {
                    guard let text = TranscriptParser.decode(try transcriptBytes(item.entry, from: archive)) else { continue }
                    let participants = try TranscriptParser.inspect(text)
                    if !participants.isEmpty {
                        candidates.append(TranscriptCandidate(path: item.file.path, participantsByDateOrder: participants))
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if item.file.name.lowercased() == "_chat.txt" { preferredError = error }
                }
            }
            guard !candidates.isEmpty else { throw preferredError ?? ViewerError.noTranscript }
            candidates.sort {
                let lhs = $0.path.split(separator: "/").last?.lowercased() == "_chat.txt"
                let rhs = $1.path.split(separator: "/").last?.lowercased() == "_chat.txt"
                if lhs != rhs { return lhs }
                return $0.path.localizedStandardCompare($1.path) == .orderedAscending
            }
            let name = source.deletingPathExtension().lastPathComponent
            let prefix = "WhatsApp Chat - "
            let cleaned = name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
            try Task.checkCancellation()
            return ImportDraft(id: id, title: cleaned.isEmpty ? "WhatsApp Chat" : cleaned, transcripts: candidates)
        } catch {
            removeIfPresent(directory)
            throw error
        }
    }

    public func finish(_ draft: ImportDraft, transcriptPath: String, dateOrder: DateOrder,
                       ownSender: String? = nil) throws -> Snapshot {
        try Task.checkCancellation()
        guard let transcript = draft.transcripts.first(where: { $0.path == transcriptPath }),
              let participants = transcript.participantsByDateOrder[dateOrder] else {
            throw ViewerError.invalidTranscript
        }
        var snapshot = Snapshot(id: draft.id, title: draft.title, importedAt: Date(),
                                transcriptPath: transcriptPath, dateOrder: dateOrder, version: 1)
        snapshot.chooseOwnSender(ownSender, participants: participants)
        let staged = staging(draft.id)
        try JSONEncoder().encode(snapshot).write(to: manifest(in: staged), options: .atomic)
        try manager.moveItem(at: staged, to: imported(snapshot.id))
        return snapshot
    }

    public func discard(_ draft: ImportDraft) { removeIfPresent(staging(draft.id)) }

    public func conversation(_ snapshot: Snapshot) throws -> Conversation {
        let archive = try openArchive(archive(in: imported(snapshot.id)))
        let entries = try indexedEntries(in: archive)
        let transcripts = entries.filter { $0.file.path == snapshot.transcriptPath }
        guard transcripts.count == 1, let entry = transcripts.first?.entry,
              let text = TranscriptParser.decode(try transcriptBytes(entry, from: archive)) else {
            throw ViewerError.invalidTranscript
        }
        let files = entries.map(\.file).filter { $0.path != snapshot.transcriptPath }
        return try TranscriptParser.parse(text, dateOrder: snapshot.dateOrder, files: files)
    }

    public func save(_ snapshot: Snapshot) throws {
        let target = manifest(in: imported(snapshot.id))
        try JSONEncoder().encode(snapshot).write(to: target, options: .atomic)
    }

    public func delete(_ snapshot: Snapshot) throws {
        try manager.removeItem(at: imported(snapshot.id))
        removeIfPresent(previews.appendingPathComponent(snapshot.id.uuidString, isDirectory: true))
    }

    public func extract(_ file: ArchivedFile, from snapshot: Snapshot) throws -> ExtractedFile {
        let directory = previews.appendingPathComponent(snapshot.id.uuidString, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        return try extract(file, from: snapshot, in: directory)
    }

    public func saveAttachment(_ file: ArchivedFile, from snapshot: Snapshot, to directory: URL) throws -> URL {
        let staging = directory.appendingPathComponent(".MessageViewer-\(UUID().uuidString)", isDirectory: true)
        let extracted = try extract(file, from: snapshot, in: staging)
        defer { extracted.remove() }

        let name = file.name as NSString
        let base = name.deletingPathExtension
        let ext = name.pathExtension.isEmpty ? "" : ".\(name.pathExtension)"
        var destination = directory.appendingPathComponent(file.name)
        var suffix = 2
        while true {
            try Task.checkCancellation()
            let code = extracted.url.withUnsafeFileSystemRepresentation { source in
                destination.withUnsafeFileSystemRepresentation { target -> Int32 in
                    guard let source, let target else { return EINVAL }
                    return renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                }
            }
            if code == 0 { return destination }
            guard code == EEXIST else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
            }
            destination = directory.appendingPathComponent("\(base) (\(suffix))\(ext)")
            suffix += 1
        }
    }

    private func extract(_ file: ArchivedFile, from snapshot: Snapshot, in directory: URL) throws -> ExtractedFile {
        try Task.checkCancellation()
        let archive = try openArchive(archive(in: imported(snapshot.id)))
        guard let entry = archive.enumerated().first(where: { $0.offset == file.id })?.element,
              entry.path == file.path, entry.type == .file, entry.uncompressedSize == file.size,
              Self.isSafe(entry.path) else { throw ViewerError.attachmentUnavailable }
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent(file.name)
            guard manager.createFile(atPath: destination.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            try stream(entry, from: archive) { try output.write(contentsOf: $0) }
            return ExtractedFile(url: destination, directory: directory)
        } catch {
            removeIfPresent(directory)
            throw error
        }
    }

    private func copy(_ source: URL, to destination: URL, progress: @Sendable (Double) -> Void) throws {
        let total = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard manager.createFile(atPath: destination.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var copied = 0
        var lastProgress = 0.0
        while true {
            try Task.checkCancellation()
            guard let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty else { break }
            try output.write(contentsOf: data)
            copied += data.count
            let fraction = total > 0 ? min(1, Double(copied) / Double(total)) : 0
            if fraction - lastProgress >= 0.02 {
                progress(fraction)
                lastProgress = fraction
            }
        }
        progress(1)
    }

    private func openArchive(_ url: URL) throws -> Archive {
        do { return try Archive(url: url, accessMode: .read) }
        catch { throw ViewerError.invalidArchive }
    }

    private func indexedEntries(in archive: Archive) throws -> [(file: ArchivedFile, entry: Entry)] {
        var files: [(ArchivedFile, Entry)] = []
        for (index, entry) in archive.enumerated() {
            try Task.checkCancellation()
            guard entry.type != .symlink, Self.isSafe(entry.path) else { throw ViewerError.unsafeArchive }
            guard entry.type == .file, !entry.path.hasPrefix("__MACOSX/"),
                  let name = entry.path.split(separator: "/").last,
                  name != ".DS_Store" else { continue }
            files.append((ArchivedFile(id: index, path: entry.path, size: entry.uncompressedSize), entry))
        }
        return files
    }

    private static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\u{0000}") else { return false }
        let parts = path.split(separator: "/")
        guard let head = parts.first, !head.contains(":") else { return false }
        return parts.allSatisfy { $0 != "." && $0 != ".." }
    }

    private func transcriptBytes(_ entry: Entry, from archive: Archive) throws -> Data {
        guard entry.uncompressedSize <= Self.transcriptLimit else { throw ViewerError.transcriptTooLarge }
        var data = Data()
        data.reserveCapacity(Int(entry.uncompressedSize))
        try stream(entry, from: archive) { data.append($0) }
        return data
    }

    private func stream(_ entry: Entry, from archive: Archive, consume: (Data) throws -> Void) throws {
        var bytes: UInt64 = 0
        let checksum = try archive.extract(entry) { data in
            try Task.checkCancellation()
            guard UInt64(data.count) <= entry.uncompressedSize - bytes else { throw ViewerError.invalidArchive }
            bytes += UInt64(data.count)
            try consume(data)
        }
        guard bytes == entry.uncompressedSize, checksum == entry.checksum else { throw ViewerError.invalidArchive }
    }

    private func removeIfPresent(_ url: URL) { try? manager.removeItem(at: url) }
    private func imported(_ id: UUID) -> URL { library.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func staging(_ id: UUID) -> URL {
        library.appendingPathComponent(".staging", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }
    private func archive(in directory: URL) -> URL { directory.appendingPathComponent("source.zip") }
    private func manifest(in directory: URL) -> URL { directory.appendingPathComponent("settings.json") }
}
