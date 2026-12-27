import QuickLook
import SwiftUI
import UIKit

struct KonturRootView: View {
    @ObservedObject var chat: ChatStore
    @ObservedObject var library: ModelLibrary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @AppStorage("selectedModelID") private var selectedModelID = ""
    @StateObject private var attachmentDraft = ChatAttachmentDraft()
    @ObservedObject private var skillLibrary = SkillLibrary.shared
    @StateObject private var composerEditor = SkillComposerEditor()
    @State private var draft = ""
    @State private var composerSelection: NSRange? = NSRange(location: 0, length: 0)
    @State private var dismissedMention: SkillMentions.ActiveToken?
    @State private var attachmentSource: ChatAttachmentSource?
    @State private var attachmentPreview: URL?
    @State private var cameraAccessDenied = false
    @State private var presentedPage: Destination?
    @State private var modelPickerOpen = false
    @State private var pageAfterModelPicker: Destination?
    @State private var historyIsOpen = false
    @State private var answerPreview: AnswerPreview?
    @State private var transcriptScrollPhase = ScrollPhase.idle
    @State private var transcriptFollowsEnd = true
    @State private var composerFocused = false

    private enum Destination: Hashable {
        case models
        case catalog
        case skills
        case skill(String)
        case tools
        case settings
    }

    private enum TranscriptAnchor: Hashable {
        case end
    }

    private struct TranscriptViewport: Equatable {
        let contentHeight: CGFloat
        let viewportHeight: CGFloat
        let endOffset: CGFloat
        let isNearEnd: Bool
        let needsEndAlignment: Bool
        let isPastEnd: Bool

        init(_ geometry: ScrollGeometry) {
            contentHeight = geometry.contentSize.height
            viewportHeight = geometry.containerSize.height
            let insets = geometry.contentInsets
            endOffset = max(-insets.top, contentHeight - viewportHeight + insets.bottom)
            let distanceToEnd = endOffset - geometry.contentOffset.y
            isNearEnd = distanceToEnd <= 56
            needsEndAlignment = abs(distanceToEnd) > 1
            isPastEnd = contentHeight > 0 && distanceToEnd < -1
        }
    }

    private var selectedModel: InstalledModel? {
        library.installed.first { $0.id == selectedModelID } ?? library.installed.first
    }

    private var hasPhotoDraft: Bool {
        attachmentDraft.attachments.contains { $0.kind == .image }
    }

    private var draftPhotoStatus: ChatPhotoStatus? {
        guard hasPhotoDraft, let selectedModel else { return nil }
        return photoStatus(for: selectedModel)
    }

    private func photoStatus(for model: InstalledModel) -> ChatPhotoStatus {
        if model.projectorURL != nil { return .enabled }
        if model.photoModule != nil { return .disabled }
        if library.photoDownloads[model.id] != nil { return .downloading }
        if library.photoErrors[model.id] != nil { return .unavailable }
        guard let modules = model.photoModules else {
            return library.photoChecks.contains(model.id) ? .checking : .unknown
        }
        return modules.isEmpty ? .textOnly : .download
    }

