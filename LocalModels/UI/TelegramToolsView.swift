import SwiftUI

struct TelegramIcon: View {
    var body: some View {
        Image(systemName: "paperplane.fill")
            .font(.system(size: 19))
            .foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .background(Color(red: 0.16, green: 0.62, blue: 0.87), in: Circle())
    }
}

struct TelegramButtonLabel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.headline)
            .foregroundStyle(KonturTheme.accentInk)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(KonturTheme.accent, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct TelegramDetailsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                TelegramIcon()
                Text("Telegram").font(.title2.bold())
                Spacer()
                KonturIconButton(title: "Закрыть", icon: "xmark") { dismiss() }
            }
            Text("Чтение и отправка сообщений")
                .foregroundStyle(KonturTheme.muted)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Период").font(.headline)
                    Text("«Прочитай Telegram в Избранном за вчера с 09:00 до 11:30»")
                    Text("«Что обсуждали в Telegram в группе Проект с 12 по 15 декабря?»")
                    Text("Время местное. Последний день включён целиком. «До 11:30» исключает эту минуту, «по 11:30» включает её.")
                        .foregroundStyle(KonturTheme.muted)
                    Text("Поиск").font(.headline)
                    Text("«Найди в Telegram сообщения про релиз за вчера»")
                    Text("Telegram ищет по фразе в разрешённых чатах. Чтобы сузить поиск, укажите название чата.")
                        .foregroundStyle(KonturTheme.muted)
                    Text("Ответ").font(.headline)
                    Text("«Ответь на последнее сообщение в Telegram в Избранном текстом „Спасибо!“»")
                    Text("Можно указать ID сообщения из результатов поиска. Для цитаты начните строку с >.")
                        .foregroundStyle(KonturTheme.muted)
                    Text(verbatim: "**жирный**  *курсив*  __подчёркнутый__\n~~зачёркнутый~~  ||спойлер||  `код`\n[название](https://example.com)")
                }
                .font(.subheadline)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 18))
            }
            Button { dismiss() } label: {
                Text("Закрыть").modifier(TelegramButtonLabel())
            }
        }
        .padding(18)
        .foregroundStyle(KonturTheme.text)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(KonturTheme.surface)
    }
}

private struct TelegramPage: ViewModifier {
    let title: String

