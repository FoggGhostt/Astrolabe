import Foundation

struct ChatMarkdownBlock: Identifiable {
    enum Content {
        case paragraph(AttributedString)
        case heading(level: Int, text: AttributedString)
        case list([ListItem])
        case quote([ChatMarkdownBlock])
        case code(language: String?, source: String, isClosed: Bool)
        case math(String)
        case rule
        case table(header: [AttributedString], alignments: [ColumnAlignment], rows: [TableRow])
    }

    struct ListItem: Identifiable {
        let id: Int
        let marker: String
        let depth: Int
        let task: Bool?
        let text: AttributedString
    }

    struct TableRow: Identifiable {
        let id: Int
        let cells: [AttributedString]
    }

    enum ColumnAlignment {
        case leading, center, trailing
    }

    let id: Int
    let content: Content
}

final class ChatMarkdownCache {
    private var source = ""
    private var blocks: [ChatMarkdownBlock] = []
    private var inlineText: [String: AttributedString] = [:]

    func blocks(for text: String) -> [ChatMarkdownBlock] {
        guard source != text else { return blocks }
        var parser = ChatMarkdownParser(previousInlineText: inlineText)
        blocks = parser.parse(text)
        inlineText = parser.inlineText
        source = text
        return blocks
    }
}

private struct ChatMarkdownParser {
    private struct Line {
        let id: Int
        let text: String
    }

    private struct Fence {
        let marker: Character
        let count: Int
        let info: Substring

        init?(_ line: String) {
            let fragment = line.drop(while: { $0 == " " })
            guard line.count - fragment.count <= 3,
                  let marker = fragment.first, marker == "`" || marker == "~" else { return nil }
            let count = fragment.prefix(while: { $0 == marker }).count
            guard count >= 3 else { return nil }
            self.marker = marker
            self.count = count
            self.info = fragment.dropFirst(count)
        }

        func isClosed(by line: String) -> Bool {
            guard let closing = Fence(line) else { return false }
            return closing.marker == marker && closing.count >= count && closing.info.allSatisfy(\.isWhitespace)
        }
    }

    private struct MathFence {
        let body: Substring
        let closing: String

