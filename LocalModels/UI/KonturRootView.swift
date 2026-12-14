import SwiftUI

struct KonturRootView: View {
    @ObservedObject var chat: ChatStore
    @ObservedObject var library: ModelLibrary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("selectedModelID") private var selectedModelID = ""
    @State private var draft = ""
    @State private var presentedSheet: Sheet?
    @State private var historyIsOpen = false
    @State private var transcriptPosition = ScrollPosition(edge: .bottom)
    @State private var transcriptScrollPhase = ScrollPhase.idle
    @State private var transcriptFollowsEnd = true
    @FocusState private var composerFocused: Bool

    private enum Sheet: String, Identifiable {
        case models
        case catalog
        case settings

        var id: String { rawValue }
    }

    private var selectedModel: InstalledModel? {
        library.installed.first { $0.id == selectedModelID } ?? library.installed.first
    }

    private var toolbarModelName: String? {
        chat.messages.isEmpty ? nil : selectedModel?.name
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().overlay(KonturTheme.line)
            if chat.messages.isEmpty {
                emptyChat
            } else {
                transcript
            }
            composer
        }
        .allowsHitTesting(!historyIsOpen)
        .accessibilityHidden(historyIsOpen)
        .overlay {
            historyOverlay
        }
        .foregroundStyle(KonturTheme.text)
        .background(KonturTheme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(KonturTheme.accent)
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case .models, .catalog:
                ModelsSheet(
                    library: library,
                    selectedModelID: selectedModel?.id,
                    startsInCatalog: sheet == .catalog,
                    onSelect: { selectedModelID = $0.id }
                )
            case .settings:
                SettingsView()
            }
        }
        .alert("Запрос не выполнен", isPresented: Binding(
            get: { chat.errorMessage != nil },
            set: { if !$0 { chat.errorMessage = nil } }
        )) {
            Button("Закрыть", role: .cancel) { chat.errorMessage = nil }
        } message: {
            Text(chat.errorMessage ?? "")
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            KonturIconButton(title: "Открыть список чатов", icon: "sidebar.leading") {
                setHistoryOpen(true)
            }
            .accessibilityIdentifier("openChatHistory")

            Button {
                present(.models)
            } label: {
                OrbitMark(isCompact: true)
                    .frame(width: 44, height: 44)
                    .modifier(KonturPanel(cornerRadius: 15))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Модели")

            Menu {
                if !library.installed.isEmpty {
                    Section("На устройстве") {
                        ForEach(library.installed) { model in
                            Button {
                                selectedModelID = model.id
                            } label: {
                                if model.id == selectedModel?.id {
                                    Label(model.name, systemImage: "checkmark")
                                } else {
                                    Text(model.name)
                                }
                            }
                        }
                    }
                }
                Button {
                    present(.models)
                } label: {
                    Label("Управление моделями", systemImage: "square.stack")
                }
                Button {
                    present(.catalog)
                } label: {
                    Label("Поиск на Hugging Face", systemImage: "magnifyingglass")
                }
            } label: {
                if let toolbarModelName {
                    HStack(spacing: 7) {
                        Text(toolbarModelName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(KonturTheme.text)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(KonturTheme.accent)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                } else {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(KonturTheme.accent)
                        .frame(width: 44, height: 44)
                        .modifier(KonturPanel(cornerRadius: 15))
                        .contentShape(Rectangle())
                }
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("Выбор модели")
            .accessibilityValue(toolbarModelName ?? "")

            if toolbarModelName == nil {
                Spacer(minLength: 0)
            }

            KonturIconButton(title: "Новый чат", icon: "square.and.pencil", action: startChat)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                ForEach(chat.messages) { message in
                    messageView(message)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 22)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollPosition($transcriptPosition)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(transcriptFollowsEnd ? .bottom : nil, for: .sizeChanges)
        .onScrollGeometryChange(for: Bool.self, of: Self.isNearEnd) { _, nearEnd in
            if transcriptScrollPhase == .interacting || transcriptScrollPhase == .decelerating {
                transcriptFollowsEnd = nearEnd
            }
        }
        .onScrollPhaseChange { previous, phase, context in
            transcriptScrollPhase = phase
            if phase == .idle && (previous == .interacting || previous == .decelerating) {
                transcriptFollowsEnd = Self.isNearEnd(context.geometry)
            }
        }
        .onChange(of: chat.messages.last?.id) { _, _ in
            transcriptFollowsEnd = true
            transcriptPosition.scrollTo(edge: .bottom)
        }
    }

    private static func isNearEnd(_ geometry: ScrollGeometry) -> Bool {
        geometry.visibleRect.maxY + 56 >= geometry.contentSize.height
    }

    @ViewBuilder
    private func messageView(_ message: ChatMessage) -> some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 48)
                Text(message.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 11)
                    .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 18))
            }
            .accessibilityLabel("Вы, \(message.text)")
        } else {
            AssistantMessageView(
                message: message,
                isGenerating: chat.isGenerating && message.id == chat.messages.last?.id
            )
            .equatable()
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(
                "Сообщение",
                text: $draft,
                prompt: Text("Сообщение").foregroundColor(KonturTheme.muted),
                axis: .vertical
            )
                .foregroundStyle(KonturTheme.text)
                .focused($composerFocused)
                .lineLimit(1...5)
                .padding(.vertical, 11)
                .accessibilityIdentifier("chatInput")

            if chat.isGenerating {
                composerButton(title: "Остановить ответ", icon: "stop.fill", enabled: true) {
                    chat.stop()
                }
            } else {
                composerButton(title: "Отправить", icon: "arrow.up", enabled: !trimmedDraft.isEmpty) {
                    send()
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .padding(.vertical, 7)
        .modifier(KonturPanel(cornerRadius: 23))
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(KonturTheme.background)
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

    private func send() {
        guard !trimmedDraft.isEmpty else { return }
        guard let selectedModel else {
            present(.models)
            return
        }
        chat.send(trimmedDraft, using: selectedModel)
        if chat.isGenerating {
            draft = ""
            composerFocused = false
        }
    }

    private func present(_ sheet: Sheet) {
        composerFocused = false
        setHistoryOpen(false)
        presentedSheet = sheet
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
        draft = ""
        composerFocused = false
        setHistoryOpen(false)
    }

    private func selectChat(_ id: UUID) {
        if id != chat.currentChatID {
            chat.openChat(id)
            draft = ""
        }
        setHistoryOpen(false)
    }

    private func deleteChat(_ id: UUID) {
        if id == chat.currentChatID { draft = "" }
        chat.deleteChat(id)
    }
}
