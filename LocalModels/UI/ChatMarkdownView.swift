import SwiftUI
import UIKit

private extension EnvironmentValues {
    @Entry var wholeMarkdownAnswer: String? = nil
}

struct ChatMarkdownView: View {
    let text: String
    var showsCodeCopy = true
    var highlightedCode: [CodeSyntaxInput: AttributedString] = [:]
    var bodyTextStyle: Font.TextStyle = .body
    var selectsAnswerText = false
    @State private var cache = ChatMarkdownCache()
    @State private var inlineMathWidth: CGFloat = 0

    var body: some View {
        MarkdownBlocksView(
            blocks: cache.blocks(for: text),
            showsCodeCopy: showsCodeCopy,
            highlightedCode: highlightedCode,
            interactive: true,
            inlineMathWidth: inlineMathWidth,
            bodyTextStyle: bodyTextStyle
        )
        .environment(\.wholeMarkdownAnswer, selectsAnswerText ? text : nil)
        .font(.system(bodyTextStyle))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.width
        } action: { width in
            inlineMathWidth = width
        }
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
    var inlineMathWidth: CGFloat = 0
    var bodyTextStyle: Font.TextStyle = .body
    @Environment(\.wholeMarkdownAnswer) private var wholeAnswer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(wholeAnswer == nil ? blocks : ChatMarkdownBlock.joiningAdjacentParagraphs(blocks)) { block in
                content(of: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func content(of block: ChatMarkdownBlock) -> some View {
        switch block.content {
        case .paragraph(let text):
            if interactive, let pendingFormula = block.unclosedMathLaTeX {
                MarkdownInlineText(text: AttributedString(pendingFormula), textStyle: bodyTextStyle)
            } else {
                MarkdownInlineText(
                    text: text, selectable: interactive, inlineMathWidth: inlineMathWidth, textStyle: bodyTextStyle
                )
            }
        case .heading(let level, let text):
            let style = headingStyle(level)
            MarkdownInlineText(
                text: text, selectable: interactive, inlineMathWidth: inlineMathWidth, textStyle: style,
                weight: level <= 2 ? .bold : .semibold
            )
            .font(.system(style, weight: level <= 2 ? .bold : .semibold))
            .accessibilityAddTraits(.isHeader)
        case .list(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { item in
                    listRow(item)
                }
            }
        case .quote(let quote):
            let contents = MarkdownBlocksView(
                blocks: quote, showsCodeCopy: showsCodeCopy, highlightedCode: highlightedCode,
                interactive: interactive, inlineMathWidth: inlineMathWidth - 24, bodyTextStyle: bodyTextStyle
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
            if interactive {
                MarkdownDisplayMath(latex: block.mathLaTeX, fallback: formula, textStyle: bodyTextStyle)
            } else {
                Text(verbatim: formula)
                    .font(.system(.body, design: .serif))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .rule:
            if interactive {
                Rectangle().fill(KonturTheme.line).frame(height: 1).accessibilityHidden(true)
            } else {
                Divider().accessibilityHidden(true)
            }
        case .table(let header, let alignments, let rows):
            if interactive {
                MarkdownTableView(header: header, alignments: alignments, rows: rows, availableWidth: inlineMathWidth)
            } else {
                ShortcutTableBlock(header: header, rows: rows)
            }
        }
    }

    private func headingStyle(_ level: Int) -> Font.TextStyle {
        if bodyTextStyle == .subheadline {
            return level == 1 ? .headline : .subheadline
        }
        switch level {
        case 1: return .title2
        case 2: return .title3
        default: return .headline
        }
    }

    private func listRow(_ item: ChatMarkdownBlock.ListItem) -> some View {
        let indent = CGFloat(min(item.depth, 4)) * 14
        let markerWidth = max(15, CGFloat(item.marker.count) * 10)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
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

            MarkdownInlineText(
                text: item.text, selectable: interactive,
                inlineMathWidth: inlineMathWidth - indent - markerWidth - 8, textStyle: bodyTextStyle
            )
        }
        .padding(.leading, indent)
    }
}

private struct MarkdownInlineText: View {
    let text: AttributedString
    let selectable: Bool
    let inlineMathWidth: CGFloat
    let weight: UIFont.Weight
    let alignment: NSTextAlignment
    private let preferredTextStyle: UIFont.TextStyle
    @Environment(\.wholeMarkdownAnswer) private var wholeAnswer
    @ScaledMetric private var mathPointSize: CGFloat

    init(
        text: AttributedString,
        selectable: Bool = true,
        inlineMathWidth: CGFloat = 0,
        textStyle: Font.TextStyle = .body,
        weight: UIFont.Weight = .regular,
        alignment: NSTextAlignment = .natural
    ) {
        self.text = text
        self.selectable = selectable
        self.inlineMathWidth = inlineMathWidth
        self.weight = weight
        self.alignment = alignment
        let metrics: (CGFloat, UIFont.TextStyle)
        switch textStyle {
        case .title2: metrics = (22, .title2)
        case .title3: metrics = (20, .title3)
        case .headline: metrics = (17, .headline)
        case .subheadline: metrics = (15, .subheadline)
        default: metrics = (17, .body)
        }
        preferredTextStyle = metrics.1
        _mathPointSize = ScaledMetric(wrappedValue: metrics.0, relativeTo: textStyle)
    }

    @ViewBuilder
    var body: some View {
        if selectable, let wholeAnswer {
            MarkdownSelectionText(
                text: text, wholeAnswer: wholeAnswer, textStyle: preferredTextStyle,
                weight: weight, alignment: alignment, mathPointSize: mathPointSize, inlineMathWidth: inlineMathWidth
            )
            .alignmentGuide(.firstTextBaseline) { _ in
                UIFont.preferredFont(forTextStyle: preferredTextStyle).ascender
            }
        } else {
            let label = renderedText
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
            if allowsTextSelection {
                label.textSelection(.enabled)
            } else {
                label
            }
        }
    }

    private var allowsTextSelection: Bool {
        if #available(iOS 27, *) {
            // The system's range selection gestures can compete with inline link taps.
            return selectable && !text.runs.contains {
                $0[AttributeScopes.FoundationAttributes.LinkAttribute.self] != nil
            }
        }
        return selectable
    }

    private var renderedText: Text {
        guard selectable else { return Text(text) }
        var result: Text?
        var start = text.startIndex
        for run in text.runs {
            guard let formula = run[ChatInlineMathAttribute.self] else { continue }
            if start < run.range.lowerBound {
                let preceding = Text(AttributedString(text[start..<run.range.lowerBound]))
                result = append(preceding, to: result)
            }
            let fallback = AttributedString(text[run.range])
            let hasLink = run[AttributeScopes.FoundationAttributes.LinkAttribute.self] != nil
            let fragment = hasLink ? Text(fallback) : renderFormula(formula, fallback: fallback)
            result = append(fragment, to: result)
            start = run.range.upperBound
        }
        guard let result else { return Text(text) }
        guard start < text.endIndex else { return result }
        return append(Text(AttributedString(text[start..<text.endIndex])), to: result)
    }

    private func renderFormula(_ formula: ChatInlineMath, fallback: AttributedString) -> Text {
        guard inlineMathWidth > 0,
              let image = ChatMathRenderer.render(formula.latex, pointSize: mathPointSize, displayMode: false),
              image.size.width <= inlineMathWidth else {
            return Text(verbatim: formula.source)
        }
        return Text(Image(uiImage: image).renderingMode(.template))
            // Text places an inline image's bottom on the baseline, ignoring UIImage's baseline metadata.
            .baselineOffset(-(image.baselineOffsetFromBottom ?? 0))
            .accessibilityLabel(Text(verbatim: String(fallback.characters)))
    }

    private func append(_ suffix: Text, to prefix: Text?) -> Text {
        guard let prefix else { return suffix }
        return Text("\(prefix)\(suffix)")
    }
}

private struct MarkdownDisplayMath: View {
    let latex: String?
    let fallback: String
    let textStyle: Font.TextStyle
    @Environment(\.wholeMarkdownAnswer) private var wholeAnswer
    @ScaledMetric private var mathPointSize: CGFloat

    init(latex: String?, fallback: String, textStyle: Font.TextStyle) {
        self.latex = latex
        self.fallback = fallback
        self.textStyle = textStyle
        _mathPointSize = ScaledMetric(wrappedValue: textStyle == .subheadline ? 18 : 21, relativeTo: textStyle)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            formula
            ScrollView(.horizontal) {
                formula
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(KonturPanel(cornerRadius: 12))
    }

    private var formula: some View {
        Group {
            if let latex,
               let image = ChatMathRenderer.render(latex, pointSize: mathPointSize, displayMode: true) {
                Image(uiImage: image)
                    .renderingMode(.template)
                    .accessibilityLabel(Text(verbatim: fallback))
                    .accessibilityIdentifier("chatDisplayMath")
                    .contextMenu {
                        Button("Скопировать формулу", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = latex
                        }
                        if let wholeAnswer {
                            Button("Скопировать ответ", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = wholeAnswer
                            }
                        }
                    }
            } else {
                MarkdownInlineText(text: AttributedString(latex ?? fallback), textStyle: textStyle)
                    .font(.system(textStyle, design: .serif))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(12)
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
    @Environment(\.wholeMarkdownAnswer) private var wholeAnswer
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
                    Group {
                        if let wholeAnswer {
                            MarkdownSelectionText(
                                text: codeText, wholeAnswer: wholeAnswer, textStyle: .footnote,
                                monospaced: true, lineSpacing: 3
                            )
                        } else {
                            Text(codeText)
                                .font(.system(.footnote, design: .monospaced))
                                .lineSpacing(3)
                                .textSelection(.enabled)
                        }
                    }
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
    let availableWidth: CGFloat
    private let cellPadding: CGFloat = 12

    private var columnWidth: CGFloat {
        let minimumWidth: CGFloat = 118
        let maximumWidth: CGFloat = 230
        return min(maximumWidth, max(minimumWidth, availableWidth / CGFloat(max(header.count, 1))))
    }

    var body: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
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
        HStack(alignment: .top, spacing: 0) {
            ForEach(cells.indices, id: \.self) { column in
                let alignment = cellAlignment(alignments[column])
                MarkdownInlineText(
                    text: cells[column], inlineMathWidth: columnWidth - cellPadding * 2, textStyle: .subheadline,
                    weight: isHeader ? .semibold : .regular, alignment: alignment.nativeText
                )
                    .font(isHeader ? .subheadline.weight(.semibold) : .subheadline)
                    .multilineTextAlignment(alignment.text)
                    .padding(.horizontal, cellPadding)
                    .padding(.vertical, 9)
                    .frame(width: columnWidth, alignment: alignment.frame)
                    .accessibilityAddTraits(isHeader ? .isHeader : [])
            }
        }
        .background(isHeader ? KonturTheme.raised : KonturTheme.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(KonturTheme.line).frame(height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func cellAlignment(
        _ alignment: ChatMarkdownBlock.ColumnAlignment
    ) -> (frame: Alignment, text: TextAlignment, nativeText: NSTextAlignment) {
        switch alignment {
        case .leading: (.leading, .leading, .left)
        case .center: (.center, .center, .center)
        case .trailing: (.trailing, .trailing, .right)
        }
    }
}
