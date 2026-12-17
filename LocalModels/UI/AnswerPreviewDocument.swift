import Foundation

enum AnswerPreviewStyle: Hashable, Sendable {
    case heading(Int)
    case code
    case displayMath
}

enum AnswerPreviewStyleAttribute: AttributedStringKey {
    typealias Value = AnswerPreviewStyle
    static let name = "kontur.answer-preview-style"
}

enum AnswerPreviewQuoteDepthAttribute: AttributedStringKey {
    typealias Value = Int
    static let name = "kontur.answer-preview-quote-depth"
}

enum AnswerPreviewDocument {
    static func text(from markdown: String) -> AttributedString {
        let blocks = ChatMarkdownCache().blocks(for: markdown)
        let document = join(blocks, quoteDepth: 0)
        return document.characters.isEmpty ? AttributedString(markdown) : document
    }

    private static func join(_ blocks: [ChatMarkdownBlock], quoteDepth: Int) -> AttributedString {
        var document = AttributedString()
        for block in blocks {
            let fragment: AttributedString
            if case .quote(let children) = block.content {
                fragment = join(children, quoteDepth: quoteDepth + 1)
            } else {
                var content = text(for: block)
                if quoteDepth > 0 {
                    content[AnswerPreviewQuoteDepthAttribute.self] = quoteDepth
                }
                fragment = content
            }
            guard !fragment.characters.isEmpty else { continue }
            if !document.characters.isEmpty { document.append(AttributedString("\n\n")) }
            document.append(fragment)
        }
        return document
    }

    private static func text(for block: ChatMarkdownBlock) -> AttributedString {
        switch block.content {
        case .paragraph(let text):
            return block.unclosedMathLaTeX.map { AttributedString($0) } ?? text
        case .heading(let level, var text):
            text[AnswerPreviewStyleAttribute.self] = .heading(level)
            return text
        case .list(let items):
            var list = AttributedString()
            for item in items {
                if !list.characters.isEmpty { list.append(AttributedString("\n")) }
                let indent = String(repeating: "  ", count: min(item.depth, 4))
                let marker = item.task.map { $0 ? "☑" : "☐" } ?? item.marker
                list.append(AttributedString("\(indent)\(marker) "))
                list.append(item.text)
            }
            return list
        case .code(_, let source, _):
            var code = AttributedString(source)
            code[AnswerPreviewStyleAttribute.self] = .code
            return code
        case .math(let fallback):
            guard let latex = block.mathLaTeX else { return AttributedString(fallback) }
            var formula = AttributedString(fallback.isEmpty ? latex : fallback)
            formula[AnswerPreviewStyleAttribute.self] = .displayMath
            formula[ChatInlineMathAttribute.self] = ChatInlineMath(latex: latex, source: latex, ordinal: block.id)
            return formula
        case .table(let header, _, let rows):
            var table = tableRow(header, isHeader: true)
            for row in rows {
                table.append(AttributedString("\n"))
                table.append(tableRow(row.cells, isHeader: false))
            }
            return table
        case .quote, .rule:
            return AttributedString()
        }
    }

    private static func tableRow(_ cells: [AttributedString], isHeader: Bool) -> AttributedString {
        var row = AttributedString()
        let intent = AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self
        for (index, cell) in cells.enumerated() {
            if index > 0 { row.append(AttributedString("\t")) }
            if isHeader {
                var header = cell
                for run in cell.runs {
                    header[run.range][intent] = (run[intent] ?? []).union(.stronglyEmphasized)
                }
                row.append(header)
            } else {
                row.append(cell)
            }
        }
        return row
    }
}