    var body: some View {
        NavigationStack {
            chatScreen
                .navigationTitle("Чат")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(item: $presentedPage) { page in
                    switch page {
                    case .models, .catalog:
                        ModelsView(
                            library: library,
                            selectedModelID: selectedModel?.id,
                            startsInCatalog: page == .catalog,
                            onSelect: { selectedModelID = $0.id }
                        )
                    case .skills:
                        SkillsView(library: skillLibrary)
                    case .skill(let name):
                        SkillsView(library: skillLibrary, initialSkillName: name)
                    case .tools:
                        ChatToolsView(preferences: .shared)
                    case .settings:
                        SettingsView()
                    }
                }
        }
        .foregroundStyle(KonturTheme.text)
        .background(KonturTheme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(KonturTheme.accent)
        .alert("Операция с моделью не выполнена", isPresented: Binding(
            get: {
                (presentedPage == .models || presentedPage == .catalog) && library.errorMessage != nil
            },
            set: { if !$0 { library.errorMessage = nil } }
        )) {
            Button("Закрыть", role: .cancel) { library.errorMessage = nil }
        } message: {
            Text(library.errorMessage ?? "")
        }
    }

    private var chatScreen: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(KonturTheme.line)
            if chat.messages.isEmpty {
                emptyChat
            } else {
                transcript
                    .id(chat.currentChatID)
            }
            composer.layoutPriority(1)
        }
        .allowsHitTesting(!historyIsOpen && answerPreview == nil)
        .accessibilityHidden(historyIsOpen || answerPreview != nil)
        .gesture(ChatHistoryEdgeSwipe(
            isEnabled: !historyIsOpen && !modelPickerOpen && presentedPage == nil && chat.errorMessage == nil &&
                attachmentSource == nil && attachmentPreview == nil && attachmentDraft.errorMessage == nil &&
                !cameraAccessDenied && answerPreview == nil,
            onSwipe: { setHistoryOpen(true) }
        ))
        .overlay {
            historyOverlay
        }
        .overlay {
            if let answerPreview {
                AnswerPreviewOverlay(preview: answerPreview, close: closeAnswerPreview)
                    .transition(.opacity)
            }
        }
        .coordinateSpace(name: AnswerPreviewSpace.transcript)
        .background(KonturTheme.background.ignoresSafeArea())
        .modifier(ChatAttachmentPicker(source: $attachmentSource, draft: attachmentDraft))
        .quickLookPreview($attachmentPreview)
        .task(id: hasPhotoDraft ? selectedModel?.id : nil) {
            guard hasPhotoDraft, let selectedModel, selectedModel.photoModules == nil else { return }
            await library.loadPhotoModules(for: selectedModel)
        }
        .onChange(of: composerMention) { _, token in
            if dismissedMention != token { dismissedMention = nil }
        }
        .onChange(of: chat.currentChatID) { _, _ in
            dismissedMention = nil
            transcriptScrollPhase = .idle
            transcriptFollowsEnd = true
            attachmentDraft.discard()
            attachmentSource = nil
            attachmentPreview = nil
            answerPreview = nil
        }
        .alert("Запрос не выполнен", isPresented: Binding(
            get: { chat.errorMessage != nil },
            set: { if !$0 { chat.errorMessage = nil } }
        )) {
            Button("Закрыть", role: .cancel) { chat.errorMessage = nil }
        } message: {
            Text(chat.errorMessage ?? "")
        }
        .alert("Не удалось добавить вложение", isPresented: Binding(
            get: { attachmentDraft.errorMessage != nil },
            set: { if !$0 { attachmentDraft.errorMessage = nil } }
        )) {
            Button("Закрыть", role: .cancel) { attachmentDraft.errorMessage = nil }
        } message: {
            Text(attachmentDraft.errorMessage ?? "")
        }
        .alert("Камера недоступна", isPresented: $cameraAccessDenied) {
            Button("Открыть настройки") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Разрешите этому приложению доступ к камере в настройках iPhone.")
        }
    }

    private func openAnswerPreview(_ preview: AnswerPreview) {
        guard answerPreview == nil, !historyIsOpen else { return }
        composerFocused = false
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            answerPreview = preview
        }
    }

    private func closeAnswerPreview() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            answerPreview = nil
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            KonturIconButton(title: "Открыть список чатов", icon: "sidebar.leading") {
                setHistoryOpen(true)
            }
            .accessibilityIdentifier("openChatHistory")

            modelPicker
            KonturIconButton(title: "Новый чат", icon: "square.and.pencil", action: startChat)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
    }

    private var modelPicker: some View {
        Button {
            composerFocused = false
            modelPickerOpen = true
        } label: {
            HStack(spacing: 7) {
                Text(selectedModel?.name ?? "Выбрать модель")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(KonturTheme.accent)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .modifier(KonturPanel(cornerRadius: 15))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Выбор модели")
        .accessibilityValue(selectedModel?.name ?? "")
        .accessibilityIdentifier("modelPicker")
        .popover(isPresented: $modelPickerOpen, arrowEdge: .top) {
            ModelSelectionPopover(
                library: library,
                selectedID: selectedModel?.id,
                photoStatus: photoStatus,
                onSelect: { model in
                    selectedModelID = model.id
                    modelPickerOpen = false
                },
                onManage: { openAfterModelPicker(.models) },
                onCatalog: { openAfterModelPicker(.catalog) }
            )
            .presentationCompactAdaptation(.popover)
            .presentationBackground(KonturTheme.surface)
            .accessibilityAction(.escape) { modelPickerOpen = false }
            .onDisappear {
                guard let destination = pageAfterModelPicker else { return }
                pageAfterModelPicker = nil
                present(destination)
            }
        }
    }

    private func openAfterModelPicker(_ page: Destination) {
        pageAfterModelPicker = page
        modelPickerOpen = false
    }

    private var emptyChat: some View {
        GeometryReader { geometry in
            ScrollView {
                OrbitMark(isCompact: false)
                    .frame(width: 180, height: 154)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var transcript: some View {
        ScrollViewReader { reader in
            ScrollView {
                // The transcript needs its actual height as the live reply changes shape.
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(chat.messages) { message in
                        messageView(message)
                    }
                    Color.clear
                        .frame(height: 2)
                        .accessibilityHidden(true)
                        .id(TranscriptAnchor.end)
                }
                .padding(.horizontal, 18)
                .padding(.top, 22)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollGeometryChange(for: TranscriptViewport.self, of: TranscriptViewport.init) { previous, current in
                if transcriptScrollPhase == .interacting || transcriptScrollPhase == .decelerating {
                    transcriptFollowsEnd = current.isNearEnd
                    return
                }
                let resized = previous.contentHeight != current.contentHeight ||
                    previous.viewportHeight != current.viewportHeight || previous.endOffset != current.endOffset
                let needsRecovery = transcriptScrollPhase == .idle && current.isPastEnd
                if transcriptScrollPhase != .tracking &&
                    (needsRecovery || (transcriptFollowsEnd && resized && current.needsEndAlignment)) {
                    reader.scrollTo(TranscriptAnchor.end, anchor: .bottom)
                }
            }
            .onScrollPhaseChange { previous, phase, context in
                transcriptScrollPhase = phase
                guard phase == .idle else { return }
                let viewport = TranscriptViewport(context.geometry)
                if previous == .interacting || previous == .decelerating {
                    transcriptFollowsEnd = viewport.isNearEnd
                }
                if viewport.isPastEnd ||
                    (previous == .tracking && transcriptFollowsEnd && viewport.needsEndAlignment) {
                    reader.scrollTo(TranscriptAnchor.end, anchor: .bottom)
                }
            }
            .onChange(of: chat.messages.last(where: { $0.role == .user })?.id) { _, _ in
                transcriptFollowsEnd = true
                reader.scrollTo(TranscriptAnchor.end, anchor: .bottom)
            }
        }
    }

    @ViewBuilder
    private func messageView(_ message: ChatMessage) -> some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 6) {
                    ForEach(message.attachments) { attachment in
                        ChatAttachmentTile(
                            attachment: attachment, onPreview: { preview(attachment) },
                            photoStatus: message.usedPhotoAnalysis == true ? .enabled : .textOnly
                        )
                    }
                    if !message.text.isEmpty {
                        Text(highlightedUserText(message))
                            .textSelection(.enabled)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 11)
                            .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 18))
                            .accessibilityLabel("Вы, \(message.text)")
                    }
                }
            }
        } else {
            AssistantMessageView(
                message: message,
                isGenerating: chat.isGenerating && message.id == chat.messages.last?.id,
                openAnswerPreview: openAnswerPreview,
                previewAttachment: preview,
                openSkill: openSkill
            )
            .equatable()
        }
    }

    private func highlightedUserText(_ message: ChatMessage) -> AttributedString {
        var formatted = AttributedString(message.text)
        for match in SkillMentions.matches(in: message.text, skills: message.skills) {
            guard let stringRange = Range(match.range, in: message.text),
                  let range = Range(stringRange, in: formatted) else { continue }
            formatted[range][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = KonturTheme.accent
        }
        return formatted
    }

    private var composerMention: SkillMentions.ActiveToken? {
        guard composerFocused else { return nil }
        return SkillMentions.activeToken(in: draft, selection: composerSelection)
    }

    private func selectSkill(_ skill: ChatSkill, replacing token: SkillMentions.ActiveToken) {
        if composerEditor.insert(skill, replacing: token) {
            composerFocused = true
            // At a punctuation boundary the completed token remains under the
            // caret. Close its menu until the user edits or moves the caret.
            dismissedMention = composerEditor.activeToken
        }
    }

    private func openSkill(_ name: String) {
        present(skillLibrary.skill(named: name) == nil ? .skills : .skill(name))
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let token = composerMention, token != dismissedMention {
                SkillMentionSuggestions(
                    matches: SkillMentions.suggestions(for: token.query, skills: skillLibrary.skills),
                    libraryIsEmpty: skillLibrary.skills.isEmpty,
                    onSelect: { selectSkill($0, replacing: token) },
                    onManage: { present(.skills) },
                    onDismiss: { dismissedMention = token }
                )
            }
            if let status = draftPhotoStatus, let selectedModel {
                photoNotice(status, model: selectedModel)
                    .padding(.bottom, 10)
            }
            composerPanel.layoutPriority(1)
        }
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(KonturTheme.background)
    }

    @ViewBuilder
    private func photoNotice(_ status: ChatPhotoStatus, model: InstalledModel) -> some View {
        switch status {
        case .enabled:
            Text("Анализ фото на устройстве")
                .font(.footnote)
                .foregroundStyle(KonturTheme.muted)
                .padding(.horizontal, 9)
        case .disabled:
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text("Фото выключены для этой модели")
                } icon: {
                    Image(systemName: "photo.on.rectangle")
                        .foregroundStyle(KonturTheme.accent)
                }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KonturTheme.text)
                Text("Включите модуль, чтобы модель увидела фото.")
                    .font(.footnote)
                    .foregroundStyle(KonturTheme.muted)
                Button("Включить изображения") {
                    library.setPhotosEnabled(true, for: model)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KonturTheme.accent)
                .frame(minHeight: 44)
                .accessibilityIdentifier("enableChatPhotos")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(KonturPanel(cornerRadius: 18))
        case .download, .downloading, .unknown, .unavailable:
            Button {
                present(.models)
            } label: {
                Label(
                    status == .download ? "Скачать модуль для фото" : "Проверить модуль в «Моделях»",
                    systemImage: "photo.on.rectangle"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(KonturTheme.accent)
                .frame(minHeight: 44)
            }
            .padding(.horizontal, 9)
        case .textOnly:
            Button {
                composerFocused = false
                modelPickerOpen = true
            } label: {
                Label("Выбрать модель для анализа фото", systemImage: "photo.on.rectangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KonturTheme.accent)
                    .frame(minHeight: 44)
            }
            .padding(.horizontal, 9)
        case .checking:
            EmptyView()
        }
    }

    private var composerPanel: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !attachmentDraft.attachments.isEmpty || attachmentDraft.isImporting {
                composerAttachments
            }
            HStack(alignment: .bottom, spacing: 7) {
                attachmentMenu
                ZStack(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text("Сообщение")
                            .font(.body)
                            .foregroundStyle(KonturTheme.muted)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    SkillComposerTextView(
                        text: $draft, selection: $composerSelection,
                        isFocused: $composerFocused, skills: skillLibrary.skills,
                        editor: composerEditor
                    )
                    .frame(maxWidth: .infinity)
                }
                .padding(.vertical, 11)

                if chat.isGenerating {
                    composerButton(title: "Остановить ответ", icon: "stop.fill", enabled: true) {
                        chat.stop()
                    }
                } else {
                    composerButton(title: "Отправить", icon: "arrow.up", enabled: canSendDraft) {
                        send()
                    }
                }
            }
            .padding(.horizontal, 7)
        }
        .padding(.vertical, 7)
        .modifier(KonturPanel(cornerRadius: 23))
    }

    private func clearDraft() {
        draft = ""
        composerSelection = NSRange(location: 0, length: 0)
        dismissedMention = nil
    }

    private var composerAttachments: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(attachmentDraft.attachments) { attachment in
                    ChatAttachmentTile(
                        attachment: attachment,
                        onPreview: { preview(attachment) },
                        onRemove: { attachmentDraft.remove(attachment) },
                        photoStatus: draftPhotoStatus
                    )
                }
                if attachmentDraft.isImporting {
                    ProgressView("Добавление…")
                        .font(.caption)
                        .tint(KonturTheme.accent)
                        .padding(.horizontal, 8)
                        .accessibilityIdentifier("chatAttachmentImporting")
                }
            }
            .padding(.horizontal, 7)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollIndicators(.hidden)
    }

    private var attachmentMenu: some View {
        Menu {
            Button("Файлы", systemImage: "folder") { chooseAttachmentSource(.files) }
                .accessibilityIdentifier("attachChatFiles")
            Button("Фото и видео", systemImage: "photo.on.rectangle") { chooseAttachmentSource(.photos) }
                .accessibilityIdentifier("attachChatPhotos")
            Button("Камера", systemImage: "camera") { chooseAttachmentSource(.camera) }
                .disabled(!ChatAttachmentCamera.isAvailable)
                .accessibilityIdentifier("attachChatCamera")
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(KonturTheme.muted)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(attachmentDraft.isImporting)
        .accessibilityLabel("Добавить вложение")
        .accessibilityIdentifier("chatAttachmentsMenu")
    }

    private func chooseAttachmentSource(_ source: ChatAttachmentSource) {
        composerFocused = false
        guard source == .camera else {
            attachmentSource = source
            return
        }

        let chatID = chat.currentChatID
        Task {
            let allowed = await ChatAttachmentCamera.canCapture()
            guard chatID == chat.currentChatID, presentedPage == nil, !historyIsOpen else { return }
            if allowed {
                attachmentSource = .camera
            } else {
                cameraAccessDenied = true
            }
        }
    }

    private func preview(_ attachment: ChatAttachment) {
        composerFocused = false
        attachmentPreview = attachment.fileURL
    }

    private func composerButton(title: String, icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .bold))
                .frame(width: 44, height: 44)
                .foregroundStyle(enabled ? KonturTheme.accentInk : KonturTheme.muted)
                .background(enabled ? KonturTheme.accent : KonturTheme.raised, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
    }

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSendDraft: Bool {
        !attachmentDraft.isImporting && draftPhotoStatus != .disabled
            && (!trimmedDraft.isEmpty || !attachmentDraft.attachments.isEmpty)
    }

    private func send() {
        guard canSendDraft else { return }
        let selected = selectedModel
        if !trimmedDraft.isEmpty, selected == nil,
           !ChatToolRunner.canRunLaTeXWithoutModel(
               request: trimmedDraft, attachments: attachmentDraft.attachments,
               skills: SkillMentions.resolve(in: trimmedDraft, skills: skillLibrary.skills)
           ) {
            present(.models)
            return
        }
        if chat.send(trimmedDraft, attachments: attachmentDraft.attachments, using: selected) {
            clearDraft()
            attachmentDraft.didSend()
            composerFocused = false
        }
    }

    private func present(_ page: Destination) {
        composerFocused = false
        setHistoryOpen(false)
        presentedPage = page
    }

    private var historyOverlay: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                if historyIsOpen {
                    Button {
                        setHistoryOpen(false)
                    } label: {
                        Color.black.opacity(0.55)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                    .transition(.opacity)

                    ChatHistoryDrawer(
                        sessions: chat.history,
                        currentID: chat.currentChatID,
                        onClose: { setHistoryOpen(false) },
                        onNew: startChat,
                        onOpen: selectChat,
                        onDelete: deleteChat,
                        onModels: { present(.models) },
                        onSkills: { present(.skills) },
                        onTools: { present(.tools) },
                        onSettings: { present(.settings) }
                    )
                    .frame(width: min(350, geometry.size.width * 0.86))
                    .transition(.move(edge: .leading))
                    .zIndex(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .allowsHitTesting(historyIsOpen)
    }

    private func setHistoryOpen(_ isOpen: Bool) {
        guard historyIsOpen != isOpen else { return }
        if isOpen { composerFocused = false }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
            historyIsOpen = isOpen
        }
    }

    private func startChat() {
        chat.newChat()
        clearDraft()
        composerFocused = false
        setHistoryOpen(false)
    }

    private func selectChat(_ id: UUID) {
        if id != chat.currentChatID {
            chat.openChat(id)
            clearDraft()
        }
        setHistoryOpen(false)
    }

    private func deleteChat(_ id: UUID) {
        if id == chat.currentChatID { clearDraft() }
        chat.deleteChat(id)
    }
}

