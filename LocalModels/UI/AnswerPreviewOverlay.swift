import SwiftUI
import UIKit

enum AnswerPreviewSpace: Hashable {
    case transcript
}

struct AnswerPreview {
    let text: String
    let formattedText: AttributedString
    let sourceFrame: CGRect
    let selectionPoint: CGPoint?

    init(text: String, sourceFrame: CGRect, selectionPoint: CGPoint?) {
        self.text = text
        self.formattedText = AnswerPreviewDocument.text(from: text)
        self.sourceFrame = sourceFrame
        self.selectionPoint = selectionPoint
    }
}

struct PreviewableAnswer: View {
    let text: String
    let presentAnswerPreview: (AnswerPreview) -> Void
    @State private var sourceFrame = CGRect.zero

    var body: some View {
        ChatMarkdownView(text: text)
            .environment(\.inlineMarkdownSelectionEnabled, false)
            .accessibilityIdentifier("modelAnswer")
            .accessibilityAction(named: Text("Открыть ответ")) {
                open(at: nil)
            }
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .named(AnswerPreviewSpace.transcript))
            } action: { frame in
                sourceFrame = frame
            }
            .gesture(AnswerPreviewPress { point in
                open(at: point)
            })
    }

    private func open(at point: CGPoint?) {
        guard !sourceFrame.isEmpty else { return }
        presentAnswerPreview(AnswerPreview(text: text, sourceFrame: sourceFrame, selectionPoint: point))
    }
}

private struct AnswerPreviewPress: UIGestureRecognizerRepresentable {
    let onPress: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.45
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        if recognizer.state == .ended {
            onPress(context.converter.localLocation)
        }
    }
}

struct AnswerPreviewOverlay: View {
    let preview: AnswerPreview
    let close: () -> Void
    @ScaledMetric(relativeTo: .body) private var mathPointSize = 17.0
    @State private var measuredBodyHeight: CGFloat?

    private let margin: CGFloat = 8
    private let bodyPadding: CGFloat = 8
    private let controlsHeight: CGFloat = 44
    private let spacing: CGFloat = 10

    var body: some View {
        GeometryReader { geometry in
            let bodyWidth = max(1, min(preview.sourceFrame.width, geometry.size.width - 2 * (margin + bodyPadding)))
            let chromeHeight = controlsHeight + spacing + 2 * bodyPadding
            let availableHeight = max(1, geometry.size.height - 2 * margin - chromeHeight)
            let bodyHeight = min(max(60, measuredBodyHeight ?? preview.sourceFrame.height), availableHeight)
            let panelWidth = bodyWidth + 2 * bodyPadding
            let left = max(margin, min(preview.sourceFrame.minX - bodyPadding, geometry.size.width - panelWidth - margin))
            let preferredTop = preview.sourceFrame.minY - controlsHeight - spacing - bodyPadding
            let top = max(margin, min(preferredTop, geometry.size.height - bodyHeight - chromeHeight - margin))

            Color.black.opacity(0.65)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
                .accessibilityHidden(true)

            VStack(spacing: spacing) {
                controls
                MarkdownSelectionText(
                    text: preview.formattedText,
                    mathPointSize: mathPointSize,
                    inlineMathWidth: bodyWidth,
                    initialSelectionPoint: selectionPoint(for: bodyWidth)
                )
                .frame(minHeight: min(60, availableHeight), maxHeight: availableHeight)
                .frame(width: bodyWidth)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    measuredBodyHeight = height
                }
                .padding(bodyPadding)
                .background(KonturTheme.background, in: RoundedRectangle(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(KonturTheme.line)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: panelWidth)
            .offset(x: left, y: top)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape, close)
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button {
                UIPasteboard.general.string = preview.text
                close()
            } label: {
                Label("Скопировать ответ", systemImage: "doc.on.doc")
                    .font(.subheadline)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(height: controlsHeight)
                    .background(.regularMaterial, in: Capsule())
            }
            .accessibilityIdentifier("copyPreviewAnswer")

            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: controlsHeight, height: controlsHeight)
                    .background(.regularMaterial, in: Circle())
            }
            .accessibilityLabel("Закрыть ответ")
            .accessibilityIdentifier("closeAnswerPreview")
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    private func selectionPoint(for width: CGFloat) -> CGPoint? {
        guard let point = preview.selectionPoint else { return nil }
        return CGPoint(x: point.x * width / preview.sourceFrame.width, y: point.y)
    }
}