    func body(content: Content) -> some View {
        ScrollView {
            content
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(KonturTheme.background.ignoresSafeArea())
        .modifier(KonturNavigationBar(title: title))
    }
}

private extension TelegramFormattedText {
    var preview: AttributedString {
        var result = AttributedString(text)
        for entity in entities {
            let range = NSRange(location: entity.integer("offset"), length: entity.integer("length"))
            guard let bounds = Range(range, in: result) else { continue }
            switch entity.object("type").type {
            case "textEntityTypeBold": result[bounds][AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self] = .stronglyEmphasized
            case "textEntityTypeItalic":
                let key = AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self
                result[bounds][key] = (result[bounds][key] ?? []).union(.emphasized)
            case "textEntityTypeStrikethrough": result[bounds][AttributeScopes.SwiftUIAttributes.StrikethroughStyleAttribute.self] = .single
            case "textEntityTypeUnderline": result[bounds][AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] = .single
            case "textEntityTypeCode", "textEntityTypePre", "textEntityTypePreCode":
                result[bounds][AttributeScopes.SwiftUIAttributes.FontAttribute.self] = .body.monospaced()
            case "textEntityTypeBlockQuote": result[bounds][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = KonturTheme.muted
            case "textEntityTypeSpoiler": result[bounds][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = KonturTheme.surface
            case "textEntityTypeTextUrl": result[bounds][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = KonturTheme.accent
            default: break
            }
        }
        return result
    }
}

struct TelegramSendView: View {
    let draft: TelegramDraft

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Text(draft.parts.count == 1 ? "Проверьте получателя и текст сообщения перед отправкой в Telegram."
                     : "Проверьте получателя и все части. Они будут отправлены по порядку отдельными сообщениями.")
                    .foregroundStyle(KonturTheme.muted)
                VStack(alignment: .leading, spacing: 6) {
                    Text(draft.chat.displayName).font(.headline)
                    Text("\(draft.chat.kind.label) · ID \(draft.chat.id)")
                        .font(.subheadline)
                        .foregroundStyle(KonturTheme.muted)
                    if let original = draft.replyTo {
                        Text(verbatim: original.replyLabel)
                            .font(.subheadline)
                            .foregroundStyle(KonturTheme.muted)
                            .padding(.leading, 10)
                            .overlay(alignment: .leading) { Rectangle().fill(KonturTheme.accent).frame(width: 3) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .modifier(KonturPanel())
                ForEach(draft.parts.indices, id: \.self) { index in
                    Text(draft.parts.count == 1 ? "Сообщение" : "Часть \(index + 1) из \(draft.parts.count)")
                        .font(.headline)
                    let part = draft.parts[index]
                    VStack(alignment: .leading, spacing: 8) {
                        Text(part.preview)
                        ForEach(part.links.indices, id: \.self) { index in
                            Text(verbatim: part.links[index]).font(.caption).foregroundStyle(KonturTheme.muted)
                        }
                    }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .modifier(TelegramPage(title: draft.replyTo == nil ? "Отправить в чат?" : "Ответить на сообщение?"))
            .safeAreaInset(edge: .bottom) {
                VStack {
                    Button {
                        TelegramService.shared.resolveConfirmation(draft.id, send: true)
                    } label: {
                        Text(draft.parts.count == 1 ? "Отправить" : "Отправить все части")
                            .modifier(TelegramButtonLabel())
                    }
                    Button("Отменить", role: .cancel) {
                        TelegramService.shared.resolveConfirmation(draft.id, send: false)
                    }
                    .frame(minHeight: 44)
                }
                .padding(18)
                .background(KonturTheme.background)
            }
        }
        .foregroundStyle(KonturTheme.text)
        .tint(KonturTheme.accent)
    }
}

struct TelegramToolsView: View {
    @ObservedObject var service: TelegramService
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var confirmLogout = false

    var body: some View {
        NavigationStack {
            Group {
                if service.state == .ready {
                    TelegramAccountView(service: service, close: { dismiss() }) {
                        confirmLogout = true
                    }
                } else {
                    TelegramLoginView(service: service, busy: busy, run: run)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    KonturIconButton(title: "Закрыть", icon: "xmark") { dismiss() }
                }
            }
            .disabled(busy)
            .overlay {
                if busy {
                    ProgressView().padding(16).modifier(KonturPanel())
                }
            }
            .confirmationDialog("Завершить сеанс Telegram в Astrolabe?", isPresented: $confirmLogout,
                                titleVisibility: .visible) {
                Button("Отключить Telegram", role: .destructive) {
                    run { try await service.logout() }
                }
                Button("Отмена", role: .cancel) {}
            }
        }
        .foregroundStyle(KonturTheme.text)
        .tint(KonturTheme.accent)
        .task {
            do {
                try await service.start()
            } catch {
                service.error = error.localizedDescription
            }
        }
        .alert("Telegram", isPresented: Binding(
            get: { service.error != nil },
            set: { if !$0 { service.error = nil } }
        )) {
            Button("Закрыть", role: .cancel) {}
        } message: {
            Text(service.error ?? "")
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        service.error = nil
        Task {
            defer { busy = false }
            do {
                try await operation()
            } catch {
                service.error = error.localizedDescription
            }
        }
    }
}

private struct TelegramLoginView: View {
    @ObservedObject var service: TelegramService
    let busy: Bool
    let run: (@escaping @MainActor () async throws -> Void) -> Void
    @State private var value = ""
    @State private var apiID = ""
    @State private var apiHash = ""
    @State private var showPassword = false
    @State private var showInstructions = false

    private var title: String {
        switch service.state {
        case .disconnected where !service.configured: "Подключение"
        case .code: "Код Telegram"
        case .email: "Почта для входа"
        case .emailCode: "Код из письма"
        case .password: "Пароль Telegram"
        default: "Вход в Telegram"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            switch service.state {
            case .disconnected where !service.configured:
                credentials
            case .disconnected:
                submitButton("Подключиться", enabled: true) {
                    try await service.start()
                }
                changeCredentials
            case .phone:
                Text("Введите номер телефона в международном формате.")
                TextField("Номер телефона", text: $value)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                    .modifier(TelegramField())
                Text("Telegram создаст отдельный сеанс для Astrolabe. Его можно завершить в разделе «Устройства» в Telegram.")
                    .font(.subheadline)
                submitButton("Получить код", enabled: value.contains(where: \.isNumber)) {
                    try await service.submit(value.filter { $0 == "+" || $0.isNumber })
                }
                changeCredentials
            case .email:
                Text("Telegram просит указать адрес почты для входа. На него придёт код подтверждения.")
                TextField("Электронная почта", text: $value)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .modifier(TelegramField())
                submitButton("Получить код на почту", enabled: value.contains("@")) {
                    try await service.submit(value.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            case let .code(destination, length, resendAt):
                code(destination, length: length)
                Text("Используйте новый код для входа в Astrolabe. Код для сайта my.telegram.org здесь не подойдёт.")
                    .font(.subheadline)
                if let resendAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = max(0, Int(ceil(resendAt.timeIntervalSince(context.date))))
                        Button(remaining > 0 ? "Повторить через \(remaining) с" : "Отправить новый код") {
                            run { try await service.resend() }
                        }
                        .disabled(remaining > 0)
                    }
                }
                restart("Изменить номер")
            case let .emailCode(destination, length):
                code(destination, length: length)
                restart("Войти заново")
            case .password(let hint):
                Text("У вас включена двухэтапная проверка. Введите облачный пароль Telegram.")
                HStack {
                    Group {
                        if showPassword {
                            TextField("Пароль", text: $value)
                        } else {
                            SecureField("Пароль", text: $value)
                        }
                    }
                    .textContentType(.password)
                    Button { showPassword.toggle() } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                    }
                    .accessibilityLabel(showPassword ? "Скрыть пароль" : "Показать пароль")
                }
                .modifier(TelegramField())
                if !hint.isEmpty {
                    Text("Подсказка · \(hint)").font(.subheadline)
                }
                submitButton("Войти", enabled: !value.isEmpty) { try await service.submit(value) }
                restart("Войти заново")
            case .connecting, .loggingOut, .ready:
                ProgressView()
            }
        }
        .foregroundStyle(KonturTheme.muted)
        .modifier(TelegramPage(title: title))
        .sheet(isPresented: $showInstructions) {
            TelegramInstructionsView()
        }
        .onAppear { prefillPhone() }
        .onChange(of: service.state) {
            value = ""
            prefillPhone()
            showPassword = false
            if service.configured { apiHash = "" }
        }
    }

    private func prefillPhone() {
        #if DEBUG
        if service.state == .phone, value.isEmpty {
            value = ProcessInfo.processInfo.environment["ASTROLABE_TELEGRAM_TEST_PHONE"] ?? ""
        }
        #endif
    }

    private var changeCredentials: some View {
        Button("Изменить API ID и API Hash") {
            run { try await service.changeCredentials() }
        }
    }

    private var credentials: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Укажите API ID и API Hash своего приложения Telegram. Эти данные можно получить в разделе API development tools.")
            Button("Как получить API ID и API Hash?") { showInstructions = true }
                .font(.headline)
            TextField("API ID", text: $apiID)
                .keyboardType(.numberPad)
                .modifier(TelegramField())
            SecureField("API Hash", text: $apiHash)
                .modifier(TelegramField())
            submitButton("Продолжить", enabled: Int(apiID) != nil && !apiHash.isEmpty) {
                try await service.connect(apiID: apiID, apiHash: apiHash.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    private func code(_ destination: String, length: Int) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(destination)
            TelegramCodeField(code: $value, length: length, busy: busy)
            submitButton("Продолжить", enabled: !value.isEmpty && (length <= 0 || value.count == length)) {
                try await service.submit(value)
            }
        }
    }

    private func submitButton(_ title: String, enabled: Bool,
                              operation: @escaping @MainActor () async throws -> Void) -> some View {
        Button {
            run(operation)
        } label: {
            Text(title).modifier(TelegramButtonLabel())
        }
        .disabled(!enabled || busy)
        .opacity(enabled ? 1 : 0.45)
    }

    private func restart(_ title: String) -> some View {
        Button(title) { run { try await service.logout() } }
    }
}

private struct TelegramInstructionsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Text("1. Откройте my.telegram.org и введите номер телефона. Введите на сайте код из служебного сообщения Telegram.")
                Text("2. Откройте API development tools. Если приложение уже создано, переходите к шагу 4.")
                Text("3. Для нового приложения укажите App title — Astrolabe, Short name — astrolabeios, Platform — iOS. Добавьте описание и нажмите Create application.")
                Text("4. Скопируйте App api_id и App api_hash в соответствующие поля Astrolabe. Храните API Hash в секрете.")
                Text("5. Введите номер телефона в Astrolabe. Для нового сеанса Telegram пришлёт отдельный код.")
                Link(destination: URL(string: "https://my.telegram.org/apps")!) {
                    Text("Открыть my.telegram.org").modifier(TelegramButtonLabel())
                }
            }
            .modifier(TelegramPage(title: "Данные Telegram"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    KonturIconButton(title: "Закрыть", icon: "xmark") { dismiss() }
                }
            }
        }
        .foregroundStyle(KonturTheme.text)
        .tint(KonturTheme.accent)
    }
}

private struct TelegramField: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .foregroundStyle(KonturTheme.text)
            .padding(.horizontal, 16)
            .frame(minHeight: 60)
            .modifier(KonturPanel())
    }
}