private struct ChatHistoryEdgeSwipe: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let onSwipe: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = context.coordinator
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        if recognizer.isEnabled != isEnabled {
            recognizer.isEnabled = isEnabled
        }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        guard isEnabled, recognizer.state == .ended else { return }
        let movement = recognizer.translation(in: recognizer.view?.window)
        if movement.x >= 28 && movement.x >= abs(movement.y) {
            onSwipe()
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window = touch.window else { return false }
            let distanceFromEdge = touch.location(in: window).x - window.bounds.minX
            return (0...32).contains(distanceFromEdge)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view?.window)
            return velocity.x > 0 && abs(velocity.y) <= velocity.x * 1.2
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer.view is UIScrollView
        }
    }
}

private struct ModelSelectionPopover: View {
    @ObservedObject var library: ModelLibrary
    let selectedID: String?
    let photoStatus: (InstalledModel) -> ChatPhotoStatus
    let onSelect: (InstalledModel) -> Void
    let onManage: () -> Void
    let onCatalog: () -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            contents.fixedSize(horizontal: false, vertical: true)
            ScrollViewReader { proxy in
                ScrollView { contents }
                    .onAppear {
                        if let selectedID { proxy.scrollTo(selectedID) }
                    }
            }
        }
        .frame(width: 272)
        .frame(maxHeight: 440)
        .foregroundStyle(KonturTheme.text)
    }

    private var contents: some View {
        let models = library.installed
        return VStack(alignment: .leading, spacing: 4) {
            if !models.isEmpty {
                Text("На устройстве")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(KonturTheme.muted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(models) { model in
                    modelRow(model)
                        .id(model.id)
                        .task(id: model.id) {
                            if model.photoModules == nil {
                                await library.loadPhotoModules(for: model)
                            }
                        }
                }
                Divider().overlay(KonturTheme.line)
                    .padding(.vertical, 4)
            }
            actionRow("Управление моделями", icon: "square.stack", action: onManage)
            actionRow("Поиск на Hugging Face", icon: "magnifyingglass", action: onCatalog)
        }
        .padding(10)
    }

    private func modelRow(_ model: InstalledModel) -> some View {
        let isSelected = model.id == selectedID
        let status = photoStatus(model)
        return Button {
            onSelect(model)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(status.title)
                        .font(.caption)
                        .foregroundStyle(status.color)
                }
                Spacer(minLength: 0)
                if status == .enabled {
                    Image(systemName: "photo.on.rectangle")
                        .foregroundStyle(KonturTheme.accent)
                        .accessibilityHidden(true)
                }
            }
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 55, alignment: .leading)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(KonturTheme.accent, lineWidth: 1.5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("modelPickerItem")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func actionRow(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
