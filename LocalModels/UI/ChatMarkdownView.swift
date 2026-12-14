import SwiftUI
import UIKit

struct ChatMarkdownView: View {
    let text: String
    var showsCodeCopy = true
    var highlightedCode: [CodeSyntaxInput: AttributedString] = [:]
    @State private var cache = ChatMarkdownCache()

    var body: some View {
        MarkdownBlocksView(
            blocks: cache.blocks(for: text),
            showsCodeCopy: showsCodeCopy,
            highlightedCode: highlightedCode,
            interactive: true
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(nil, value: text)
    }

    static func prepareHighlights(for blocks: [ChatMarkdownBlock]) async -> [CodeSyntaxInput: AttributedString] {
        var highlights: [CodeSyntaxInput: AttributedString] = [:]
        for input in codeInputs(in: blocks) where highlights[input] == nil {
            if Task.isCancelled { break }
            highlights[input] = await CodeSyntaxHighlighter.shared.highlight(input)
        }
        return highlights
    }

    private static func codeInputs(in blocks: [ChatMarkdownBlock]) -> [CodeSyntaxInput] {
        blocks.flatMap { block -> [CodeSyntaxInput] in
            switch block.content {
            case .code(let language, let source, let isClosed):
                guard let input = CodeSyntaxInput(source: source, language: language, detectLanguage: isClosed) else {
                    return []
                }
                return [input]
            case .quote(let children):
                return codeInputs(in: children)
            default:
                return []
            }
        }
    }
}

struct ShortcutMarkdownView: View {
    let blocks: [ChatMarkdownBlock]
    let highlightedCode: [CodeSyntaxInput: AttributedString]

    var body: some View {
        MarkdownBlocksView(blocks: blocks, showsCodeCopy: false, highlightedCode: highlightedCode, interactive: false)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
    }
}

private struct MarkdownBlocksView: View {
    let blocks: [ChatMarkdownBlock]
    let showsCodeCopy: Bool
    let highlightedCode: [CodeSyntaxInput: AttributedString]
    let interactive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks) { block in
                content(of: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func content(of block: ChatMarkdownBlock) -> some View {
        switch block.content {
        case .paragraph(let text):
            MarkdownInlineText(text: text, selectable: interactive)
        case .heading(let level, let text):
            MarkdownInlineText(text: text, selectable: interactive)
                .font(headingFont(level))
                .accessibilityAddTraits(.isHeader)
        case .list(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { item in
                    listRow(item)
                }
            }
        case .quote(let quote):
            let contents = MarkdownBlocksView(
                blocks: quote, showsCodeCopy: showsCodeCopy, highlightedCode: highlightedCode, interactive: interactive
            )
            if interactive {
                contents
                    .padding(.leading, 14)
                    .padding(.trailing, 10)
                    .padding(.vertical, 8)
                    .background(alignment: .leading) {
                        UnevenRoundedRectangle(bottomTrailingRadius: 9, topTrailingRadius: 9)
                            .fill(KonturTheme.accent.opacity(0.06))
                    }
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(KonturTheme.accent.opacity(0.65))
                            .frame(width: 3)
                            .accessibilityHidden(true)
                    }
            } else {
                contents.padding(.leading, 14).foregroundStyle(.secondary)
            }
        case .code(let language, let source, let isClosed):
            let input = CodeSyntaxInput(source: source, language: language, detectLanguage: isClosed)
            let highlight = input.flatMap { highlightedCode[$0] }
            if interactive {
                MarkdownCodeView(
                    language: language, source: source, showsCopy: showsCodeCopy,
                    syntaxInput: input, initialHighlight: highlight
                )
            } else {
                ShortcutCodeBlock(language: language, text: highlight ?? AttributedString(source))
            }
        case .math(let formula):
            let text = Text(verbatim: formula).font(.system(.body, design: .serif))
            if interactive {
                ScrollView(.horizontal) {
                    text.textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(12)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .modifier(KonturPanel(cornerRadius: 12))
            } else {
                text.fixedSize(horizontal: false, vertical: true)
            }
        case .rule:
            if interactive {
                Rectangle().fill(KonturTheme.line).frame(height: 1).accessibilityHidden(true)
            } else {
                Divider().accessibilityHidden(true)
            }
        case .table(let header, let alignments, let rows):
            if interactive {
                MarkdownTableView(header: header, alignments: alignments, rows: rows)
            } else {
                ShortcutTableBlock(header: header, rows: rows)
            }
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.bold()
        case 2: .title3.bold()
        default: .headline
        }
    }

    private func listRow(_ item: ChatMarkdownBlock.ListItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Group {
                if let task = item.task {
                    Image(systemName: task ? "checkmark.square.fill" : "square")
                        .accessibilityLabel(task ? "Выполнено" : "Не выполнено")
                } else {
                    Text(item.marker)
                        .monospacedDigit()
                        .accessibilityHidden(item.marker == "•")
                }
            }
            .foregroundStyle(interactive ? KonturTheme.accent : Color.primary)
            .frame(minWidth: 15, alignment: .trailing)

            MarkdownInlineText(text: item.text, selectable: interactive)
        }
        .padding(.leading, CGFloat(min(item.depth, 4)) * 14)
    }
}

private struct MarkdownInlineText: View {
    let text: AttributedString
    var selectable = true

