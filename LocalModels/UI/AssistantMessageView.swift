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
        VStack(alignment: .leading, spacing: 10) {
            if let activity = message.toolActivity {
                if let url = activity.searchURL {
                    googleSearchLink(url)
                } else if let output = activity.output {
                    DisclosureGroup {
                        if let sources = activity.sources, !sources.isEmpty {
                            ForEach(sources, id: \.self) { source in
                                Link(source.absoluteString.removingPercentEncoding ?? source.absoluteString, destination: source)
                                    .font(.caption)
                            }
                        }
                        Text(output)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(.top, 4)
                            .accessibilityIdentifier("chatToolOutput")
                    } label: {
                        toolStatus(activity)
                    }
                    .accessibilityIdentifier("chatToolResult")
                } else {
                    toolStatus(activity)
                    if let error = activity.error {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(KonturTheme.muted)
                            .textSelection(.enabled)
                    }
                }
            }

            if let reasoning {
                ReasoningPanel(text: reasoning, isGenerating: isGenerating)
            }

            if hasAnswer {
                AssistantAnswerView(text: message.text)
            } else if reasoning == nil && isGenerating && message.toolActivity?.status != .running &&
                        message.toolActivity?.searchURL == nil {
                HStack(spacing: 8) {
                    ProgressView().tint(KonturTheme.accent)
                    Text("Подготовка ответа…")
                }
                .font(.subheadline)
                .foregroundStyle(KonturTheme.muted)
            } else if !isGenerating && message.reachedContextLimit != true &&
                        message.toolActivity?.searchURL == nil &&
                        message.toolActivity?.status != .failed && message.toolActivity?.status != .cancelled {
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
    }

    private func googleSearchLink(_ url: URL) -> some View {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value
        return Link(destination: url) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Открыть поиск в Google", systemImage: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KonturTheme.accent)
                if let query {
                    Text(query)
                        .font(.caption)
                        .foregroundStyle(KonturTheme.muted)
                }
            }
        }
        .accessibilityIdentifier("openGoogleSearchResults")
    }

    private func toolStatus(_ activity: ChatToolActivity) -> some View {
        let status: String = switch activity.status {
        case .running where activity.tool == .webSearch: "Ищу в Google…"
        case .running: activity.sources?.isEmpty == false ? "Читаю ссылки…" : "Выполняется…"
        case .completed: "Готово"
        case .failed: "Ошибка"
        case .cancelled: "Отменено"
        }
        return Label {
            Text("\(activity.tool.title) · \(status)")
        } icon: {
            if activity.status == .running {
                ProgressView().tint(KonturTheme.accent)
            } else {
                Image(systemName: "wrench.and.screwdriver")
            }
        }
        .font(.caption)
        .foregroundStyle(KonturTheme.muted)
        .accessibilityIdentifier("chatToolActivity")
    }
}

private struct AssistantAnswerView: View {
    let text: String
    @State private var selection: Selection?

    private struct Selection: Identifiable {
        let id = UUID()
        let text: String
    }

    var body: some View {
        ChatMarkdownView(text: text)
            .accessibilityIdentifier("modelAnswer")
            .contextMenu {
                Button("Скопировать ответ", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = text
                }
                Button("Выделить текст", systemImage: "text.cursor") {
                    selection = Selection(text: ChatMarkdownBlock.selectableText(from: text))
                }
            }
            .sheet(item: $selection) { selection in
                AnswerSelectionView(text: selection.text)
            }
    }
}

private struct AnswerSelectionView: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableAnswerText(text: text)
                .background(KonturTheme.background)
                .navigationTitle("Выделить текст")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Готово") { dismiss() }
                    }
                }
        }
        .tint(KonturTheme.accent)
    }
}

private struct SelectableAnswerText: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textColor = UIColor(KonturTheme.text)
        view.tintColor = UIColor(KonturTheme.accent)
        view.textContainerInset = UIEdgeInsets(top: 16, left: 18, bottom: 24, right: 18)
        view.textContainer.lineFragmentPadding = 0
        view.accessibilityIdentifier = "answerSelectionText"
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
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
            ChatMarkdownView(text: text, showsCodeCopy: false, bodyTextStyle: .subheadline)
                .foregroundStyle(KonturTheme.muted)
                .padding(12)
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
