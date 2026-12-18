import Foundation

enum LaTeXSourceEdits {
    enum Failure: LocalizedError {
        case invalidTarget
        case duplicateTarget
        case missingClosingFence
        case noEdits
        case malformedBlock(Int, expected: String)
        case emptySearch(Int)
        case missingSearch(Int)
        case ambiguousSearch(Int)
        case unchangedBlock(Int)
        case overlappingBlocks(Int, Int)
        case unchangedDocument

        var errorDescription: String? {
            switch self {
            case .invalidTarget:
                "FILE must contain one exact, nonempty filename."
            case .duplicateTarget:
                "Specify FILE only once, before the edit blocks."
            case .missingClosingFence:
                "The outer Markdown fence is not closed."
            case .noEdits:
                "Return at least one SEARCH/REPLACE edit block."
            case .malformedBlock(let block, let expected):
                "Edit block \(block) is malformed. Expected \(expected) on its own line."
            case .emptySearch(let block):
                "Edit block \(block) has empty SEARCH text. Copy a unique nonempty part of the current source."
            case .missingSearch(let block):
                "Edit block \(block) has no exact match in the current source. Copy the original text, including its whitespace."
            case .ambiguousSearch(let block):
                "Edit block \(block) matches more than once. Include more surrounding source to make the SEARCH unique."
            case .unchangedBlock(let block):
                "Edit block \(block) makes no change. Supply a different replacement."
            case .overlappingBlocks(let first, let second):
                "Edit blocks \(first) and \(second) overlap. Combine them into one edit or use separate ranges."
            case .unchangedDocument:
                "The edit blocks leave the document unchanged. Supply edits that collectively change the source."
            }
        }
    }

    private enum LineEnding: Equatable {
        case lf, crlf, cr

        var bytes: [UInt8] {
            switch self {
            case .lf: [0x0A]
            case .crlf: [0x0D, 0x0A]
            case .cr: [0x0D]
            }
        }
    }

    private struct Line {
        let content: [UInt8]
        let ending: LineEnding?

        var isBlank: Bool { content.allSatisfy { $0 == 0x20 || $0 == 0x09 } }
        var text: String { String(decoding: content, as: UTF8.self) }
        func matches(_ marker: String) -> Bool { content.elementsEqual(marker.utf8) }
        var isMarker: Bool { matches("<<<<<<< SEARCH") || matches("=======") || matches(">>>>>>> REPLACE") }
    }

    private struct Block {
        let search: ArraySlice<Line>
        let replacement: ArraySlice<Line>
    }

    private struct ParsedResponse {
        let target: String?
        let blocks: [Block]
    }

    private struct Edit {
        let block: Int
        let range: Range<Data.Index>
        let replacement: Data
    }

    static func target(in response: String) throws -> String? {
        try parse(response).target
    }

    static func apply(_ response: String, to source: String) throws -> String {
        let parsed = try parse(response)
        let originalBytes = Array(source.utf8)
        let original = Data(originalBytes)
        let newline = uniformLineEnding(in: originalBytes)
        var edits: [Edit] = []

        // Resolve every block against the same source. Applying an edit must
        // never change the meaning of a later SEARCH or partially update a file.
        for (index, block) in parsed.blocks.enumerated() {
            let number = index + 1
            let search = literal(block.search, newline: newline)
            let replacement = literal(block.replacement, newline: newline)
            guard !search.isEmpty else { throw Failure.emptySearch(number) }
            guard search != replacement else { throw Failure.unchangedBlock(number) }
            guard let match = original.range(of: search) else { throw Failure.missingSearch(number) }
            let nextStart = match.lowerBound + 1
            if nextStart < original.endIndex,
               original.range(of: search, in: nextStart..<original.endIndex) != nil {
                throw Failure.ambiguousSearch(number)
            }
            edits.append(Edit(block: number, range: match, replacement: replacement))
        }

        edits.sort { $0.range.lowerBound < $1.range.lowerBound }
        for (previous, next) in zip(edits, edits.dropFirst()) {
            guard previous.range.upperBound <= next.range.lowerBound else {
                throw Failure.overlappingBlocks(previous.block, next.block)
            }
        }
        var result = original
        for edit in edits.reversed() {
            result.replaceSubrange(edit.range, with: edit.replacement)
        }
        guard result != original else { throw Failure.unchangedDocument }
        // Byte matching avoids Swift String's canonical-equivalence comparisons.
        // The matches and replacements are themselves valid UTF-8 sequences.
        return String(decoding: result, as: UTF8.self)
    }

