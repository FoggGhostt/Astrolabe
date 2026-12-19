import SwiftUI
import UIKit

/// Completes the token through UIKit's normal editing path, preserving its undo
/// stack and the first responder. The current caret is rechecked at selection
/// time so a stale suggestion cannot replace a different part of a draft.
@MainActor
final class SkillComposerEditor: ObservableObject {
    private weak var textView: UITextView?
    private var onEdit: ((UITextView) -> Void)?

    fileprivate func attach(_ view: UITextView, onEdit: @escaping (UITextView) -> Void) {
        textView = view
        self.onEdit = onEdit
    }

    fileprivate func detach(_ view: UITextView) {
        guard textView === view else { return }
        textView = nil
        onEdit = nil
    }

    var activeToken: SkillMentions.ActiveToken? {
        guard let textView, textView.isFirstResponder, textView.markedTextRange == nil else { return nil }
        return SkillMentions.activeToken(in: textView.text, selection: textView.selectedRange)
    }

    @discardableResult
    func insert(_ skill: ChatSkill, replacing token: SkillMentions.ActiveToken) -> Bool {
        guard let textView, activeToken == token else { return false }
        let source = (textView.text ?? "") as NSString
        let end = NSMaxRange(token.range)
        let atEnd = end == source.length
        let followedBySpace = !atEnd && source.character(at: end) == 0x20
        let replacement = skill.mention + (atEnd ? " " : "")
        textView.selectedRange = token.range
        textView.insertText(replacement)
        if followedBySpace {
            // Reuse an existing delimiter instead of duplicating it.
            textView.selectedRange = NSRange(location: token.range.location + replacement.utf16.count + 1, length: 0)
        }
        if !textView.isFirstResponder { textView.becomeFirstResponder() }
        onEdit?(textView)
        return true
    }
}

/// The composer needs selection offsets and inline colors that a multiline
/// SwiftUI TextField does not expose. Text and focus remain ordinary bindings.
struct SkillComposerTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange?
    @Binding var isFocused: Bool
    let skills: [ChatSkill]
    let editor: SkillComposerEditor

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: false)
        view.backgroundColor = .clear
        view.textColor = UIColor(KonturTheme.text)
        view.tintColor = UIColor(KonturTheme.accent)
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.widthTracksTextView = true
        view.isScrollEnabled = true
        view.keyboardDismissMode = .none
        view.showsVerticalScrollIndicator = false
        view.allowsEditingTextAttributes = false
        view.keyboardAppearance = .dark
        view.accessibilityIdentifier = "chatInput"
        view.accessibilityLabel = "Сообщение"
        // The text should use the width proposed by the composer's HStack.
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        editor.attach(view) { [weak coordinator = context.coordinator] view in
            coordinator?.publish(view)
        }
        return view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.synchronize(uiView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let font = uiView.font ?? .preferredFont(forTextStyle: .body)
        let lineHeight = ceil(font.lineHeight)
        let maximumHeight = lineHeight * 5
        if text.utf16.count > 4_096 {
            return CGSize(width: width, height: maximumHeight)
        }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: min(max(lineHeight, ceil(fitted.height)), maximumHeight))
    }

    static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
        uiView.delegate = nil
        coordinator.parent.editor.detach(uiView)
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SkillComposerTextView
        private var isSynchronizing = false
        private var styledText: String?
        private var styledNames: Set<String> = []
        private var styledFont: UIFont?

        init(parent: SkillComposerTextView) { self.parent = parent }

        func synchronize(_ view: UITextView) {
            isSynchronizing = true
            defer { isSynchronizing = false }
            if view.text != parent.text {
                // Sending or switching chat replaces the entire draft. Ordinary
                // edits, autocomplete included, do not go through this path.
                if view.markedTextRange != nil { view.unmarkText() }
                view.text = parent.text
                let end = parent.text.utf16.count
                let target = parent.selection ?? NSRange(location: end, length: 0)
                let location = min(target.location, end)
                view.selectedRange = NSRange(location: location, length: min(target.length, end - location))
                view.undoManager?.removeAllActions()
                styledText = nil
                view.invalidateIntrinsicContentSize()
            }
            style(view)
            if parent.isFocused && !view.isFirstResponder && view.window != nil {
                view.becomeFirstResponder()
            } else if !parent.isFocused && view.isFirstResponder {
                view.resignFirstResponder()
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            guard !isSynchronizing else { return }
            if !parent.isFocused { parent.isFocused = true }
            publish(textView)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            guard !isSynchronizing else { return }
            if parent.isFocused { parent.isFocused = false }
            publish(textView)
        }

        func textViewDidChange(_ textView: UITextView) {
            publish(textView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            publish(textView)
        }

        fileprivate func publish(_ view: UITextView) {
            guard !isSynchronizing else { return }
            let changed = parent.text != view.text
            if changed { parent.text = view.text }
            // Marked (IME-composing) text must neither trigger suggestions nor
            // have its attributes edited before the input method commits it.
            let caret = view.markedTextRange == nil ? view.selectedRange : nil
            if parent.selection != caret { parent.selection = caret }
            style(view)
            if changed { view.invalidateIntrinsicContentSize() }
        }

        private func style(_ view: UITextView) {
            guard view.markedTextRange == nil else { return }
            let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: view.traitCollection)
            let names = Set(parent.skills.map(\.name))
            let text = view.text ?? ""
            let base: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor(KonturTheme.text)
            ]
            if styledText != text || styledNames != names || styledFont != font {
                let wasSynchronizing = isSynchronizing
                isSynchronizing = true
                let caret = view.selectedRange
                let undo = view.undoManager
                let restoreUndo = undo?.isUndoRegistrationEnabled == true
                if restoreUndo { undo?.disableUndoRegistration() }
                defer {
                    if restoreUndo { undo?.enableUndoRegistration() }
                    isSynchronizing = wasSynchronizing
                }
                // Recolor in place rather than assigning attributedText, which
                // would reset the selection and native edit history.
                let storage = view.textStorage
                storage.beginEditing()
                storage.addAttributes(base, range: NSRange(location: 0, length: storage.length))
                for match in SkillMentions.matches(in: text, skills: parent.skills) {
                    storage.addAttribute(.foregroundColor, value: UIColor(KonturTheme.accent), range: match.range)
                }
                storage.endEditing()
                if view.selectedRange != caret { view.selectedRange = caret }
                styledText = text
                styledNames = names
                styledFont = font
            }
            let typing = view.typingAttributes
            if typing[.font] as? UIFont != font || typing[.foregroundColor] as? UIColor != UIColor(KonturTheme.text) {
                let wasSynchronizing = isSynchronizing
                isSynchronizing = true
                view.typingAttributes = base
                isSynchronizing = wasSynchronizing
            }
        }
    }
}
