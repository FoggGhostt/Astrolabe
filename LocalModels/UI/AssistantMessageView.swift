import SwiftUI
import UIKit

struct AssistantMessageView: View, Equatable {
    let message: ChatMessage
    let isGenerating: Bool

    private var hasAnswer: Bool {
        message.text.contains { !$0.isWhitespace }
    }

    private var reasoning: String? {
        guard let text = message.reasoning, text.contains(where: { !$0.isWhitespace }) else { return nil }
        return text
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            OrbitMark(isCompact: true)
                .frame(width: 32, height: 32)
                .modifier(KonturPanel(cornerRadius: 10))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 10) {
                Text("Ответ модели")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KonturTheme.muted)

                if let reasoning {
                    ReasoningPanel(text: reasoning, isGenerating: isGenerating)
                }

                if hasAnswer {
                    ChatMarkdownView(text: message.text)
                        .accessibilityIdentifier("modelAnswer")
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = message.text
                            } label: {
                                Label("Скопировать ответ", systemImage: "doc.on.doc")
                            }
                        }
                } else if reasoning == nil && isGenerating {
                    HStack(spacing: 8) {
                        ProgressView().tint(KonturTheme.accent)
                        Text("Подготовка ответа…")
                    }
                    .font(.subheadline)
                    .foregroundStyle(KonturTheme.muted)
                } else if !isGenerating && message.reachedContextLimit != true {
                    Text("Финальный ответ не был сгенерирован.")
                        .font(.subheadline)
                        .foregroundStyle(KonturTheme.muted)
                }

                if message.reachedContextLimit == true {
                    Text("Достигнут предел контекста. Ответ может быть неполным.")
                        .font(.caption)
                        .foregroundStyle(KonturTheme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 5)
        }
    }
}

private struct ReasoningPanel: View {
    let text: String
    let isGenerating: Bool
    @AppStorage(ReasoningPreferences.collapseAfterReply) private var collapseAfterReply = true
    @State private var isExpanded: Bool

    init(text: String, isGenerating: Bool) {
        self.text = text
        self.isGenerating = isGenerating
        _isExpanded = State(initialValue: isGenerating && ReasoningPreferences.opensByDefault)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "lightbulb")
                        .foregroundStyle(KonturTheme.accent)
                    Text("Размышления")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KonturTheme.muted)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Развёрнуто" : "Свёрнуто")
            .accessibilityIdentifier("modelReasoning")

            if isExpanded {
                Divider().overlay(KonturTheme.line)
                ReasoningScrollView(text: text, isGenerating: isGenerating)
            }
        }
        .modifier(KonturPanel(cornerRadius: 14))
        .onChange(of: isGenerating) { wasGenerating, isGenerating in
            if wasGenerating && !isGenerating && collapseAfterReply {
                isExpanded = false
            }
        }
    }
}

private struct ReasoningScrollView: View {
    let text: String
    let isGenerating: Bool
    @ScaledMetric(relativeTo: .subheadline) private var viewportHeight = 156.0
    @State private var scrollPosition = ScrollPosition()
    @State private var followsEnd = true
    @State private var scrollPhase = ScrollPhase.idle

    private struct ScrollState: Equatable {
        let isNearEnd: Bool
        let overflows: Bool
    }

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.subheadline)
                .foregroundStyle(KonturTheme.muted)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .textSelection(.enabled)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollPosition($scrollPosition)
        .defaultScrollAnchor(isGenerating ? .bottom : .top, for: .initialOffset)
        .defaultScrollAnchor(isGenerating && followsEnd ? .bottom : nil, for: .sizeChanges)
        .onScrollGeometryChange(for: ScrollState.self) { geometry in
            ScrollState(
                isNearEnd: Self.isNearEnd(geometry),
                overflows: geometry.contentSize.height > geometry.containerSize.height + 1
            )
        } action: { previous, current in
            if scrollPhase == .interacting || scrollPhase == .decelerating {
                followsEnd = current.isNearEnd
            } else if scrollPhase == .idle && isGenerating && followsEnd &&
                        !previous.overflows && current.overflows && !current.isNearEnd {
                scrollPosition.scrollTo(edge: .bottom)
            }
        }
        .onScrollPhaseChange { previous, current, context in
            scrollPhase = current
            if current == .idle && (previous == .interacting || previous == .decelerating) {
                followsEnd = Self.isNearEnd(context.geometry)
            }
        }
        .frame(height: min(viewportHeight, 248))
        .accessibilityIdentifier("modelReasoningText")
    }

    private static func isNearEnd(_ geometry: ScrollGeometry) -> Bool {
        geometry.visibleRect.maxY + 24 >= geometry.contentSize.height
    }
}
