import SwiftUI
import UIKit

struct MarkdownSelectionText: UIViewRepresentable {
    let text: AttributedString
    let mathPointSize: CGFloat
    let inlineMathWidth: CGFloat
    let initialSelectionPoint: CGPoint?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        let view = FormulaCopyTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = true
        view.backgroundColor = .clear
        view.tintColor = UIColor(KonturTheme.accent)
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.linkTextAttributes = [
            .foregroundColor: UIColor(KonturTheme.accent),
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        view.accessibilityIdentifier = "answerSelectionText"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        defer { (view as? FormulaCopyTextView)?.requestInitialSelection(at: initialSelectionPoint) }
        let rendering = Rendering(
            text: text,
            mathPointSize: mathPointSize,
            inlineMathWidth: inlineMathWidth,
            contentSizeCategory: UIContentSizeCategory(dynamicTypeSize)
        )
        guard coordinator.rendering != rendering else { return }
        coordinator.rendering = rendering
        let previous = view.attributedText?.string as NSString?
        let selection = view.selectedRange
        let content = rendering.makeContent()
        view.attributedText = content
        if selection.location != NSNotFound, selection.length > 0, let previous,
           NSMaxRange(selection) <= min(previous.length, content.length),
           previous.substring(with: selection) == (content.string as NSString).substring(with: selection) {
            view.selectedRange = selection
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let heightLimit = proposal.height ?? .greatestFiniteMagnitude
        return CGSize(width: width, height: min(ceil(fitted.height), heightLimit))
    }

    @MainActor
    final class Coordinator {
        fileprivate var rendering: Rendering?
    }

    fileprivate struct Rendering: Equatable {
        let text: AttributedString
        let mathPointSize: CGFloat
        let inlineMathWidth: CGFloat
        let contentSizeCategory: UIContentSizeCategory

        @MainActor
        func makeContent() -> NSAttributedString {
            let traits = UITraitCollection(preferredContentSizeCategory: contentSizeCategory)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            let centered = NSMutableParagraphStyle()
            centered.alignment = .center
            centered.lineSpacing = paragraph.lineSpacing
            let result = NSMutableAttributedString(string: "")
            let foreground = UIColor(KonturTheme.text)
            var quoteParagraphs: [Int: NSParagraphStyle] = [:]

            for run in text.runs {
                let intent = run[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self] ?? []
                let link = run[AttributeScopes.FoundationAttributes.LinkAttribute.self]
                let color = run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self]
                let style = run[AnswerPreviewStyleAttribute.self]
                let isDisplayMath = style == .displayMath
                let quoteDepth = min(run[AnswerPreviewQuoteDepthAttribute.self] ?? 0, 4)
                var paragraphStyle: NSParagraphStyle = isDisplayMath ? centered : paragraph
                if quoteDepth > 0, !isDisplayMath {
                    if let quote = quoteParagraphs[quoteDepth] {
                        paragraphStyle = quote
                    } else {
                        let quote = NSMutableParagraphStyle()
                        quote.lineSpacing = paragraph.lineSpacing
                        quote.headIndent = CGFloat(quoteDepth) * 14
                        quote.firstLineHeadIndent = quote.headIndent
                        quoteParagraphs[quoteDepth] = quote
                        paragraphStyle = quote
                    }
                }
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: font(intent: intent, previewStyle: style, traits: traits),
                    .foregroundColor: color.map { UIColor($0) } ?? foreground,
                    .paragraphStyle: paragraphStyle
                ]
                if intent.contains(.strikethrough) {
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                if let link, ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                    attributes[.link] = link
                }
                if link == nil, let formula = run[ChatInlineMathAttribute.self] {
                    if inlineMathWidth > 0,
                       let image = ChatMathRenderer.render(
                           formula.latex, pointSize: mathPointSize, displayMode: isDisplayMath
                       ),
                       image.size.width <= inlineMathWidth {
                        attributes[.attachment] = FormulaAttachment(source: formula.source, image: image, tint: foreground)
                        result.append(NSAttributedString(string: "\u{FFFC}", attributes: attributes))
                    } else {
                        result.append(NSAttributedString(string: formula.source, attributes: attributes))
                    }
                } else {
                    result.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
                }
            }
            return result
        }