private struct TelegramCodeField: View {
    @Binding var code: String
    let length: Int
    let busy: Bool
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Код подтверждения", text: $code)
            .textContentType(.oneTimeCode)
            .keyboardType(length > 0 ? .numberPad : .default)
            .focused($focused)
            .font(.title2.monospacedDigit())
            .multilineTextAlignment(.center)
            .modifier(TelegramField())
            .onChange(of: code) {
                guard length > 0 else { return }
                let limited = String(code.filter(\.isNumber).prefix(length))
                if limited != code { code = limited }
            }
            .task(id: busy) {
                guard !busy else { return }
                await Task.yield()
                if !Task.isCancelled { focused = true }
            }
    }
}

private struct TelegramAccountView: View {
    @ObservedObject var service: TelegramService
    let close: () -> Void
    let disconnect: () -> Void
    @State private var loading = false
    @State private var loadFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Выберите, с какими чатами сможет работать агент.")
                .foregroundStyle(KonturTheme.muted)
            HStack {
                TelegramIcon()
                Text(service.account).font(.headline)
                Spacer()
            }
            .padding(16)
            .modifier(KonturPanel())
            if loading {
                ProgressView("Загрузка чатов…")
            } else if loadFailed {
                Button("Повторить загрузку") { Task { await loadChats() } }
            } else {
                accessOptions
            }
            Button("Отключить Telegram", role: .destructive, action: disconnect)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, minHeight: 44)
            Button("Позже", action: close)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .modifier(TelegramPage(title: "Telegram подключён"))
        .task { await loadChats() }
    }

    private var accessOptions: some View {
        VStack(alignment: .leading, spacing: 16) {
            NavigationLink {
                TelegramAccessView(service: service, access: .all, close: close)
            } label: {
                Text("Полный доступ").modifier(TelegramButtonLabel())
            }
            Text("Все личные чаты, группы и каналы, включая архив.")
                .font(.subheadline)
                .foregroundStyle(KonturTheme.muted)
            NavigationLink {
                TelegramChatPicker(service: service, close: close)
            } label: {
                Text("Выбрать чаты")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 14))
            }
            if let saved = service.chats.first(where: \.isSavedMessages) {
                NavigationLink {
                    TelegramAccessView(service: service, access: .selected([saved.id]), close: close)
                } label: {
                    Label("Только «Избранное»", systemImage: "bookmark")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
    }

    private func loadChats() async {
        loading = true
        defer { loading = false }
        do {
            try await service.refreshChats()
            loadFailed = false
        } catch is CancellationError {
            return
        } catch {
            loadFailed = true
            service.error = error.localizedDescription
        }
    }
}