    @ViewBuilder
    var body: some View {
        let label = Text(text)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
        if selectable {
            label.textSelection(.enabled)
        } else {
            label
        }
    }
}

private struct ShortcutCodeBlock: View {
    let language: String?
    let text: AttributedString

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(language ?? "Код")
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(KonturTheme.muted)
            Text(text)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(KonturTheme.text)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(KonturTheme.background)
    }
}

private struct ShortcutTableBlock: View {
    let header: [AttributedString]
    let rows: [ChatMarkdownBlock.TableRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if rows.isEmpty {
                ForEach(header.indices, id: \.self) { column in
                    MarkdownInlineText(text: header[column], selectable: false).font(.headline)
                }
            }
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(row.cells.indices, id: \.self) { column in
                        if header.indices.contains(column), !header[column].characters.isEmpty {
                            let text = header[column] + AttributedString(": ") + row.cells[column]
                            MarkdownInlineText(text: text, selectable: false)
                        } else {
                            MarkdownInlineText(text: row.cells[column], selectable: false)
                        }
                    }
                }
            }
        }
    }
}

private struct MarkdownCodeView: View {
    let language: String?
    let source: String
    let showsCopy: Bool
    let syntaxInput: CodeSyntaxInput?
    let initialHighlight: AttributedString?
    @State private var copyCount = 0
    @State private var lastHighlight: (input: CodeSyntaxInput, text: AttributedString)?

    private var codeText: AttributedString {
        if let initialHighlight { return initialHighlight }
        guard let syntaxInput, let lastHighlight,
              lastHighlight.input.language == syntaxInput.language,
              source.utf8.starts(with: lastHighlight.input.source.utf8) else {
            return AttributedString(source)
        }
        let suffix = source.utf8.dropFirst(lastHighlight.input.source.utf8.count)
        if suffix.isEmpty { return lastHighlight.text }
        return lastHighlight.text + AttributedString(String(decoding: suffix, as: UTF8.self))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .accessibilityHidden(true)
                Text(language ?? "Код")
                    .lineLimit(1)
                Spacer(minLength: 0)
                if showsCopy {
                    Button {
                        UIPasteboard.general.string = source
                        copyCount += 1
                    } label: {
                        Image(systemName: copyCount > 0 ? "checkmark" : "doc.on.doc")
                            .foregroundStyle(copyCount > 0 ? KonturTheme.green : KonturTheme.accent)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(copyCount > 0 ? "Код скопирован" : "Скопировать код")
                    .disabled(source.isEmpty)
                    .opacity(source.isEmpty ? 0.4 : 1)
                }
            }
            .font(.system(.caption, design: .monospaced).weight(.semibold))
            .foregroundStyle(KonturTheme.muted)
            .padding(.leading, 12)
            .frame(minHeight: 34)
            .background(KonturTheme.raised)

            Rectangle().fill(KonturTheme.line).frame(height: 1)

            if !source.isEmpty {
                ScrollView(.horizontal) {
                    Text(codeText)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(KonturTheme.text)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(12)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .modifier(KonturPanel(cornerRadius: 13))
        .task(id: syntaxInput) {
            guard initialHighlight == nil, let syntaxInput, lastHighlight?.input != syntaxInput,
                  let text = await CodeSyntaxHighlighter.shared.highlight(syntaxInput),
                  !Task.isCancelled else { return }
            lastHighlight = (syntaxInput, text)
        }
        .task(id: copyCount) {
            guard copyCount > 0 else { return }
            do {
                try await Task.sleep(for: .seconds(1.7))
                copyCount = 0
            } catch {
                // A new copy action or a disappearing code block cancels the previous timer.
            }
        }
    }
}

private struct MarkdownTableView: View {
    let header: [AttributedString]
    let alignments: [ChatMarkdownBlock.ColumnAlignment]
    let rows: [ChatMarkdownBlock.TableRow]

    var body: some View {
        ScrollView(.horizontal) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                tableRow(header, isHeader: true)
                ForEach(rows) { row in
                    tableRow(row.cells, isHeader: false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .modifier(KonturPanel(cornerRadius: 12))
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func tableRow(_ cells: [AttributedString], isHeader: Bool) -> some View {
        GridRow {
            ForEach(cells.indices, id: \.self) { column in
                let alignment = stackAlignment(alignments[column])
                MarkdownInlineText(text: cells[column])
                    .font(isHeader ? .subheadline.weight(.semibold) : .subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(minWidth: 70, maxWidth: 230, maxHeight: .infinity, alignment: alignment)
                    .background(isHeader ? KonturTheme.raised : KonturTheme.surface)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(KonturTheme.line).frame(height: 1)
                            .allowsHitTesting(false)
                    }
                    .accessibilityAddTraits(isHeader ? .isHeader : [])
            }
        }
    }

    private func stackAlignment(_ alignment: ChatMarkdownBlock.ColumnAlignment) -> Alignment {
        switch alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}