        init?(_ line: String) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("$$") {
                closing = "$$"
            } else if trimmed.hasPrefix("\\[") {
                closing = "\\]"
            } else {
                return nil
            }
            body = trimmed.dropFirst(2)
        }
    }

    private struct ListMarker {
        let label: String
        let indent: Int
        let text: String
        let task: Bool?

        init?(_ line: String) {
            let whitespace = line.prefix(while: { $0 == " " || $0 == "\t" })
            let fragment = line.dropFirst(whitespace.count)
            guard let first = fragment.first else { return nil }
            let markerLength: Int
            if "+-*".contains(first) {
                label = "•"
                markerLength = 1
            } else {
                let digits = fragment.prefix(while: { $0.isASCII && $0.isNumber })
                guard (1...9).contains(digits.count), let delimiter = fragment.dropFirst(digits.count).first,
                      ".)".contains(delimiter) else { return nil }
                markerLength = digits.count + 1
                label = String(digits) + "."
            }
            let remainder = fragment.dropFirst(markerLength)
            guard remainder.first?.isWhitespace == true else { return nil }

            indent = whitespace.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let body = remainder.drop(while: \.isWhitespace)
            let checkbox = body.prefix(3).lowercased()
            if (checkbox == "[ ]" || checkbox == "[x]"),
               body.count == 3 || body.dropFirst(3).first?.isWhitespace == true {
                task = checkbox == "[x]"
                text = String(body.dropFirst(3).drop(while: \.isWhitespace))
            } else {
                task = nil
                text = String(body)
            }
        }
    }

    let previousInlineText: [String: AttributedString]
    private(set) var inlineText: [String: AttributedString] = [:]

    mutating func parse(_ text: String) -> [ChatMarkdownBlock] {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .enumerated().map { Line(id: $0.offset, text: String($0.element)) }
        return parseBlocks(lines, quoteDepth: 0)
    }

    private mutating func parseBlocks(_ lines: [Line], quoteDepth: Int) -> [ChatMarkdownBlock] {
        var index = 0
        var blocks: [ChatMarkdownBlock] = []
        while index < lines.count {
            let line = lines[index]
            let text = line.text
            if text.allSatisfy(\.isWhitespace) {
                index += 1
                continue
            }

            let content: ChatMarkdownBlock.Content
            if let fence = Fence(text) {
                content = readCode(fence, from: lines, index: &index)
            } else if let math = MathFence(text) {
                content = readMath(math, from: lines, index: &index)
            } else if let heading = Self.heading(text) {
                content = .heading(level: heading.level, text: inline(heading.text))
                index += 1
            } else if Self.isRule(text) {
                content = .rule
                index += 1
            } else if quoteDepth < 5, Self.quoteBody(text) != nil {
                let quote = readQuote(from: lines, index: &index)
                content = .quote(parseBlocks(quote, quoteDepth: quoteDepth + 1))
            } else if ListMarker(text) != nil {
                content = .list(readList(from: lines, index: &index))
            } else if let table = readTable(from: lines, index: &index) {
                content = table
            } else {
                content = readParagraph(from: lines, index: &index)
            }
            blocks.append(ChatMarkdownBlock(id: line.id, content: content))
        }
        return blocks
    }

    private mutating func inline(_ text: String) -> AttributedString {
        if let formatted = inlineText[text] ?? previousInlineText[text] {
            inlineText[text] = formatted
            return formatted
        }

        let math = Self.replaceInlineMath(in: text)
        var formatted = (try? AttributedString(
            markdown: math.source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(math.source)
        let unsupportedLinks = formatted.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let link = run[AttributeScopes.FoundationAttributes.LinkAttribute.self],
                  !["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") else { return nil }
            return run.range
        }
        for range in unsupportedLinks {
            formatted[range][AttributeScopes.FoundationAttributes.LinkAttribute.self] = nil
        }
        for expression in math.replacements {
            guard let range = formatted.range(of: expression.placeholder) else { continue }
            var formula = AttributedString(expression.formula)
            formula[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self] = .emphasized
            formatted.replaceSubrange(range, with: formula)
        }
        inlineText[text] = formatted
        return formatted
    }

    private func readCode(_ fence: Fence, from lines: [Line], index: inout Int) -> ChatMarkdownBlock.Content {
        let start = index + 1
        index = start
        while index < lines.count, !fence.isClosed(by: lines[index].text) {
            index += 1
        }
        let source = lines[start..<index].map(\.text).joined(separator: "\n")
        let isClosed = index < lines.count
        if isClosed { index += 1 }
        let language = fence.info.split(whereSeparator: \.isWhitespace).first.map { String($0.prefix(32)) }
        return .code(language: language, source: source, isClosed: isClosed)
    }

    private func readMath(_ fence: MathFence, from lines: [Line], index: inout Int) -> ChatMarkdownBlock.Content {
        var source = [String(fence.body)]
        index += 1
        while let last = source.last {
            let trimmed = last.trimmingCharacters(in: .whitespaces)
            if trimmed.hasSuffix(fence.closing) {
                source[source.count - 1] = String(trimmed.dropLast(fence.closing.count))
                break
            }
            guard index < lines.count else { break }
            source.append(lines[index].text)
            index += 1
        }
        let latex = source.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return .math(MarkdownMath.format(latex))
    }

    private func readQuote(from lines: [Line], index: inout Int) -> [Line] {
        var quote: [Line] = []
        while index < lines.count, let body = Self.quoteBody(lines[index].text) {
            quote.append(Line(id: lines[index].id, text: body))
            index += 1
        }
        return quote
    }

    private mutating func readList(from lines: [Line], index: inout Int) -> [ChatMarkdownBlock.ListItem] {
        var items: [ChatMarkdownBlock.ListItem] = []
        var indents: [Int] = []
        while index < lines.count, !Self.isRule(lines[index].text),
              let marker = ListMarker(lines[index].text) {
            let id = lines[index].id
            index += 1
            while let prior = indents.last, prior > marker.indent {
                indents.removeLast()
            }
            if indents.last != marker.indent { indents.append(marker.indent) }
            var parts = [marker.text]
            while index < lines.count {
                let next = lines[index].text
                let indentation = next.prefix(while: { $0 == " " || $0 == "\t" })
                    .reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                guard indentation > marker.indent, !Self.startsBlock(next) else { break }
                parts.append(next.trimmingCharacters(in: .whitespaces))
                index += 1
            }
            items.append(.init(
                id: id, marker: marker.label, depth: indents.count - 1, task: marker.task,
                text: inline(parts.joined(separator: "\n"))
            ))
        }
        return items
    }

    private mutating func readParagraph(from lines: [Line], index: inout Int) -> ChatMarkdownBlock.Content {
        let start = index
        index += 1
        while index < lines.count {
            let line = lines[index].text
            if let level = Self.setextLevel(line) {
                let text = lines[start..<index].map(\.text).joined(separator: "\n")
                index += 1
                return .heading(level: level, text: inline(text))
            }
            if Self.startsBlock(line) { break }
            if index + 1 < lines.count, Self.tableCells(line) != nil,
               Self.columnAlignments(lines[index + 1].text) != nil { break }
            index += 1
        }
        let text = lines[start..<index].map(\.text).joined(separator: "\n")
        return .paragraph(inline(text.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private mutating func readTable(from lines: [Line], index: inout Int) -> ChatMarkdownBlock.Content? {
        guard index + 1 < lines.count, let header = Self.tableCells(lines[index].text),
              let alignments = Self.columnAlignments(lines[index + 1].text),
              header.count == alignments.count else { return nil }
        index += 2
        var rows: [ChatMarkdownBlock.TableRow] = []
        while index < lines.count, !Self.startsBlock(lines[index].text),
              let cells = Self.tableCells(lines[index].text) {
            var values = Array(cells.prefix(header.count - 1))
            if cells.count >= header.count {
                values.append(cells.dropFirst(header.count - 1).joined(separator: " | "))
            }
            while values.count < header.count { values.append("") }
            rows.append(.init(id: lines[index].id, cells: values.map { inline($0) }))
            index += 1
        }
        return .table(header: header.map { inline($0) }, alignments: alignments, rows: rows)
    }

    private static func startsBlock(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace) || Fence(text) != nil || MathFence(text) != nil || heading(text) != nil
            || isRule(text) || quoteBody(text) != nil || ListMarker(text) != nil
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let marks = trimmed.prefix(while: { $0 == "#" })
        let body = trimmed.dropFirst(marks.count)
        guard (1...6).contains(marks.count), body.first?.isWhitespace == true else { return nil }
        let stripped = body.trimmingCharacters(in: .whitespaces)
        let tail = stripped.reversed().prefix(while: { $0 == "#" }).count
        let headline = stripped.dropLast(tail)
        let text = tail > 0 && headline.last?.isWhitespace == true
            ? headline.trimmingCharacters(in: .whitespaces) : stripped
        return (marks.count, text)
    }

    private static func setextLevel(_ line: String) -> Int? {
        let marks = line.trimmingCharacters(in: .whitespaces)
        guard let first = marks.first, first == "=" || first == "-", marks.count >= 3,
              marks.allSatisfy({ $0 == first }) else { return nil }
        return first == "=" ? 1 : 2
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard let first = marks.first, "-*_".contains(first), marks.count >= 3 else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func quoteBody(_ line: String) -> String? {
        let trimmed = line.drop(while: { $0 == " " })
        guard trimmed.first == ">" else { return nil }
        let body = trimmed.dropFirst()
        return String(body.first == " " ? body.dropFirst() : body)
    }

    private struct InlineMathReplacement {
        let placeholder: String
        let formula: String
    }

    private static func replaceInlineMath(in text: String) -> (source: String, replacements: [InlineMathReplacement]) {
        guard text.contains("$") || text.contains("\\(") || text.contains("\\[") else { return (text, []) }
        let characters = Array(text)
        var index = 0
        var source = ""
        var replacements: [InlineMathReplacement] = []
        var inlineCodeLength: Int?
        while index < characters.count {
            if characters[index] == "`" {
                let start = index
                while index < characters.count, characters[index] == "`" { index += 1 }
                let length = index - start
                if inlineCodeLength == nil { inlineCodeLength = length }
                else if inlineCodeLength == length { inlineCodeLength = nil }
                source.append(contentsOf: characters[start..<index])
                continue
            }
            if inlineCodeLength == nil, let match = inlineMathRange(in: characters, at: index) {
                let placeholder = "\u{E000}\(replacements.count)\u{E001}"
                let latex = String(characters[match.body])
                source.append(placeholder)
                replacements.append(.init(placeholder: placeholder, formula: MarkdownMath.format(latex)))
                index = match.end
                continue
            }
            if inlineCodeLength == nil, characters[index] == "\\", index + 1 < characters.count {
                source.append(contentsOf: characters[index...index + 1])
                index += 2
            } else {
                source.append(characters[index])
                index += 1
            }
        }
        return (source, replacements)
    }

    private static func inlineMathRange(in characters: [Character], at index: Int) -> (body: Range<Int>, end: Int)? {
        let next = index + 1
        guard next < characters.count else { return nil }
        let closing: [Character]
        if characters[index] == "\\", characters[next] == "(" || characters[next] == "[" {
            closing = ["\\", characters[next] == "(" ? ")" : "]"]
        } else if characters[index] == "$", !characters[next].isWhitespace {
            closing = characters[next] == "$" ? ["$", "$"] : ["$"]
        } else {
            return nil
        }

        let start = index + closing.count
        var cursor = start
        while cursor + closing.count <= characters.count, !characters[cursor].isNewline {
            let end = cursor + closing.count
            if characters[cursor..<end].elementsEqual(closing) {
                guard cursor > start else { return nil }
                if closing == ["$"], characters[cursor - 1].isWhitespace
                    || (end < characters.count && (characters[end].isNumber || characters[end] == "$")) {
                    return nil
                }
                return (start..<cursor, end)
            }
            cursor += characters[cursor] == "\\" ? 2 : 1
        }
        return nil
    }

    private static func columnAlignments(_ line: String) -> [ChatMarkdownBlock.ColumnAlignment]? {
        guard let cells = tableCells(line) else { return nil }
        var alignments: [ChatMarkdownBlock.ColumnAlignment] = []
        for cell in cells {
            let dashes = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard dashes.count >= 3, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            if cell.last == ":" {
                alignments.append(cell.first == ":" ? .center : .trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return alignments
    }

    private static func tableCells(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return nil }
        let characters = Array(trimmed)
        var cells: [String] = []
        var cell = ""
        var index = 0
        var inlineCodeLength: Int?
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count, "\\|`".contains(characters[index + 1]) {
                // Markdown tables allow a literal pipe inside a cell.
                if characters[index + 1] != "|" { cell.append(character) }
                cell.append(characters[index + 1])
                index += 2
                continue
            }
            if character == "`" {
                let start = index
                while index < characters.count, characters[index] == "`" { index += 1 }
                let length = index - start
                if inlineCodeLength == nil { inlineCodeLength = length }
                else if inlineCodeLength == length { inlineCodeLength = nil }
                cell.append(contentsOf: characters[start..<index])
                continue
            }
            if character == "|", inlineCodeLength == nil {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(character)
            }
            index += 1
        }
        guard !cells.isEmpty else { return nil }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        if trimmed.first == "|" { cells.removeFirst() }
        if trimmed.last == "|", cells.last == "" { cells.removeLast() }
        return cells.isEmpty ? nil : cells
    }
}
