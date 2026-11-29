import Foundation

enum TranscriptParser {
    private static let bracketed = try! NSRegularExpression(
        pattern: #"^\[(\d{1,4})[/.\-](\d{1,2})[/.\-](\d{1,4}),?\s+(\d{1,2}:\d{2}(?::\d{2})?(?:\s*[AP]\.?M\.?)?)\s*\][ \t]*(.*)$"#,
        options: [.caseInsensitive]
    )
    private static let dashed = try! NSRegularExpression(
        pattern: #"^(\d{1,4})[/.\-](\d{1,2})[/.\-](\d{1,4}),?\s+(\d{1,2}:\d{2}(?::\d{2})?(?:\s*[AP]\.?M\.?)?)\s+[–-]\s+(.*)$"#,
        options: [.caseInsensitive]
    )
    private static let senderPattern = try! NSRegularExpression(pattern: #"^(.+?):[ \t\u00A0\u202F](.*)$"#)
    private static let inlineAttachment = try! NSRegularExpression(
        pattern: #"<attached:\s*([^>\r\n]+)>|<\s*media omitted\s*>"#, options: [.caseInsensitive]
    )
    private static let androidAttachment = try! NSRegularExpression(
        pattern: #"^(.+?)\s+\(file attached\)$"#, options: [.caseInsensitive]
    )
    private static let whatsappFilename = try! NSRegularExpression(
        pattern: #"^(?:IMG|VID|AUD|PTT|STK|DOC)[-_]\d[^/\s]*\.[a-z\d]{1,10}$"#, options: [.caseInsensitive]
    )
    private static let directions = CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{FEFF}")
    private static let markerPadding = directions.union(.whitespaces)
    private static let deletedMarkers: Set<String> = [
        "<message is deleted>", "<this message was deleted>",
        "this message was deleted", "you deleted this message"
    ]
    private static let systemEvents = try! NSRegularExpression(
        pattern: #"^(?:messages and calls are end-to-end encrypted\b|you (?:created|joined|left) (?:this |the )?group\b|you (?:added|removed|blocked|unblocked)\b|(?:your )?security code (?:with|for)\b|you changed (?:the |this group’s |this group's )|.+ (?:was added|was removed|left the group|joined using (?:this|the) group.s invite link|created (?:this |the )?group|changed the (?:group )?(?:subject|description|photo|icon)|added you|removed you)(?:[.!]|\s|$))"#,
        options: [.caseInsensitive]
    )
    private static let groupEvents = try! NSRegularExpression(
        pattern: #"\b(?:created (?:this |the )?group|(?:joined|left) (?:this |the )?group|group[’']?s? (?:invite link|description|settings|subject|photo|icon)|(?:was|were) (?:added|removed)|(?:added|removed) you|you (?:added|removed))\b"#,
        options: [.caseInsensitive]
    )

    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        return String(data: data, encoding: .utf8)
    }

    static func inspect(_ text: String) throws -> [DateOrder: TranscriptParticipants] {
        typealias Summary = (count: Int, senders: Set<String>, containsGroupNotice: Bool)
        var summaries: [DateOrder: Summary] = [:]
        var differsByOrder = false
        for line in lines(in: text) {
            try Task.checkCancellation()
            guard let header = header(in: line) else { continue }
            let (sender, body) = splitSender(header.body)
            let groupNotice = sender == nil && matches(groupEvents, body)
            for order in DateOrder.allCases where header.day(order: order) != nil {
                summaries[order, default: (0, [], false)].count += 1
                if let sender { summaries[order]?.senders.insert(sender) }
                if groupNotice { summaries[order]?.containsGroupNotice = true }
            }
            differsByOrder = differsByOrder || header.day(order: .dayFirst) != header.day(order: .monthFirst)
        }
        guard let best = summaries.values.map(\.count).max() else { return [:] }
        var candidates = summaries.filter { $0.value.count == best }
        if !differsByOrder, candidates.count == 2, candidates[.dayFirst] != nil, candidates[.monthFirst] != nil {
            candidates.removeValue(forKey: .monthFirst)
        }
        return candidates.mapValues {
            TranscriptParticipants(senders: $0.senders, containsGroupNotice: $0.containsGroupNotice)
        }
    }

