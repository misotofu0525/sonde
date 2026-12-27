import Foundation

/// A prompt the user sent that the agent has not echoed on its own screen yet.
struct OutgoingMessage: Identifiable, Equatable, Sendable {
    enum Phase: Sendable { case sending, delivered }

    let id: UUID
    let text: String
    var phase: Phase = .sending
    var deliveredAt: Date?
    /// Blocks that were already there when it was sent, so an older identical prompt is never taken for its echo.
    fileprivate var knownBlockIDs: Set<Int>
    fileprivate var knownMatches: Int
}

/// Keeps sent prompts on screen until the agent shows them itself. Nothing else hides them: neither a timer nor
/// a screen that merely contains the same words.
struct OutgoingQueue: Sendable {
    private(set) var messages: [OutgoingMessage] = []

    /// Some CLIs never echo a prompt in a recognizable form. Once such an agent rests, its answer is on screen.
    static let unmatchedLifetime: TimeInterval = 30

    var isEmpty: Bool { messages.isEmpty }

    mutating func append(_ text: String, over blocks: [ReaderBlock]) -> UUID {
        let id = UUID()
        messages.append(OutgoingMessage(
            id: id, text: text,
            knownBlockIDs: Set(blocks.map(\.id)),
            knownMatches: blocks.count { Self.isPrompt($0, of: text) }
        ))
        return id
    }

    mutating func markDelivered(_ id: UUID, at now: Date = Date()) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].phase = .delivered
        messages[index].deliveredAt = now
    }

    mutating func remove(_ id: UUID) {
        messages.removeAll { $0.id == id }
    }

    /// Drops every message the agent now shows and returns the blocks that took their place.
    mutating func settle(with blocks: [ReaderBlock], isWorking: Bool, now: Date = Date()) -> Set<Int> {
        guard !messages.isEmpty else { return [] }
        var echoes = Set<Int>()
        var remaining: [OutgoingMessage] = []
        for message in messages {
            if let echo = Self.echo(of: message, in: blocks, excluding: echoes) {
                echoes.insert(echo)
            } else if !isWorking, let delivered = message.deliveredAt, now.timeIntervalSince(delivered) > Self.unmatchedLifetime {
                continue
            } else {
                remaining.append(message)
            }
        }
        // The echo of an earlier message must not count as the echo of a later one with the same words.
        if !echoes.isEmpty {
            for index in remaining.indices {
                remaining[index].knownBlockIDs.formUnion(echoes)
                remaining[index].knownMatches += blocks.count {
                    echoes.contains($0.id) && Self.isPrompt($0, of: remaining[index].text)
                }
            }
        }
        messages = remaining
        return echoes
    }

    private static func echo(of message: OutgoingMessage, in blocks: [ReaderBlock], excluding used: Set<Int>) -> Int? {
        let isNew = { (block: ReaderBlock) in !message.knownBlockIDs.contains(block.id) && !used.contains(block.id) }
        let prompts = blocks.filter { isPrompt($0, of: message.text) }
        if let match = prompts.first(where: isNew) { return match.id }
        // Native sessions number their blocks by position, so an ID can be reused.
        let free = prompts.filter { !used.contains($0.id) }
        if free.count > message.knownMatches { return free.last?.id }
        return blocks.first { block in
            guard isNew(block) else { return false }
            switch block {
            case .userPrompt(_, let shown):
                return shown.hasPrefix("[Pasted text") || shown.hasPrefix("[Image")
            case .paragraph(_, let shown):
                let probe = probe(message.text)
                return probe.count >= 2 && squeezed(shown).hasPrefix(probe)
            default:
                return false
            }
        }?.id
    }

    private static func isPrompt(_ block: ReaderBlock, of text: String) -> Bool {
        guard case .userPrompt(_, let shown) = block else { return false }
        let probe = probe(text)
        return !probe.isEmpty && squeezed(shown).contains(probe)
    }

    /// Terminals wrap and re-space prompts, so only the visible characters are compared.
    private static func probe(_ text: String) -> String { String(squeezed(text).prefix(48)) }
    private static func squeezed(_ text: String) -> String { text.filter { !$0.isWhitespace } }
}

/// How fast finished output flows onto the screen. Terminals deliver whole messages at once; shown as they arrive they
/// would pop in as one block.
enum ReaderRevealPace {
    /// A long answer must not keep the reader waiting, however much text it has.
    static let longestBacklog: TimeInterval = 3.2

    static func duration(characters: Int) -> TimeInterval {
        min(1.5, max(0.32, 0.22 + Double(characters) * 0.011))
    }

    static func characters(in block: ReaderBlock) -> Int {
        switch block {
        case .paragraph(_, let text), .bulletItem(_, _, _, let text): text.count
        default: 0
        }
    }

    /// Time until the next block may follow. Text overlaps a little so the flow never stops between paragraphs.
    static func interval(for block: ReaderBlock) -> TimeInterval {
        switch block {
        case .paragraph(_, let text), .bulletItem(_, _, _, let text):
            duration(characters: text.count) * 0.72
        case .divider:
            0.06
        default:
            0.24
        }
    }

    /// Intervals for everything still waiting, compressed to fit `longestBacklog`.
    static func scale(for backlog: [ReaderBlock]) -> Double {
        let total = backlog.reduce(0) { $0 + interval(for: $1) }
        return total > longestBacklog ? longestBacklog / total : 1
    }
}