private extension TelegramChat.Kind {
    var label: String {
        switch self {
        case .privateChat: "Личный чат"
        case .group: "Группа"
        case .channel: "Канал"
        }
    }

}

private struct TelegramChatRow: View {
    let chat: TelegramChat
    let selected: Bool
    @State private var avatar: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            if let avatar {
                Image(uiImage: avatar)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 46, height: 46)
                    .clipShape(Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: chat.displayName)
                    .font(.headline)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(chat.kind.label + (chat.archived ? " · Архив" : ""))
                    if let message = chat.lastMessage {
                        Spacer(minLength: 0)
                        if Calendar.current.isDateInToday(message.date) {
                            Text(message.date, style: .time)
                        } else {
                            Text(message.date, format: .dateTime.day().month(.abbreviated))
                        }
                    }
                }
                    .font(.caption)
                    .foregroundStyle(KonturTheme.muted)
                if let message = chat.lastMessage {
                    Text(verbatim: (message.outgoing ? "Вы: " : "") + message.text)
                        .font(.subheadline)
                        .foregroundStyle(KonturTheme.muted)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(selected ? KonturTheme.accent : KonturTheme.muted)
        }
        .padding(14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: chat.photoID) {
            avatar = nil
            guard chat.photoID != nil,
                  let data = try? await TelegramService.shared.avatarData(for: chat),
                  !Task.isCancelled else { return }
            avatar = UIImage(data: data)
        }
    }
}

