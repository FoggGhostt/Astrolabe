import SwiftUI
import UIKit

struct MarkdownSelectionText: UIViewRepresentable {
    let text: AttributedString
    let wholeAnswer: String
    var textStyle: UIFont.TextStyle = .body
    var weight: UIFont.Weight = .regular
    var alignment: NSTextAlignment = .natural
    var mathPointSize: CGFloat = 17
    var inlineMathWidth: CGFloat = 0
    var monospaced = false
    var lineSpacing: CGFloat = 4

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UITextView {
        let view = FormulaCopyTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.tintColor = UIColor(KonturTheme.accent)
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.linkTextAttributes = [
            .foregroundColor: UIColor(KonturTheme.accent),
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
        view.accessibilityIdentifier = "answerSelectionText"
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.wholeAnswer = wholeAnswer
        let rendering = Rendering(
            text: text,
            textStyle: textStyle,
            weight: weight,
            alignment: alignment,
            mathPointSize: mathPointSize,
            inlineMathWidth: inlineMathWidth,
            monospaced: monospaced,
            lineSpacing: lineSpacing,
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
        let width: CGFloat
        if let proposedWidth = proposal.width, proposedWidth.isFinite {
            guard proposedWidth > 0 else { return nil }
            width = proposedWidth
        } else {
            let bounds = uiView.attributedText.boundingRect(
                with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
            width = max(1, ceil(bounds.width))
        }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitted.height))
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        fileprivate var rendering: Rendering?
        var wholeAnswer = ""

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            answerEditMenu(suggestedActions)
        }

        @available(iOS 26, *)
        func textView(
            _ textView: UITextView, editMenuForTextInRanges ranges: [NSValue], suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            answerEditMenu(suggestedActions)
        }

        private func answerEditMenu(_ suggestedActions: [UIMenuElement]) -> UIMenu {
            let copyAnswer = UIAction(title: "Скопировать ответ", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                guard let self else { return }
                UIPasteboard.general.string = self.wholeAnswer
            }
            return UIMenu(children: [copyAnswer] + suggestedActions)
        }
    }

    fileprivate struct Rendering: Equatable {
        let text: AttributedString
        let textStyle: UIFont.TextStyle
        let weight: UIFont.Weight
        let alignment: NSTextAlignment
        let mathPointSize: CGFloat
        let inlineMathWidth: CGFloat
        let monospaced: Bool
        let lineSpacing: CGFloat
        let contentSizeCategory: UIContentSizeCategory

        @MainActor
        func makeContent() -> NSAttributedString {
            let traits = UITraitCollection(preferredContentSizeCategory: contentSizeCategory)
            let fontSize = UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: traits).pointSize
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = alignment
            paragraph.lineSpacing = lineSpacing
            let result = NSMutableAttributedString(string: "")
            let foreground = UIColor(KonturTheme.text)

            for run in text.runs {
                let intent = run[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self] ?? []
                let link = run[AttributeScopes.FoundationAttributes.LinkAttribute.self]
                let color = run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self]
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: font(pointSize: fontSize, intent: intent),
                    .foregroundColor: color.map { UIColor($0) } ?? foreground,
                    .paragraphStyle: paragraph
                ]
                if intent.contains(.strikethrough) {
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                if let link, ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                    attributes[.link] = link
                }
                if link == nil, let formula = run[ChatInlineMathAttribute.self] {
                    if inlineMathWidth > 0,
                       let image = ChatMathRenderer.render(formula.latex, pointSize: mathPointSize, displayMode: false),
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
        private func font(pointSize: CGFloat, intent: InlinePresentationIntent) -> UIFont {
            let selectedWeight = intent.contains(.stronglyEmphasized) && weight.rawValue < UIFont.Weight.bold.rawValue
                ? UIFont.Weight.bold : weight
            let font = monospaced || intent.contains(.code)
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