    private static func parse(_ response: String) throws -> ParsedResponse {
        let lines = splitLines(Array(response.utf8))
        var cursor = 0
        var end = lines.count
        var filename: String?

        func skipBlanks() {
            while cursor < end, lines[cursor].isBlank { cursor += 1 }
        }
        func readTarget() throws {
            guard cursor < end, lines[cursor].content.starts(with: "FILE:".utf8) else { return }
            guard filename == nil else { throw Failure.duplicateTarget }
            let header = lines[cursor].text
            guard header.hasPrefix("FILE: ") else { throw Failure.invalidTarget }
            let name = String(header.dropFirst("FILE: ".count))
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  name.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.invalidTarget }
            filename = name
            cursor += 1
            skipBlanks()
        }

        // Only permit formatting outside the actual block contents.
        while end > cursor, lines[end - 1].isBlank { end -= 1 }
        skipBlanks()
        try readTarget()
        if cursor < end {
            let opening = lines[cursor].text.trimmingCharacters(in: .whitespaces)
            if opening == "```" || opening == "```diff" {
                guard end > cursor + 1,
                      lines[end - 1].text.trimmingCharacters(in: .whitespaces) == "```" else {
                    throw Failure.missingClosingFence
                }
                cursor += 1
                end -= 1
                skipBlanks()
                try readTarget()
            }
        }

        var blocks: [Block] = []
        while cursor < end {
            skipBlanks()
            if cursor == end { break }
            let number = blocks.count + 1
            guard lines[cursor].matches("<<<<<<< SEARCH") else {
                throw Failure.malformedBlock(number, expected: "<<<<<<< SEARCH")
            }
            cursor += 1
            let searchStart = cursor
            while cursor < end, !lines[cursor].isMarker { cursor += 1 }
            guard cursor < end, lines[cursor].matches("=======") else {
                throw Failure.malformedBlock(number, expected: "=======")
            }
            let search = lines[searchStart..<cursor]
            cursor += 1
            let replacementStart = cursor
            while cursor < end, !lines[cursor].isMarker { cursor += 1 }
            guard cursor < end, lines[cursor].matches(">>>>>>> REPLACE") else {
                throw Failure.malformedBlock(number, expected: ">>>>>>> REPLACE")
            }
            blocks.append(Block(search: search, replacement: lines[replacementStart..<cursor]))
            cursor += 1
        }
        guard !blocks.isEmpty else { throw Failure.noEdits }
        return ParsedResponse(target: filename, blocks: blocks)
    }

    private static func literal(_ lines: ArraySlice<Line>, newline: LineEnding?) -> Data {
        var data = Data()
        for index in lines.indices {
            let line = lines[index]
            data.append(contentsOf: line.content)
            // The final newline before a delimiter belongs to the protocol. An
            // explicit extra empty line in the block retains a trailing newline.
            if index != lines.endIndex - 1, let ending = newline ?? line.ending {
                data.append(contentsOf: ending.bytes)
            }
        }
        return data
    }

    private static func splitLines(_ bytes: [UInt8]) -> [Line] {
        var lines: [Line] = []
        var start = 0
        var index = 0
        while index < bytes.count {
            if let ending = lineEnding(in: bytes, at: index) {
                lines.append(Line(content: Array(bytes[start..<index]), ending: ending))
                index += ending.bytes.count
                start = index
            } else {
                index += 1
            }
        }
        lines.append(Line(content: Array(bytes[start...]), ending: nil))
        return lines
    }

    private static func uniformLineEnding(in bytes: [UInt8]) -> LineEnding? {
        var style: LineEnding?
        var index = 0
        while index < bytes.count {
            if let ending = lineEnding(in: bytes, at: index) {
                // A mixed-ending file requires an exact multiline match as sent,
                // rather than normalizing any portion of the original source.
                if let style, style != ending { return nil }
                style = ending
                index += ending.bytes.count
            } else {
                index += 1
            }
        }
        return style
    }

    private static func lineEnding(in bytes: [UInt8], at index: Int) -> LineEnding? {
        if bytes[index] == 0x0A { return .lf }
        guard bytes[index] == 0x0D else { return nil }
        return index + 1 < bytes.count && bytes[index + 1] == 0x0A ? .crlf : .cr
    }
}
