import Foundation

enum LlamaDelta: Equatable, Sendable {
    case reasoning(String)
    case answer(String)
    case contextLimit
}

enum LlamaOutputFormat: Equatable {
    case plain
    case think
    case gemma4

    fileprivate var markers: [String] {
        switch self {
        case .plain: []
        case .think: ["<think>", "</think>"]
        case .gemma4: ["<|channel>", "<channel|>", "<|think|>"]
        }
    }

    func includesControlToken(_ text: String) -> Bool {
        markers.contains { text.hasPrefix($0) }
    }

    var thinkingEnd: String? {
        switch self {
        case .plain: nil
        case .think: "</think>"
        case .gemma4: "<channel|>"
        }
    }
}

struct LlamaOutput {
    private let markers: [String]
    private(set) var isReasoning: Bool
    private var buffer = ""
    private var needsChannelName = false
    private var skipLineBreak = false
    private var codeTicks: Int?
    private var trailingTicks = 0
    private var escaped = false

    init(format: LlamaOutputFormat, startsInReasoning: Bool = false) {
        self.markers = format.markers
        self.isReasoning = startsInReasoning
    }

    mutating func append(_ text: String) -> [LlamaDelta] {
        guard !text.isEmpty else { return [] }
        guard !markers.isEmpty else { return [.answer(text)] }
        buffer += text
        return consume(ending: false)
    }

    mutating func finish() -> [LlamaDelta] {
        consume(ending: true)
    }

    private mutating func consume(ending: Bool) -> [LlamaDelta] {
        var deltas: [LlamaDelta] = []
        while !buffer.isEmpty {
            if needsChannelName {
                if buffer.hasPrefix("thought") {
                    buffer.removeFirst("thought".count)
                    isReasoning = true
                    skipLineBreak = true
                } else if buffer.hasPrefix("final") {
                    buffer.removeFirst("final".count)
                    isReasoning = false
                    skipLineBreak = true
                } else if "thought".hasPrefix(buffer) || "final".hasPrefix(buffer) {
                    if ending { buffer.removeAll() }
                    break
                }
                needsChannelName = false
                continue
            }

            if skipLineBreak {
                if buffer == "\r", !ending { break }
                if buffer.first?.isNewline == true { buffer.removeFirst() }
                skipLineBreak = false
            }

            if let match = earliestMarker() {
                if match.range.lowerBound > buffer.startIndex {
                    deltas.append(delta(String(buffer[..<match.range.lowerBound])))
                }
                buffer.removeSubrange(..<match.range.upperBound)
                endTickRun()
                if !isReasoning, (codeTicks != nil || escaped),
                   (match.marker == "<think>" || match.marker == "</think>") {
                    deltas.append(delta(match.marker))
                    continue
                }
                switch match.marker {
                case "<think>":
                    isReasoning = true
                    skipLineBreak = true
                case "</think>", "<channel|>":
                    isReasoning = false
                case "<|channel>":
                    needsChannelName = true
                default:
                    break
                }
                continue
            }

            let suffixLength = partialMarkerLength()
            let significantText = String(buffer.dropLast(suffixLength))
            if !significantText.isEmpty { deltas.append(delta(significantText)) }
            buffer = String(buffer.suffix(suffixLength))
            if ending, !buffer.isEmpty {
                endTickRun()
                if suffixLength < 4 || codeTicks != nil || escaped { deltas.append(delta(buffer)) }
                buffer.removeAll()
            }
            break
        }
        return deltas
    }

    private mutating func delta(_ text: String) -> LlamaDelta {
        guard !isReasoning else { return .reasoning(text) }
        for character in text {
            if character == "`", !escaped {
                trailingTicks += 1
                continue
            }
            endTickRun()
            escaped = character == "\\" && !escaped
        }
        return .answer(text)
    }

    private mutating func endTickRun() {
        guard trailingTicks > 0 else { return }
        if codeTicks == trailingTicks {
            codeTicks = nil
        } else if codeTicks == nil {
            codeTicks = trailingTicks
        }
        trailingTicks = 0
    }

    private func earliestMarker() -> (marker: String, range: Range<String.Index>)? {
        markers.compactMap { marker in
            buffer.range(of: marker, options: .literal).map { (marker: marker, range: $0) }
        }.min { $0.range.lowerBound < $1.range.lowerBound }
    }

    private func partialMarkerLength() -> Int {
        let longestMarker = markers.map(\.count).max() ?? 0
        for count in (1..<longestMarker).reversed() {
            let suffix = buffer.suffix(count)
            if suffix.count == count && markers.contains(where: { $0.hasPrefix(suffix) }) {
                return count
            }
        }
        return 0
    }
}