    static func parse(_ text: String, dateOrder: DateOrder, files: [ArchivedFile]) throws -> Conversation {
        let byPath = Dictionary(grouping: files, by: \.path)
        let byName = Dictionary(grouping: files, by: \.name)
        var messages: [ChatMessage] = []
        var senders: Set<String> = []
        var containsGroupNotice = false
        var linkedFiles: Set<Int> = []
        var orderedFiles: [ArchivedFile] = []
        var pending: (timestamp: LocalTimestamp, sender: String?, text: [String])?
        var preamble: [String] = []

        func resolve(_ rawName: String) -> Attachment {
            let path = rawName.trimmingCharacters(in: markerPadding)
            let name = path.split(separator: "/").last.map(String.init) ?? path
            for candidates in [byPath[path], byName[name]] {
                if let candidates {
                    if candidates.count == 1, let file = candidates.first {
                        if linkedFiles.insert(file.id).inserted { orderedFiles.append(file) }
                        return .available(file)
                    }
                    return .ambiguous(name)
                }
            }
            return .missing(name)
        }

        func appendBody(_ lines: ArraySlice<String>, timestamp: LocalTimestamp, sender: String?) throws {
            var attachments: [Attachment] = []
            var body: [String] = []
            for line in lines {
                try Task.checkCancellation()
                let trimmed = line.trimmingCharacters(in: markerPadding)
                if let candidate = captures(androidAttachment, trimmed)?.first {
                    attachments.append(resolve(candidate))
                    continue
                }
                if matches(whatsappFilename, trimmed), byName[trimmed] != nil {
                    attachments.append(resolve(trimmed))
                    continue
                }
                let stringRange = NSRange(line.startIndex..<line.endIndex, in: line)
                let markers = inlineAttachment.matches(in: line, range: stringRange)
                guard !markers.isEmpty else {
                    body.append(line)
                    continue
                }
                let remaining = NSMutableString(string: line)
                for marker in markers {
                    if let range = Range(marker.range(at: 1), in: line) {
                        attachments.append(resolve(String(line[range])))
                    } else {
                        attachments.append(.omitted)
                    }
                }
                for marker in markers.reversed() { remaining.deleteCharacters(in: marker.range) }
                let caption = String(remaining).trimmingCharacters(in: markerPadding)
                if !caption.isEmpty { body.append(caption) }
            }
            messages.append(ChatMessage(
                id: messages.count, timestamp: timestamp, sender: sender,
                text: body.joined(separator: "\n"), attachments: attachments, isDeleted: false
            ))
        }

        func append(_ record: (timestamp: LocalTimestamp, sender: String?, text: [String])) throws {
            var start = record.text.startIndex
            for index in record.text.indices {
                try Task.checkCancellation()
                let marker = record.text[index].trimmingCharacters(in: markerPadding)
                guard deletedMarkers.contains(marker.lowercased()) else { continue }
                let preceding = record.text[start..<index]
                if preceding.contains(where: { !$0.trimmingCharacters(in: markerPadding).isEmpty }) {
                    try appendBody(preceding, timestamp: record.timestamp, sender: record.sender)
                }
                messages.append(ChatMessage(
                    id: messages.count, timestamp: record.timestamp, sender: record.sender,
                    text: marker, attachments: [], isDeleted: true
                ))
                start = index + 1
            }
            let remaining = record.text[start...]
            if start == record.text.startIndex || remaining.contains(where: { !$0.trimmingCharacters(in: markerPadding).isEmpty }) {
                try appendBody(remaining, timestamp: record.timestamp, sender: record.sender)
            }
        }

        for line in lines(in: text) {
            try Task.checkCancellation()
            if let header = header(in: line), let day = header.day(order: dateOrder) {
                if let previous = pending { try append(previous) }
                let timestamp = LocalTimestamp(day: day, time: header.time.label)
                if !preamble.isEmpty {
                    try append((timestamp, nil, preamble))
                    preamble.removeAll()
                }
                let (sender, body) = splitSender(header.body)
                if let sender { senders.insert(sender) }
                else if matches(groupEvents, body) { containsGroupNotice = true }
                pending = (timestamp, sender, [body])
            } else if pending != nil {
                pending?.text.append(String(line))
            } else if !line.trimmingCharacters(in: markerPadding).isEmpty {
                preamble.append(String(line))
            }
        }
        guard let pending else { throw ViewerError.invalidTranscript }
        try append(pending)
        let unlinkedFiles = files.filter { !linkedFiles.contains($0.id) }
        return Conversation(messages: messages, files: orderedFiles + unlinkedFiles,
                            unlinkedFiles: unlinkedFiles,
                            participants: TranscriptParticipants(senders: senders, containsGroupNotice: containsGroupNotice))
    }