private struct TelegramChatPicker: View {
    private enum Scope: Hashable {
        case all, archive, folder(Int)
    }

    @ObservedObject var service: TelegramService
    let close: () -> Void
    @State private var selected = Set<Int64>()
    @State private var search = ""
    @State private var scope = Scope.all
    @State private var kind: TelegramChat.Kind?
    @State private var initialized = false

    private var scopeTitle: String {
        switch scope {
        case .all: "Все папки"
        case .archive: "Архив"
        case .folder(let id): service.folders.first { $0.id == id }?.title ?? "Папка"
        }
    }

    private var visibleChats: [TelegramChat] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return service.chats.filter { chat in
            guard kind == nil || kind == chat.kind else { return false }
            guard query.isEmpty || chat.displayName.localizedCaseInsensitiveContains(query) else { return false }
            switch scope {
            case .all: return true
            case .archive: return chat.archived
            case .folder(let id): return chat.folderIDs.contains(id)
            }
        }
    }

    var body: some View {
        let visible = visibleChats
        let ids = Set(visible.map(\.id))
        let allSelected = ids.isSubset(of: selected)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(KonturTheme.muted)
                TextField("Поиск по чатам", text: $search)
                    .autocorrectionDisabled()
            }
            .padding(12)
            .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 14))

            Menu {
                Picker("Папка", selection: $scope) {
                    Label("Все папки", systemImage: "folder").tag(Scope.all)
                    Label("Архив", systemImage: "archivebox").tag(Scope.archive)
                    ForEach(service.folders) { folder in
                        Text(folder.title).tag(Scope.folder(folder.id))
                    }
                }
            } label: {
                HStack {
                    Label(scopeTitle, systemImage: scope == .archive ? "archivebox" : "folder")
                    Spacer()
                    Image(systemName: "chevron.down")
                }
                .font(.headline)
                .padding(12)
                .modifier(KonturPanel(cornerRadius: 14))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filter("Все", nil)
                    filter("Личные", .privateChat)
                    filter("Группы", .group)
                    filter("Каналы", .channel)
                }
            }

            if visible.isEmpty {
                Text("Чаты не найдены").foregroundStyle(KonturTheme.muted)
            } else {
                Button(allSelected ? "Снять выбор в списке" : "Выбрать все в списке") {
                    if allSelected {
                        selected.subtract(ids)
                    } else {
                        selected.formUnion(ids)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 40)
                LazyVStack(spacing: 0) {
                    ForEach(visible) { chat in
                        Button {
                            if selected.contains(chat.id) {
                                selected.remove(chat.id)
                            } else {
                                selected.insert(chat.id)
                            }
                        } label: {
                            TelegramChatRow(chat: chat, selected: selected.contains(chat.id))
                        }
                        .buttonStyle(.plain)
                        if chat.id != visible.last?.id {
                            Divider().padding(.horizontal, 14)
                        }
                    }
                }
                .modifier(KonturPanel())
            }
        }
        .modifier(TelegramPage(title: "Выбор чатов"))
        .safeAreaInset(edge: .bottom) {
            NavigationLink {
                TelegramAccessView(service: service, access: .selected(selected), close: close)
            } label: {
                Text("Продолжить · \(selected.count)").modifier(TelegramButtonLabel())
            }
            .disabled(selected.isEmpty)
            .opacity(selected.isEmpty ? 0.45 : 1)
            .padding(18)
            .frame(maxWidth: 720)
            .background(KonturTheme.background)
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if case .selected(let ids) = service.access {
                selected = ids.intersection(service.chats.map(\.id))
            }
        }
    }

    private func filter(_ title: String, _ option: TelegramChat.Kind?) -> some View {
        Button(title) { kind = option }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(kind == option ? KonturTheme.accentInk : KonturTheme.text)
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(kind == option ? KonturTheme.accent : KonturTheme.raised, in: RoundedRectangle(cornerRadius: 14))
            .accessibilityAddTraits(kind == option ? .isSelected : [])
    }
}

