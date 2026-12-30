import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct AssistantMessageView: View, Equatable {
    let message: ChatMessage
    let isGenerating: Bool
    let openAnswerPreview: (AnswerPreview) -> Void
    let previewAttachment: (ChatAttachment) -> Void
    let openSkill: (String) -> Void
    @ObservedObject private var skillLibrary = SkillLibrary.shared
    @State private var copyCount = 0
    @State private var latexDetailsExpanded = false

    init(
        message: ChatMessage, isGenerating: Bool,
        openAnswerPreview: @escaping (AnswerPreview) -> Void,
        previewAttachment: @escaping (ChatAttachment) -> Void,
        openSkill: @escaping (String) -> Void
    ) {
        self.message = message
        self.isGenerating = isGenerating
        self.openAnswerPreview = openAnswerPreview
        self.previewAttachment = previewAttachment
        self.openSkill = openSkill
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.isGenerating == rhs.isGenerating
    }

    private var hasAnswer: Bool {
        message.text.contains { !$0.isWhitespace }
    }

    private var reasoning: String? {
        guard let text = message.reasoning, text.contains(where: { !$0.isWhitespace }) else { return nil }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let activities = message.toolActivities
            ForEach(activities.indices, id: \.self) { index in
                let activity = activities[index]
                if let thought = activity.precedingReasoning, thought.contains(where: { !$0.isWhitespace }) {
                    ReasoningPanel(text: thought, isGenerating: false)
                }
                if let artifact = activity.artifact {
                    DocumentCard(
                        name: artifact.name, detail: KonturTheme.sizeLabel(artifact.byteCount),
                        isPDF: true, shareItem: GeneratedPDFShare(attachment: artifact)
                    ) {
                        previewAttachment(artifact)
                    }
                }
                if let name = activity.savedFileName {
                    toolStatus(activity)
                    SavedFileCard(name: name)
                } else if activity.tool == .writeSkill {
                    toolStatus(activity)
                    if let skill = activity.createdSkill {
                        skillCard(skill)
                    }
                } else if let url = activity.searchURL {
                    googleSearchLink(url)
                } else if activity.tool == .latexPDF {
                    latexDetails(activity)
                } else if activity.tool == .telegram {
                    toolStatus(activity)
                } else if let output = activity.output {
                    DisclosureGroup {
                        if let sources = activity.sources, !sources.isEmpty {
                            ForEach(sources, id: \.self) { source in
                                let title = activity.tool == .webSearch
                                    ? ChatMarkdownLinks.label(for: source)
                                    : source.absoluteString.removingPercentEncoding ?? source.absoluteString
                                Link(title, destination: source)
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
                }
                if let error = activity.error, activity.tool != .latexPDF || !latexDetailsExpanded {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(KonturTheme.muted)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("chatToolError")
                }
            }

            if let reasoning {
                ReasoningPanel(text: reasoning, isGenerating: isGenerating)
            }

            if hasAnswer {
                PreviewableAnswer(text: message.text, presentAnswerPreview: openAnswerPreview)
            } else if reasoning == nil && isGenerating && message.toolActivity?.status != .running &&
                        message.toolActivity?.searchURL == nil && message.toolActivity?.artifact == nil &&
                        message.toolActivity?.createdSkill == nil {
                HStack(spacing: 8) {
                    ProgressView().tint(KonturTheme.accent)
                    Text("Подготовка ответа…")
                }
                .font(.subheadline)
                .foregroundStyle(KonturTheme.muted)
            } else if !isGenerating && message.reachedContextLimit != true &&
                        message.toolActivity?.searchURL == nil &&
                        message.toolActivity?.artifact == nil &&
                        message.toolActivity?.savedFileName == nil &&
                        message.toolActivity?.createdSkill == nil &&
                        !(message.toolActivity?.tool == .telegram && message.toolActivity?.progress != nil) &&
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

            if hasAnswer && !isGenerating {
                Button {
                    UIPasteboard.general.string = message.text
                    copyCount += 1
                } label: {
                    Label(copyCount > 0 ? "Скопировано" : "Копировать", systemImage: copyCount > 0 ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(copyCount > 0 ? KonturTheme.green : KonturTheme.muted)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copyCount > 0 ? "Ответ скопирован" : "Скопировать ответ")
                .accessibilityIdentifier("copyChatAnswer")
                .task(id: copyCount) {
                    guard copyCount > 0 else { return }
                    do {
                        try await Task.sleep(for: .seconds(1.7))
                        copyCount = 0
                    } catch {
                        // Повторное копирование или закрытие чата отменяет предыдущий таймер.
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func latexDetails(_ activity: ChatToolActivity) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                latexDetailsExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    toolStatus(activity)
                    Spacer(minLength: 0)
                    Image(systemName: latexDetailsExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KonturTheme.muted)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(latexDetailsExpanded ? "Развёрнуто" : "Свёрнуто")
            .accessibilityIdentifier("chatToolResult")

            if latexDetailsExpanded {
                LaTeXLogText(text: latexDetailsText(activity))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func latexDetailsText(_ activity: ChatToolActivity) -> String {
        let output = activity.output.flatMap { $0.contains(where: { !$0.isWhitespace }) ? $0 : nil }
        let error = activity.error.flatMap { $0.contains(where: { !$0.isWhitespace }) ? $0 : nil }
        if let output {
            if let error, !output.hasPrefix(error) {
                return "\(error)\n\n\(output)"
            }
            return output
        }
        if let error { return error }
        switch activity.status {
        case .running: return "Журнал компиляции пока недоступен."
        case .completed: return "Компиляция завершена. Журнал не сохранён."
        case .failed: return "Подробная диагностика компилятора недоступна."
        case .cancelled: return "Сборка остановлена до получения журнала."
        }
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

    private func skillCard(_ snapshot: ChatSkill) -> some View {
        let current = skillLibrary.skill(named: snapshot.name)
        let skill = current ?? snapshot
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "doc.text")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(KonturTheme.accent)
                    .frame(width: 34, height: 34)
                    .background(KonturTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(skill.title)
                        .font(.subheadline.weight(.semibold))
                    Text(skill.mention)
                        .font(.caption.monospaced())
                        .foregroundStyle(KonturTheme.muted)
                }
                Spacer(minLength: 0)
                if current != nil {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(KonturTheme.green)
                        .accessibilityHidden(true)
                }
            }
            Text(skill.description)
                .font(.caption)
                .foregroundStyle(KonturTheme.muted)
            Divider().overlay(KonturTheme.line)
            Button {
                openSkill(skill.name)
            } label: {
                HStack {
                    Label(current == nil ? "Скилл удалён" : "Открыть и редактировать", systemImage: "square.and.pencil")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    if current != nil {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                }
                .foregroundStyle(current == nil ? KonturTheme.muted : KonturTheme.accent)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(current == nil)
            .accessibilityIdentifier("openCreatedSkill")
        }
        .padding(12)
        .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("createdSkillCard")
    }

    private func toolStatus(_ activity: ChatToolActivity) -> some View {
        let status: String = switch activity.status {
        case .running where activity.tool == .webSearch: "Ищу в Google…"
        case .running where activity.tool == .latexPDF: activity.progress ?? "Собираю PDF…"
        case .running where activity.tool == .writeSkill || activity.tool == .writeFile: activity.progress ?? "Выполняется…"
        case .running: activity.sources?.isEmpty == false ? "Читаю ссылки…" : "Выполняется…"
        case .completed where activity.tool == .telegram || activity.tool == .writeFile: activity.progress ?? "Готово"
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

private struct SavedFileCard: View {
    let name: String
    @Environment(\.scenePhase) private var scenePhase
    @State private var preview: URL?
    @State private var unavailable = false

    var body: some View {
        Group {
            if unavailable {
                Label("Файл «\(name)» недоступен", systemImage: "doc.badge.ellipsis")
                    .font(.subheadline)
                    .foregroundStyle(KonturTheme.muted)
            } else {
                DocumentCard(
                    name: name, detail: "На iPhone → Astrolabe → Файлы",
                    isPDF: false, shareItem: SavedFileShare(name: name)
                ) {
                    preview = try? ChatFileStore.existingURL(name: name)
                    unavailable = preview == nil
                }
            }
        }
        .quickLookPreview($preview)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                unavailable = (try? ChatFileStore.existingURL(name: name)) == nil
            }
        }
    }
}

private struct SavedFileShare: Transferable {
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { file in
            SentTransferredFile(try ChatFileStore.existingURL(name: file.name))
        }
        .suggestedFileName { $0.name }
    }
}

private struct DocumentCard<Item: Transferable>: View {
    let name: String
    let detail: String
    let isPDF: Bool
    let shareItem: Item
    let open: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 9) {
                    Image(systemName: isPDF ? "doc.richtext" : "doc.text")
                        .foregroundStyle(KonturTheme.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(KonturTheme.muted)
                    }
                }
                .padding(10)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(isPDF ? "Открыть PDF: \(name)" : "Открыть файл: \(name)")
            .accessibilityIdentifier(isPDF ? "openGeneratedPDF" : "openSavedFile")
            ShareLink(item: shareItem, preview: SharePreview(name)) {
                Image(systemName: "square.and.arrow.up")
                    .frame(width: 44, height: 44)
                    .foregroundStyle(KonturTheme.accent)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(isPDF ? "Поделиться PDF" : "Поделиться файлом")
            .accessibilityIdentifier(isPDF ? "shareGeneratedPDF" : "shareSavedFile")
        }
        .buttonStyle(.plain)
        .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct LaTeXLogText: UIViewRepresentable {
    let text: String
    @ScaledMetric(relativeTo: .caption) private var viewportHeight = 240.0

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = true
        view.backgroundColor = .clear
        view.textColor = UIColor(KonturTheme.text)
        view.tintColor = UIColor(KonturTheme.accent)
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.accessibilityIdentifier = "chatToolOutput"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .monospacedSystemFont(ofSize: 12, weight: .regular), compatibleWith: view.traitCollection
        )
        if view.font != font {
            view.font = font
            view.invalidateIntrinsicContentSize()
        }
        guard view.text != text else { return }
        view.text = text
        view.setContentOffset(.zero, animated: false)
        view.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let maximumHeight = min(viewportHeight, 320)
        if text.utf8.count > 4_096 {
            // TextKit can lay out the long journal in its own scroll viewport.
            return CGSize(width: width, height: maximumHeight)
        }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: min(max(36, ceil(fitted.height)), maximumHeight))
    }
}

private struct GeneratedPDFShare: Transferable {
    let attachment: ChatAttachment

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { file in
            SentTransferredFile(file.attachment.fileURL)
        }
        .suggestedFileName { $0.attachment.name }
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