    private struct Header {
        let first: String
        let second: String
        let third: String
        let time: ClockTime
        let body: String

        func day(order: DateOrder) -> LocalDay? {
            guard let a = Int(first), let b = Int(second), let c = Int(third) else { return nil }
            let (day, month, year): (Int, Int, Int)
            switch order {
            case .dayFirst, .monthFirst:
                guard first.count <= 2, third.count == 2 || third.count == 4 else { return nil }
                day = order == .dayFirst ? a : b
                month = order == .dayFirst ? b : a
                year = third.count == 2 ? 2000 + c : c
            case .yearFirst:
                guard first.count == 4, third.count <= 2 else { return nil }
                (day, month, year) = (c, b, a)
            }
            let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
            let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            guard year > 0, (1...12).contains(month), (1...days[month - 1]).contains(day) else { return nil }
            return LocalDay(year: year, month: month, day: day)
        }
    }

    private struct ClockTime {
        let hour: Int
        let minute: Int
        let second: Int?

        var label: String {
            if let second { return String(format: "%02d:%02d:%02d", hour, minute, second) }
            return String(format: "%02d:%02d", hour, minute)
        }
    }

    private static func lines(in text: String) -> ArraySlice<Substring> {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        return lines.last == "" ? lines.dropLast() : lines[...]
    }

    private static func header(in line: Substring) -> Header? {
        let cleaned = String(line.drop(while: { $0.unicodeScalars.allSatisfy(directions.contains) }))
        guard let first = cleaned.first, first == "[" || first.isASCII && first.isNumber,
              let match = captures(first == "[" ? bracketed : dashed, cleaned),
              let time = parseTime(match[3]) else { return nil }
        return Header(first: match[0], second: match[1], third: match[2], time: time, body: match[4])
    }

    private static func parseTime(_ time: String) -> ClockTime? {
        let numbers = time.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count == 2 || numbers.count == 3,
              (0...59).contains(numbers[1]),
              numbers.count == 2 || (0...59).contains(numbers[2]) else { return nil }
        let meridiem = time.last?.isLetter == true || time.hasSuffix(".")
        guard (meridiem ? 1...12 : 0...23).contains(numbers[0]) else { return nil }
        let isPM = time.contains("P") || time.contains("p")
        let hour = meridiem ? numbers[0] % 12 + (isPM ? 12 : 0) : numbers[0]
        return ClockTime(hour: hour, minute: numbers[1], second: numbers.count == 3 ? numbers[2] : nil)
    }

    private static func splitSender(_ body: String) -> (String?, String) {
        let clean = String(body.drop(while: { $0.unicodeScalars.allSatisfy(directions.contains) }))
        guard !matches(systemEvents, clean), let captures = captures(senderPattern, clean) else {
            return (nil, clean)
        }
        let label = captures[0].trimmingCharacters(in: markerPadding)
        let message = String(captures[1].drop(while: { $0.unicodeScalars.allSatisfy(directions.contains) }))
        guard !label.isEmpty, !matches(systemEvents, message) else { return (nil, clean) }
        return (label, message)
    }

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil
    }

    private static func captures(_ pattern: NSRegularExpression, _ text: String) -> [String]? {
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) else {
            return nil
        }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
}
