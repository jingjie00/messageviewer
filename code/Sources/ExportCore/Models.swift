import Foundation

public enum DateOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    case dayFirst, monthFirst, yearFirst

    public var id: Self { self }

    public var label: String {
        switch self {
        case .dayFirst: "Day / Month / Year"
        case .monthFirst: "Month / Day / Year"
        case .yearFirst: "Year / Month / Day"
        }
    }
}

public struct LocalDay: Equatable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public var label: String {
        String(format: "%02d/%02d/%04d", day, month, year)
    }
}

public struct LocalTimestamp: Sendable {
    public let day: LocalDay
    public let time: String
}

public struct ArchivedFile: Identifiable, Hashable, Sendable {
    public let id: Int
    public let path: String
    public let size: UInt64

    public var name: String { String(path.split(separator: "/").last ?? Substring(path)) }
}

public enum Attachment: Sendable {
    case available(ArchivedFile)
    case missing(String)
    case ambiguous(String)
    case omitted

    public var name: String {
        switch self {
        case .available(let file): file.name
        case .missing(let name), .ambiguous(let name): name
        case .omitted: "Media omitted"
        }
    }
}

public struct ChatMessage: Identifiable, Sendable {
    public let id: Int
    public let timestamp: LocalTimestamp
    public let sender: String?
    public let text: String
    public let attachments: [Attachment]
    public let isDeleted: Bool

    public var isSystem: Bool { sender == nil }
}

public struct Conversation: Sendable {
    public let messages: [ChatMessage]
    public let files: [ArchivedFile]
    public let unlinkedFiles: [ArchivedFile]
    let participants: TranscriptParticipants

    public var senders: [String] { participants.senders }

    public func matchIDs(for query: String) throws -> [ChatMessage.ID] {
        var matches: [ChatMessage.ID] = []
        for message in messages {
            try Task.checkCancellation()
            if message.text.localizedStandardContains(query)
                || message.sender?.localizedStandardContains(query) == true
                || message.attachments.contains(where: { $0.name.localizedStandardContains(query) }) {
                matches.append(message.id)
            }
        }
        return matches
    }
}

struct TranscriptParticipants: Sendable {
    let senders: [String]
    let isGroup: Bool

    init(senders: Set<String>, containsGroupNotice: Bool) {
        self.senders = senders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        isGroup = containsGroupNotice || senders.count > 2
    }
}

public struct TranscriptCandidate: Identifiable, Sendable {
    public let path: String
    let participantsByDateOrder: [DateOrder: TranscriptParticipants]

    public var id: String { path }
    public var dateOrders: [DateOrder] { DateOrder.allCases.filter { participantsByDateOrder[$0] != nil } }

    public func senders(for order: DateOrder) -> [String] { participantsByDateOrder[order]?.senders ?? [] }
}

public struct Snapshot: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let title: String
    public let importedAt: Date
    public let transcriptPath: String
    public let dateOrder: DateOrder
    public private(set) var ownSender: String?
    private(set) var otherSender: String?
    let version: Int

    public var displayTitle: String { otherSender ?? title }

    public mutating func chooseOwnSender(_ name: String?, in conversation: Conversation) {
        chooseOwnSender(name, participants: conversation.participants)
    }

    mutating func chooseOwnSender(_ name: String?, participants: TranscriptParticipants) {
        guard let name, participants.senders.contains(name) else {
            ownSender = nil
            otherSender = nil
            return
        }
        ownSender = name
        otherSender = !participants.isGroup && participants.senders.count == 2
            ? participants.senders.first { $0 != name }
            : nil
    }
}

public struct ImportDraft: Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let transcripts: [TranscriptCandidate]
}

public enum ViewerError: LocalizedError {
    case invalidArchive, unsafeArchive, noTranscript, invalidTranscript, transcriptTooLarge, attachmentUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidArchive: "The ZIP couldn’t be read. It may be damaged or password-protected."
        case .unsafeArchive: "This ZIP contains an unsafe path or file link."
        case .noTranscript: "No recognizable WhatsApp transcript was found in the ZIP."
        case .invalidTranscript: "The selected transcript couldn’t be read with these date settings."
        case .transcriptTooLarge: "The transcript exceeds the 32 MB text limit."
        case .attachmentUnavailable: "This attachment couldn’t be opened from the ZIP."
        }
    }
}
