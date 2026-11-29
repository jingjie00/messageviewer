import AVFoundation
import Darwin
@testable import ExportCore
import Foundation
import ImageIO
import XCTest
import ZIPFoundation

final class ImportTests: XCTestCase {
    private var root: URL!
    private var store: SnapshotStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = SnapshotStore(library: root.appendingPathComponent("Library"), previews: root.appendingPathComponent("Previews"))
        _ = try store.start()
    }

    func testAttachmentsFollowChatOrderWithUnlinkedFilesLast() throws {
        let source = try zip([
            ("_chat.txt", Data("""
            [14/3/24, 10:01] Alex: <attached: second.png>
            [14/3/24, 10:02] Bea: Caption
            <attached: first.png>
            [14/3/24, 10:03] Alex: <attached: second.png>
            """.utf8)),
            ("first.png", Data([1])),
            ("unlinked.png", Data([2])),
            ("second.png", Data([3]))
        ])
        let (_, conversation) = try open(source)
        XCTAssertEqual(conversation.files.map(\.name), ["second.png", "first.png", "unlinked.png"])
        XCTAssertEqual(conversation.unlinkedFiles.map(\.name), ["unlinked.png"])
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testGroupExportAndAttachmentMatching() throws {
        let source = try zip([
            ("Group/_chat.txt", Data("""
            \u{200e}[14/3/24, 10:02:00\u{202f}PM] Alex: first line
            second line
            \u{200e}<attached: pictures/photo.jpg>
            [14/3/24, 10:03:00 PM] Bea: <attached: photo.jpg>
            [14/3/24, 10:04:00 PM] Casey: <attached: absent.png>
            [14/3/24, 10:05:00 PM] Alex: <Media omitted>
            [14/3/24, 10:06:00 PM] Bea left the group
            """.utf8)),
            ("pictures/photo.jpg", Data([1, 2, 3])),
            ("duplicates/photo.jpg", Data([4, 5])),
            ("a note.pdf", Data([6]))
        ])
        let (snapshot, conversation) = try open(source)
        XCTAssertEqual(conversation.senders, ["Alex", "Bea", "Casey"])
        XCTAssertEqual(conversation.messages.count, 5)
        XCTAssertEqual(conversation.messages[0].text, "first line\nsecond line")
        XCTAssertEqual(conversation.messages[0].timestamp.time, "22:02:00")
        XCTAssertTrue(conversation.messages[4].isSystem)
        XCTAssertEqual(conversation.unlinkedFiles.map(\.path), ["duplicates/photo.jpg", "a note.pdf"])
        guard case .available(let photo) = try XCTUnwrap(conversation.messages[0].attachments.first),
              case .ambiguous("photo.jpg") = try XCTUnwrap(conversation.messages[1].attachments.first),
              case .missing("absent.png") = try XCTUnwrap(conversation.messages[2].attachments.first),
              case .omitted = try XCTUnwrap(conversation.messages[3].attachments.first) else {
            return XCTFail("Expected separate available, ambiguous, missing and omitted media states")
        }
        XCTAssertEqual(try conversation.matchIDs(for: "photo.jpg"), [0, 1])
        XCTAssertEqual(try conversation.matchIDs(for: "second line"), [0])
        XCTAssertEqual(try conversation.matchIDs(for: "casey"), [2])
        let preview = try store.extract(photo, from: snapshot)
        XCTAssertEqual(try Data(contentsOf: preview.url), Data([1, 2, 3]))
        preview.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: preview.url.path))
    }

    func testDatesAnd24HourClockFormatting() throws {
        let source = try zip([("_chat.txt", Data("""
        [9/3/24, 12:05 AM] Alex: Midnight
        [9/3/24, 12:06 p.m.] Bea: Noon
        [9/3/24, 1:07 pm] Alex: Afternoon
        [9/3/24, 9:08] Bea: Single-digit hour
        [14/3/24, 23:09:10] Alex: Late night
        """.utf8))])
        let (_, conversation) = try open(source)
        XCTAssertEqual(conversation.messages.map(\.timestamp.time), ["00:05", "12:06", "13:07", "09:08", "23:09:10"])
        XCTAssertEqual(conversation.messages.first?.timestamp.day.label, "09/03/2024")
    }

    func testSaveAttachmentKeepsExistingFileAndRemovesStaging() throws {
        let bytes = Data([1, 2, 3, 4])
        let source = try zip([
            ("_chat.txt", Data("[14/3/24, 10:00] Alex: <attached: Guide.zip>".utf8)),
            ("Guide.zip", bytes)
        ])
        let (snapshot, conversation) = try open(source)
        let attachment = try XCTUnwrap(conversation.files.first)
        let destination = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let existing = destination.appendingPathComponent("Guide.zip")
        let existingBytes = Data([99])
        try existingBytes.write(to: existing)

        let first = try store.saveAttachment(attachment, from: snapshot, to: destination)
        let second = try store.saveAttachment(attachment, from: snapshot, to: destination)

        XCTAssertEqual(first.lastPathComponent, "Guide (2).zip")
        XCTAssertEqual(second.lastPathComponent, "Guide (3).zip")
        XCTAssertEqual(try Data(contentsOf: existing), existingBytes)
        XCTAssertEqual(try Data(contentsOf: first), bytes)
        XCTAssertEqual(try Data(contentsOf: second), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted(),
                       ["Guide (2).zip", "Guide (3).zip", "Guide.zip"])
    }

    func testDeletedMarkersKeepTheirOwnRows() throws {
        let source = try zip([("_chat.txt", Data("""
        [14/3/24, 10:02] Alex: Before the marker
        \u{200e}<message is deleted>\u{200f}
        After the marker
        [14/3/24, 10:03] Bea: <message is deleted>
        [14/3/24, 10:04] Alex: A literal mention of <message is deleted> stays here.
        14/3/24, 10:05 - Bea: This message was deleted
        """.utf8))])
        let (_, conversation) = try open(source)

        XCTAssertEqual(conversation.messages.map(\.id), Array(0..<6))
        XCTAssertEqual(conversation.messages.map(\.text), [
            "Before the marker", "<message is deleted>", "After the marker", "<message is deleted>",
            "A literal mention of <message is deleted> stays here.", "This message was deleted"
        ])
        XCTAssertEqual(conversation.messages.filter(\.isDeleted).map(\.id), [1, 3, 5])
        XCTAssertEqual(conversation.messages[1].timestamp.time, "10:02")
        XCTAssertEqual(conversation.senders, ["Alex", "Bea"])
    }

    func testAndroidAndDateChoice() throws {
        let source = try zip([
            ("WhatsApp Chat with Group.txt", Data("""
            3/12/2024, 19:22 - Messages and calls are end-to-end encrypted.
            3/12/2024, 19:25 - Alex: VID-20240312-WA0000.mp4 (file attached)
            3/12/2024, 19:30 - Bea: A text-only message.
            """.utf8)),
            ("media/VID-20240312-WA0000.mp4", Data([1]))
        ])
        let draft = try store.stage(source)
        let transcript = try XCTUnwrap(draft.transcripts.first)
        XCTAssertEqual(transcript.dateOrders, [.dayFirst, .monthFirst])
        let snapshot = try store.finish(draft, transcriptPath: transcript.path, dateOrder: .monthFirst)
        let chat = try store.conversation(snapshot)
        XCTAssertEqual(chat.messages.count, 3)
        XCTAssertEqual(chat.messages[0].timestamp.day.month, 3)
        XCTAssertEqual(chat.messages[0].timestamp.day.day, 12)
        XCTAssertEqual(chat.messages[1].timestamp.time, "19:25")
        XCTAssertTrue(chat.messages[0].isSystem)
        guard case .available(let clip) = try XCTUnwrap(chat.messages[1].attachments.first) else {
            return XCTFail("Expected a unique filename match in a nested media folder")
        }
        XCTAssertEqual(clip.path, "media/VID-20240312-WA0000.mp4")
        XCTAssertTrue(chat.messages[2].attachments.isEmpty)
    }

    func testTranscriptChoicesAndTextOnlyExport() throws {
        let source = try zip([
            ("another.txt", Data("2024-03-14, 07:00 - Bea: Earlier transcript".utf8)),
            ("nested/_chat.txt", Data("[14/3/24, 11:00] Alex: Latest transcript".utf8)),
            ("documents/plain.txt", Data("An attached document".utf8))
        ])
        let draft = try store.stage(source)
        XCTAssertEqual(draft.transcripts.map(\.path), ["nested/_chat.txt", "another.txt"])
        XCTAssertEqual(draft.transcripts.last?.dateOrders, [.yearFirst])
        let snapshot = try store.finish(draft, transcriptPath: "another.txt", dateOrder: .yearFirst)
        let chat = try store.conversation(snapshot)
        XCTAssertEqual(chat.messages.first?.text, "Earlier transcript")
        XCTAssertEqual(chat.messages.first?.attachments.count, 0)
    }

    func testSnapshotsPersistIndependentlyWithOnlyZIPAndSettings() throws {
        let source = try zip([("_chat.txt", Data("[14/3/24, 11:00] Alex: Hello".utf8))])
        let (first, _) = try open(source)
        var (second, conversation) = try open(source)
        XCTAssertNotEqual(first.id, second.id)
        second.chooseOwnSender("Alex", in: conversation)
        try store.save(second)
        try FileManager.default.removeItem(at: source)
        try store.delete(first)
        let reopened = try XCTUnwrap(store.start().first)
        XCTAssertEqual(reopened, second)
        XCTAssertEqual(try store.conversation(reopened).messages.first?.text, "Hello")
        let folder = store.library.appendingPathComponent(reopened.id.uuidString)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), ["source.zip", "settings.json"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.previews.path))
    }

    func testChoosingSenderSetsAndPersistsDirectChatTitle() throws {
        let source = try zip([("_chat.txt", Data("""
        [14/3/24, 11:00] Alex: Hello
        [14/3/24, 11:01] Bea: Hi
        """.utf8))])
        let draft = try store.stage(source)
        let transcript = try XCTUnwrap(draft.transcripts.first)
        XCTAssertEqual(transcript.senders(for: .dayFirst), ["Alex", "Bea"])
        var snapshot = try store.finish(draft, transcriptPath: transcript.path, dateOrder: .dayFirst, ownSender: "Alex")
        XCTAssertEqual(snapshot.ownSender, "Alex")
        XCTAssertEqual(snapshot.displayTitle, "Bea")
        XCTAssertEqual(try store.start().first?.displayTitle, "Bea")

        let conversation = try store.conversation(snapshot)
        snapshot.chooseOwnSender("Bea", in: conversation)
        XCTAssertEqual(snapshot.displayTitle, "Alex")
        snapshot.chooseOwnSender(nil, in: conversation)
        XCTAssertNil(snapshot.ownSender)
        XCTAssertEqual(snapshot.displayTitle, draft.title)

        let manifest = store.library.appendingPathComponent(snapshot.id.uuidString).appendingPathComponent("settings.json")
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        legacy.removeValue(forKey: "otherSender")
        try JSONSerialization.data(withJSONObject: legacy).write(to: manifest)
        var reopened = try XCTUnwrap(store.start().first)
        XCTAssertEqual(reopened.ownSender, "Alex")
        reopened.chooseOwnSender(reopened.ownSender, in: try store.conversation(reopened))
        XCTAssertEqual(reopened.displayTitle, "Bea")
    }

    func testGroupTitleWithOnlyTwoActiveSenders() throws {
        let source = try zip([("_chat.txt", Data("""
        [14/3/24, 11:00] Alex: ‎You created this group
        [14/3/24, 11:01] Alex: Hello
        [14/3/24, 11:02] Bea: Hi
        """.utf8))])
        let draft = try store.stage(source)
        let transcript = try XCTUnwrap(draft.transcripts.first)
        var snapshot = try store.finish(draft, transcriptPath: transcript.path, dateOrder: .dayFirst, ownSender: "Alex")
        XCTAssertEqual(snapshot.displayTitle, draft.title)
        let conversation = try store.conversation(snapshot)
        XCTAssertEqual(conversation.senders, ["Alex", "Bea"])
        snapshot.chooseOwnSender("Bea", in: conversation)
        XCTAssertEqual(snapshot.displayTitle, draft.title)
        XCTAssertEqual(snapshot.ownSender, "Bea")
    }

    func testUnsafeAndInvalidZIPsLeaveNoPublishedImport() throws {
        let unsafe = try zip([
            ("../outside.txt", Data([0])),
            ("_chat.txt", Data("[14/3/24, 11:00] Alex: Hello".utf8))
        ])
        XCTAssertThrowsError(try store.stage(unsafe)) { XCTAssertTrue($0 as? ViewerError == .unsafeArchive) }
        let invalid = root.appendingPathComponent("invalid.zip")
        try Data([0, 1, 2]).write(to: invalid)
        XCTAssertThrowsError(try store.stage(invalid))
        XCTAssertTrue(try store.start().isEmpty)
    }

    func testCancellingDuringCopyRemovesStaging() async throws {
        let source = try zip([("large.bin", Data(repeating: 1, count: 3 * 1024 * 1024))])
        let store = try XCTUnwrap(store)
        let task = Task.detached {
            try store.stage(source) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        let staging = store.library.appendingPathComponent(".staging")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        XCTAssertTrue(try store.start().isEmpty)
    }

    func testLocalSample() async throws {
        guard let path = ProcessInfo.processInfo.environment["EXPORT_VIEWER_SAMPLE"] else {
            throw XCTSkip("Set EXPORT_VIEWER_SAMPLE to opt in")
        }
        let source = URL(fileURLWithPath: path)
        let started = ContinuousClock.now
        let (snapshot, chat) = try open(source)
        let elapsed = started.duration(to: .now)
        XCTAssertEqual(chat.messages.count, 7_783)
        let linkedFiles = chat.messages.flatMap(\.attachments).compactMap { attachment -> ArchivedFile? in
            if case .available(let file) = attachment { return file }
            return nil
        }
        XCTAssertEqual(chat.messages.flatMap(\.attachments).count, 382)
        XCTAssertEqual(linkedFiles.count, 382)
        XCTAssertTrue(chat.unlinkedFiles.isEmpty)
        for ext in ["jpg", "mp4", "pdf", "webp"] {
            let entry = try XCTUnwrap(linkedFiles.first { $0.name.lowercased().hasSuffix(".\(ext)") })
            let preview = try store.extract(entry, from: snapshot)
            defer { preview.remove() }
            XCTAssertEqual(try preview.url.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int(entry.size))
            switch ext {
            case "jpg", "webp":
                let image = try XCTUnwrap(CGImageSourceCreateWithURL(preview.url as CFURL, nil))
                XCTAssertGreaterThan(CGImageSourceGetCount(image), 0)
            case "mp4":
                let playable = try await AVURLAsset(url: preview.url).load(.isPlayable)
                XCTAssertTrue(playable)
            case "pdf":
                let document = try XCTUnwrap(CGPDFDocument(preview.url as CFURL))
                XCTAssertGreaterThan(document.numberOfPages, 0)
            default: break
            }
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print("Sample copy, validation, and parse: \(elapsed); test process peak RSS: \(usage.ru_maxrss) bytes")
    }

    private func zip(_ files: [(String, Data)]) throws -> URL {
        let url = root.appendingPathComponent(UUID().uuidString + ".zip")
        let archive = try Archive(url: url, accessMode: .create)
        for (name, data) in files {
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count)) { offset, count in
                data.subdata(in: Int(offset)..<Int(offset) + count)
            }
        }
        return url
    }

    private func open(_ url: URL) throws -> (Snapshot, Conversation) {
        let draft = try store.stage(url)
        let transcript = try XCTUnwrap(draft.transcripts.first)
        let order = try XCTUnwrap(transcript.dateOrders.first)
        let snapshot = try store.finish(draft, transcriptPath: transcript.path, dateOrder: order)
        return (snapshot, try store.conversation(snapshot))
    }
}