        @MainActor
        private func font(
            intent: InlinePresentationIntent, previewStyle: AnswerPreviewStyle?, traits: UITraitCollection
        ) -> UIFont {
            let baseStyle: UIFont.TextStyle
            let baseWeight: UIFont.Weight
            switch previewStyle {
            case .heading(let level):
                baseStyle = level == 1 ? .title2 : level == 2 ? .title3 : .headline
                baseWeight = level <= 2 ? .bold : .semibold
            case .code:
                baseStyle = .footnote
                baseWeight = .regular
            default:
                baseStyle = .body
                baseWeight = .regular
            }
            let pointSize = UIFont.preferredFont(forTextStyle: baseStyle, compatibleWith: traits).pointSize
            let selectedWeight = intent.contains(.stronglyEmphasized) && baseWeight.rawValue < UIFont.Weight.bold.rawValue
                ? UIFont.Weight.bold : baseWeight
            let font = previewStyle == .code || intent.contains(.code)
                ? UIFont.monospacedSystemFont(ofSize: pointSize, weight: selectedWeight)
                : UIFont.systemFont(ofSize: pointSize, weight: selectedWeight)
            guard intent.contains(.emphasized),
                  let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic))
            else { return font }
            return UIFont(descriptor: descriptor, size: pointSize)
        }
    }
}

private final class FormulaAttachment: NSTextAttachment {
    let source: String

    init(source: String, image: UIImage, tint: UIColor) {
        self.source = source
        super.init(data: nil, ofType: nil)
        self.image = image.withTintColor(tint, renderingMode: .alwaysOriginal)
        bounds = CGRect(x: 0, y: -(image.baselineOffsetFromBottom ?? 0), width: image.size.width, height: image.size.height)
    }

    required init?(coder: NSCoder) { nil }
}

private final class FormulaCopyTextView: UITextView {
    private var initialSelectionPoint: CGPoint?
    private var didRequestInitialSelection = false

    func requestInitialSelection(at point: CGPoint?) {
        guard !didRequestInitialSelection, let point, point.x.isFinite, point.y.isFinite else { return }
        didRequestInitialSelection = true
        initialSelectionPoint = point
        setNeedsLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if initialSelectionPoint != nil {
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let point = initialSelectionPoint, window != nil,
              bounds.width > 0, bounds.height > 0, !text.isEmpty else { return }
        initialSelectionPoint = nil
        // Activate after layout to avoid changing first responder during a view update.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.window != nil else {
                self.initialSelectionPoint = point
                return
            }
            self.selectWord(at: point)
        }
    }

    private func selectWord(at point: CGPoint) {
        let contentHeight = isScrollEnabled ? max(bounds.height, contentSize.height) : bounds.height
        let location = CGPoint(
            x: min(max(0, point.x), max(0, bounds.width - 1)),
            y: min(max(0, point.y), max(0, contentHeight - 1))
        )
        guard let position = closestPosition(to: location),
              let range = nearestWord(to: position), becomeFirstResponder() else { return }
        selectedTextRange = range
        if isScrollEnabled, !bounds.inset(by: adjustedContentInset).contains(firstRect(for: range)) {
            scrollRangeToVisible(selectedRange)
        }
    }

    private func nearestWord(to position: UITextPosition) -> UITextRange? {
        let forward = UITextDirection.storage(.forward)
        let backward = UITextDirection.storage(.backward)
        if let range = tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: forward)
            ?? tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: backward) {
            return range
        }
        let following = tokenizer.position(from: position, toBoundary: .word, inDirection: forward)
            .flatMap {
                tokenizer.rangeEnclosingPosition($0, with: .word, inDirection: forward)
                    ?? tokenizer.rangeEnclosingPosition($0, with: .word, inDirection: backward)
            }
        let preceding = tokenizer.position(from: position, toBoundary: .word, inDirection: backward)
            .flatMap {
                tokenizer.rangeEnclosingPosition($0, with: .word, inDirection: backward)
                    ?? tokenizer.rangeEnclosingPosition($0, with: .word, inDirection: forward)
            }
        guard let following, let preceding else { return following ?? preceding }
        return offset(from: position, to: following.start) < offset(from: preceding.end, to: position)
            ? following : preceding
    }

    override func copy(_ sender: Any?) {
        let range = selectedRange
        guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= attributedText.length else {
            super.copy(sender)
            return
        }
        let selected = attributedText.attributedSubstring(from: range)
        let output = NSMutableString(string: selected.string)
        var includesFormula = false
        selected.enumerateAttribute(.attachment, in: NSRange(location: 0, length: selected.length), options: .reverse) { attachment, range, _ in
            guard let formula = attachment as? FormulaAttachment else { return }
            output.replaceCharacters(in: range, with: formula.source)
            includesFormula = true
        }
        if includesFormula {
            UIPasteboard.general.string = output as String
        } else {
            super.copy(sender)
        }
    }
}