private struct TelegramAccessView: View {
    @ObservedObject var service: TelegramService
    let access: TelegramAccess
    let close: () -> Void
    @State private var consent = false

    private var full: Bool { access == .all }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Агент сможет читать и отправлять сообщения в доступных чатах.")
                .foregroundStyle(KonturTheme.muted)
            if case .selected(let ids) = access {
                LazyVStack(spacing: 0) {
                    ForEach(service.chats.filter { ids.contains($0.id) }) { chat in
                        TelegramChatRow(chat: chat, selected: true)
                    }
                }
                .modifier(KonturPanel())
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    Label("Все личные чаты", systemImage: "person")
                    Label("Все группы", systemImage: "person.2")
                    Label("Все каналы", systemImage: "megaphone")
                    Label("Включая архив", systemImage: "archivebox")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(KonturPanel())
            }
            Text("Отправка сообщений").font(.title3.bold())
            Text("Подтверждение отправки можно изменить в разделе «Настройки → Telegram». В каналах нужны права на публикацию.")
                .font(.subheadline)
                .foregroundStyle(KonturTheme.muted)
            Toggle("У меня есть согласие участников на обработку сообщений в этих чатах локальной моделью.", isOn: $consent)
                .font(.subheadline)
                .padding(16)
                .modifier(KonturPanel())
            Button {
                do {
                    try service.setAccess(access)
                    close()
                } catch {
                    service.error = error.localizedDescription
                }
            } label: {
                Text(full ? "Разрешить полный доступ" : "Включить инструмент")
                    .modifier(TelegramButtonLabel())
            }
            .disabled(!consent)
            .opacity(consent ? 1 : 0.45)
        }
        .modifier(TelegramPage(title: full ? "Полный доступ" : "Выбранные чаты"))
    }
}
