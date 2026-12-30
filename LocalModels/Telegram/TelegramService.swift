import Combine
import Foundation

@MainActor
final class TelegramService: ObservableObject {
    static let shared = TelegramService()

    @Published private(set) var state: TelegramState = .disconnected
    @Published private(set) var chats: [TelegramChat] = []
    @Published private(set) var folders: [TelegramFolder] = []
    @Published private(set) var access: TelegramAccess?
    @Published private(set) var account = ""
    @Published private(set) var configured = false
    @Published var error: String?
    @Published private(set) var confirmation: TelegramDraft?

    private let accessKey = "telegram.access"
    private var client: TelegramClient?
    private var accountID: Int64 = 0
    private var directory: [Int64: TelegramChat] = [:]
    private var pendingConfirmation: CheckedContinuation<Bool, Never>?
    private var loadingChats = false
    private var visibleIDs = Set<Int64>()

    private struct Grant: Codable {
        let userID: Int64
        let access: TelegramAccess
    }

    private init() {
        configured = (try? TelegramCredentials.load()) != nil
        if let data = UserDefaults.standard.data(forKey: accessKey),
           let grant = try? JSONDecoder().decode(Grant.self, from: data), configured {
            access = grant.access
            accountID = grant.userID
        } else {
            if ChatToolPreferences.shared.isEnabled(.telegram) {
                ChatToolPreferences.shared.setEnabled(false, for: .telegram)
            }
        }
    }

    func connect(apiID: String, apiHash: String) async throws {
        guard client == nil else { return }
        _ = try TelegramCredentials.save(apiID: apiID, apiHash: apiHash)
        configured = true
        try await start()
    }

    func changeCredentials() async throws {
        guard state == .phone || state == .disconnected else { return }
        if let client {
            state = .loggingOut
            do {
                _ = try await client.request("close")
            } catch {
                if self.client === client {
                    state = .phone
                    throw error
                }
            }
        }
        configured = false
    }

    func start() async throws {
        guard client == nil, let credentials = try TelegramCredentials.load() else { return }
        state = .connecting
        let client = TelegramClient()
        self.client = client
        client.onUpdate = { [weak self] update in self?.handle(update) }
        do {
            let path = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
                .appendingPathComponent("Telegram", isDirectory: true)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            var sessionDirectory = path
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try sessionDirectory.setResourceValues(values)
            let parameters: TelegramJSON = [
                "database_directory": path.path,
                "database_encryption_key": credentials.databaseKey.base64EncodedString(),
                "use_file_database": false, "use_chat_info_database": false,
                "use_message_database": false, "use_secret_chats": false,
                "api_id": credentials.apiID, "api_hash": credentials.apiHash,
                "system_language_code": "ru", "device_model": "iPhone",
                "system_version": ProcessInfo.processInfo.operatingSystemVersionString,
                "application_version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
            ]
            _ = try await client.request("setTdlibParameters", parameters)
            if state == .connecting {
                let status = try await client.request("getAuthorizationState")
                handle(["@type": "updateAuthorizationState", "authorization_state": status])
            }
        } catch {
            if self.client === client {
                self.client = nil
                state = .disconnected
                client.onUpdate = nil
                Task { _ = try? await client.request("close") }
            }
            throw error
        }
    }

    func submit(_ value: String) async throws {
        guard let client, !value.isEmpty else { throw TelegramError("Заполните поле.") }
        switch state {
        case .phone:
            let phone = value.hasPrefix("+") ? value : "+" + value
            _ = try await client.request("setAuthenticationPhoneNumber", ["phone_number": phone])
        case .email:
            _ = try await client.request("setAuthenticationEmailAddress", ["email_address": value])
        case .code:
            _ = try await client.request("checkAuthenticationCode", ["code": value])
        case .emailCode:
            _ = try await client.request("checkAuthenticationEmailCode",
                                         ["code": ["@type": "emailAddressAuthenticationCode", "code": value]])
        case .password:
            _ = try await client.request("checkAuthenticationPassword", ["password": value])
        default:
            throw TelegramError("Дождитесь следующего шага входа.")
        }
    }

    func resend() async throws {
        guard let client, case .code(_, _, let date?) = state, date <= Date() else { return }
        _ = try await client.request("resendAuthenticationCode", ["reason": ["@type": "resendCodeReasonUserRequest"]])
    }

    func logout() async throws {
        guard let client else { return }
        let previous = state
        state = .loggingOut
        cancelConfirmation()
        do {
            _ = try await client.request("logOut")
        } catch {
            if self.client === client, state == .loggingOut {
                state = previous
                throw error
            }
        }
    }

    private func revokeAccess() {
        ChatToolPreferences.shared.setEnabled(false, for: .telegram)
        ChatToolPreferences.shared.confirmTelegramSend = true
        UserDefaults.standard.removeObject(forKey: accessKey)
        access = nil
        accountID = 0
        cancelConfirmation()
    }

    private func handle(_ update: TelegramJSON) {
        switch update.type {
        case "updateChatFolders":
            folders = update.objects("chat_folders").map { folder in
                let name = folder.object("name")
                let title = name.object("text").string("text")
                return TelegramFolder(id: folder.integer("id"), title: title.isEmpty ? name.string("text") : title)
            }
        case "updateNewChat", "updateChatPosition", "updateChatLastMessage", "updateChatDraftMessage",
             "updateChatTitle", "updateChatPhoto", "updateMessageContent":
            updateDirectory(update)
            if !loadingChats, !chats.isEmpty { publishChats() }
        case "updateAuthorizationState":
            let status = update.object("authorization_state")
            switch status.type {
            case "authorizationStateWaitTdlibParameters": return
            case "authorizationStateWaitPhoneNumber":
                revokeAccess()
                state = .phone
            case "authorizationStateWaitCode":
                let info = status.object("code_info")
                let kind = info.object("type")
                let source = switch kind.type {
                case "authenticationCodeTypeTelegramMessage": "из служебного сообщения Telegram"
                case "authenticationCodeTypeSms": "из SMS"
                case "authenticationCodeTypeCall": "из звонка"
                case "authenticationCodeTypeMissedCall": "из последних цифр номера входящего звонка"
                default: "от Telegram"
                }
                let destination = "Введите код \(source) для номера \(info.string("phone_number"))."
                let resendAt = info.object("next_type").isEmpty ? nil : Date().addingTimeInterval(Double(info.integer("timeout")))
                state = .code(destination: destination, length: kind.integer("length"), resendAt: resendAt)
            case "authorizationStateWaitPassword": state = .password(hint: status.string("password_hint"))
            case "authorizationStateWaitEmailAddress": state = .email
            case "authorizationStateWaitEmailCode":
                let code = status.object("code_info")
                state = .emailCode(destination: "Введите код из письма на \(code.string("email_address_pattern")).",
                                   length: code.integer("length"))
            case "authorizationStateReady":
                state = .ready
            case "authorizationStateLoggingOut":
                revokeAccess()
                state = .loggingOut
            case "authorizationStateClosing": return
            case "authorizationStateClosed":
                revokeAccess()
                client = nil
                state = .disconnected
                account = ""
                chats = []
                folders = []
                directory.removeAll()
                visibleIDs.removeAll()
            default:
                error = "Для входа нужен дополнительный шаг в Telegram. Проверьте аккаунт и попробуйте снова."
                state = .loggingOut
                Task { _ = try? await client?.request("close") }
            }
        default: break
        }
    }

    func setAccess(_ access: TelegramAccess) throws {
        guard state == .ready, accountID != 0 else { throw TelegramError("Подключите аккаунт Telegram.") }
        if case .selected(let ids) = access {
            guard !ids.isEmpty, ids.isSubset(of: Set(chats.map(\.id))) else {
                throw TelegramError("Выберите доступные чаты.")
            }
        }
        let grant = Grant(userID: accountID, access: access)
        UserDefaults.standard.set(try JSONEncoder().encode(grant), forKey: accessKey)
        self.access = access
        ChatToolPreferences.shared.setEnabled(true, for: .telegram)
    }

    func refreshChats() async throws {
        guard state == .ready, let client else { throw TelegramError("Войдите в Telegram.") }
        guard !loadingChats else { throw TelegramError("Список чатов уже обновляется.") }
        loadingChats = true
        defer { loadingChats = false }
        let user = try await client.request("getMe")
        guard user.id() != 0, self.client === client else { throw TelegramError("Аккаунт Telegram недоступен.") }
        if accountID != 0, accountID != user.id() { revokeAccess() }
        accountID = user.id()
        let name = [user.string("first_name"), user.string("last_name")].filter { !$0.isEmpty }.joined(separator: " ")
        account = name.isEmpty ? "Telegram" : name
        let saved = try await client.request("createPrivateChat", ["user_id": accountID, "force": false])
        updateDirectory(["@type": "updateNewChat", "chat": saved])
        var lists: [TelegramJSON] = [["@type": "chatListMain"], ["@type": "chatListArchive"]]
        lists += folders.map { ["@type": "chatListFolder", "chat_folder_id": $0.id] }
        for list in lists {
            while true {
                try Task.checkCancellation()
                do {
                    _ = try await client.request("loadChats", ["chat_list": list, "limit": 100])
                } catch let error as TelegramError where error.code == 404 {
                    // loadChats uses 404 to signal the end of a list.
                    break
                }
            }
        }
        publishChats()
    }

    private func publishChats() {
        let updated = directory.values.filter { $0.isSavedMessages || visibleIDs.contains($0.id) }.sorted {
            if $0.isSavedMessages != $1.isSavedMessages { return $0.isSavedMessages }
            let order = $0.displayName.localizedStandardCompare($1.displayName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        if updated != chats { chats = updated }
    }

    func avatarData(for chat: TelegramChat) async throws -> Data? {
        guard let fileID = chat.photoID, let client, state == .ready else { return nil }
        let file = try await client.request("downloadFile", [
            "file_id": fileID, "priority": 1, "offset": 0, "limit": 0, "synchronous": true
        ])
        let local = file.object("local")
        let path = local.string("path")
        guard local["is_downloading_completed"] as? Bool == true, !path.isEmpty,
              self.client === client, directory[chat.id]?.photoID == fileID else { return nil }
        try Task.checkCancellation()
        return try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
    }

    private func updateDirectory(_ update: TelegramJSON) {
        let chat = update.object("chat")
        let id = chat.isEmpty ? update.id("chat_id") : chat.id()
        let old = directory[id]
        let type = chat.object("type")
        let kind: TelegramChat.Kind
        switch type.type {
        case "chatTypePrivate": kind = .privateChat
        case "chatTypeBasicGroup": kind = .group
        case "chatTypeSupergroup": kind = type["is_channel"] as? Bool == true ? .channel : .group
        default:
            guard let old else { return }
            kind = old.kind
        }
        let saved = id == accountID && kind == .privateChat
        let title: String
        if saved {
            title = "Избранное"
        } else if update.type == "updateChatTitle" {
            title = update.string("title")
        } else {
            title = old?.title ?? chat.string("title")
        }
        var archive = old?.archived ?? false
        var folderIDs = old?.folderIDs ?? []
        if update.type == "updateChatPosition" || update.type == "updateNewChat" ||
            update.type == "updateChatLastMessage" || update.type == "updateChatDraftMessage" {
            let positions: [TelegramJSON]
            if update.type == "updateChatPosition" {
                positions = [update.object("position")]
            } else {
                positions = (chat.isEmpty ? update : chat).objects("positions")
                archive = false
                folderIDs.removeAll()
                visibleIDs.remove(id)
            }
            for position in positions {
                let list = position.object("list")
                let included = String(describing: position["order"] ?? 0) != "0"
                switch list.type {
                case "chatListArchive", "chatListMain":
                    if included {
                        archive = list.type == "chatListArchive"
                        visibleIDs.insert(id)
                    } else if archive == (list.type == "chatListArchive") {
                        visibleIDs.remove(id)
                    }
                case "chatListFolder":
                    let folderID = list.integer("chat_folder_id")
                    if included { folderIDs.insert(folderID) } else { folderIDs.remove(folderID) }
                default: break
                }
            }
        }
        var photoID = old?.photoID
        if update.type == "updateNewChat" || update.type == "updateChatPhoto" {
            let photo = (chat.isEmpty ? update : chat).object("photo")
            let fileID = photo.object("small").integer("id")
            photoID = fileID > 0 ? fileID : nil
        }
        var lastMessage = old?.lastMessage
        if update.type == "updateNewChat" || update.type == "updateChatLastMessage" {
            lastMessage = TelegramMessagePreview(message: (chat.isEmpty ? update : chat).object("last_message"))
        } else if update.type == "updateMessageContent", let last = lastMessage,
                  last.id == update.id("message_id") {
            lastMessage = last.edited(update.object("new_content"))
        }
        directory[id] = TelegramChat(id: id, title: title, kind: kind, archived: archive,
                                     folderIDs: folderIDs, isSavedMessages: saved,
                                     photoID: photoID, lastMessage: lastMessage)
    }
}

@MainActor
struct TelegramDraft: Identifiable {
    let id = UUID()
    let chat: TelegramChat
    let parts: [TelegramFormattedText]
    let replyTo: TelegramMessagePreview?
}

extension TelegramFormattedText {
    var links: [String] {
        entities.map { $0.object("type").string("url") }.filter { !$0.isEmpty }
    }

    var confirmationText: String {
        ([text] + links).joined(separator: "\n")
    }
}

extension TelegramService {
    private func allowedChats() async throws -> [TelegramChat] {
        guard ChatToolPreferences.shared.isEnabled(.telegram), let grant = access else {
            throw TelegramError("Подключите Telegram в разделе «Инструменты».")
        }
        try await start()
        guard state == .ready, let client else { throw TelegramError("Войдите в Telegram в разделе «Инструменты».") }
        if chats.isEmpty { try await refreshChats() }
        guard access == grant, ChatToolPreferences.shared.isEnabled(.telegram), self.client === client else {
            throw TelegramError("Доступ к Telegram изменился. Повторите запрос.")
        }
        return chats.filter { grant.contains($0.id) }
    }

    func searchHistory(query: String, request: String, limit: Int?) async throws -> TelegramHistory {
        var scope = request
        if let match = scope.range(of: query, options: [.caseInsensitive, .backwards]) {
            scope.replaceSubrange(match, with: " ")
        }
        let period = try TelegramDateRange.parse(scope)
        let allowed = try await allowedChats()
        guard let client, let grant = access else { throw TelegramError("Сеанс Telegram завершён.") }
        let targets: [TelegramChat]
        if scope.range(of: #"\bво\s+всех\s+(?:доступных\s+)?чатах\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            targets = allowed
        } else if let chat = try TelegramChat.recipient(in: scope, among: allowed) {
            targets = [chat]
        } else if scope.range(of: #"\b(?:в|из|по)\s+(?:чат[аеу]|групп[еы]|канал[ае])\s+\S"#,
                              options: [.regularExpression, .caseInsensitive]) != nil {
            throw TelegramError("Уточните название разрешённого чата для поиска.")
        } else {
            targets = allowed
        }
        guard !targets.isEmpty else { throw TelegramError("Нет доступных чатов Telegram.") }
        let result = try await TelegramSearch.search(query: query, chats: targets, period: period, limit: limit) { method, arguments in
            try Task.checkCancellation()
            guard self.client === client, self.state == .ready, self.access == grant,
                  ChatToolPreferences.shared.isEnabled(.telegram) else {
                throw TelegramError("Доступ к Telegram изменился.")
            }
            return try await client.request(method, arguments)
        }
        guard self.client === client, state == .ready, access == grant, ChatToolPreferences.shared.isEnabled(.telegram) else {
            throw TelegramError("Доступ к Telegram изменился.")
        }
        return result
    }

    func chatHints(for request: String) async throws -> String {
        let allowed = try await allowedChats()
        let mentioned = TelegramChat.mentioned(in: request, among: allowed)
        let candidates = mentioned.isEmpty ? allowed : mentioned
        return candidates.map { "\($0.id) — \($0.displayName)" }.joined(separator: "\n")
    }

    func recipient(for request: String) async throws -> TelegramChat? {
        try TelegramChat.recipient(in: request, among: await allowedChats())
    }

    func replyTarget(for request: String, selection: TelegramReplyRequest) async throws -> TelegramMessagePreview {
        guard let chat = try await recipient(for: request) else {
            throw TelegramError("Укажите название или ID чата, в котором нужно ответить.")
        }
        guard let client, let grant = access else { throw TelegramError("Сеанс Telegram завершён.") }
        let preview = try await replyMessage(in: chat, selection: selection, client: client)
        try checkAccess(to: chat, client: client, grant: grant)
        return preview
    }

    private func replyMessage(in chat: TelegramChat, selection: TelegramReplyRequest,
                              client: TelegramClient) async throws -> TelegramMessagePreview {
        let message: TelegramJSON
        switch selection {
        case .latest:
            let history = try await client.request("getChatHistory", [
                "chat_id": chat.id, "from_message_id": 0, "offset": 0, "limit": 1, "only_local": false
            ])
            guard let last = history.objects("messages").first else {
                throw TelegramError("В чате нет сообщений для ответа.")
            }
            message = last
        case .id(let id):
            guard id > 0 else { throw TelegramError("Укажите корректный ID сообщения.") }
            do {
                message = try await client.request("getMessage", ["chat_id": chat.id, "message_id": id])
            } catch let error as TelegramError where error.code == 404 {
                throw TelegramError("Сообщение для ответа не найдено в этом чате.")
            }
            guard message.id() == id else { throw TelegramError("Telegram вернул другое сообщение.") }
        }
        guard let preview = TelegramMessagePreview(message: message), preview.id > 0,
              preview.chatID == chat.id, message.object("sending_state").isEmpty,
              message.object("topic_id").isEmpty || preview.topic != nil else {
            throw TelegramError("Невозможно определить сообщение или тему для ответа в этом чате.")
        }
        return preview
    }

    private func checkAccess(to chat: TelegramChat, client: TelegramClient, grant: TelegramAccess) throws {
        try Task.checkCancellation()
        guard self.client === client, state == .ready, access == grant, grant.contains(chat.id),
              directory[chat.id]?.title == chat.title, ChatToolPreferences.shared.isEnabled(.telegram) else {
            throw TelegramError("Доступ к Telegram изменился.")
        }
    }

    func execute(
        action: String, chat: String?, text: String?, limit: Int?, request: String = "",
        replyTo: TelegramMessagePreview? = nil,
        confirm: (@MainActor (TelegramDraft) async throws -> Bool)? = nil
    ) async throws -> String {
        if action == "read" {
            return try await readHistory(chat: chat, limit: limit, request: request).text
        }
        let allowed = try await allowedChats()
        guard let client, let grant = access else { throw TelegramError("Сеанс Telegram завершён.") }
        if action == "list" {
            return allowed.map { "\($0.displayName) · ID \($0.id)" }.joined(separator: "\n")
        }
        guard let query = chat?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
            throw TelegramError("Укажите название или ID чата.")
        }
        let target = try TelegramChat.resolve(query, among: allowed, request: request)
        switch action {
        case "send":
            if let replyTo {
                guard replyTo.chatID == target.id,
                      try TelegramChat.recipient(in: request, among: allowed)?.id == target.id else {
                    throw TelegramError("Укажите чат, которому принадлежит сообщение для ответа.")
                }
            }
            let parts = try TelegramFormattedText.split(text ?? "")
            if ChatToolPreferences.shared.confirmTelegramSend {
                let draft = TelegramDraft(chat: target, parts: parts, replyTo: replyTo)
                let approved = try await (confirm ?? self.confirm)(draft)
                guard approved else { return "Отправка отменена." }
            }
            if let replyTo {
                try checkAccess(to: target, client: client, grant: grant)
                let current = try await replyMessage(in: target, selection: .id(replyTo.id), client: client)
                guard current == replyTo else {
                    throw TelegramError("Сообщение изменилось. Повторите запрос для ответа.")
                }
                try checkAccess(to: target, client: client, grant: grant)
                let properties = try await client.request("getMessageProperties", [
                    "chat_id": target.id, "message_id": replyTo.id
                ])
                guard properties["can_be_replied"] as? Bool == true else {
                    throw TelegramError("Telegram не разрешает ответить на это сообщение.")
                }
            }
            for (index, part) in parts.enumerated() {
                do {
                    try checkAccess(to: target, client: client, grant: grant)
                    try await client.sendText(chatID: target.id, text: part,
                                              replyTo: index == 0 ? replyTo : nil, topic: replyTo?.topic)
                } catch {
                    if index == 0 { throw error }
                    throw TelegramError("Отправлено \(index) из \(parts.count). \(error.localizedDescription)")
                }
            }
            if parts.count > 1 { return "Отправлено в «\(target.displayName)» · \(parts.count) из \(parts.count)." }
            return "Сообщение отправлено в «\(target.displayName)»."
        default: throw TelegramError("Неизвестное действие Telegram.")
        }
    }

    func readHistory(chat: String?, limit: Int?, request: String) async throws -> TelegramHistory {
        let period = try TelegramDateRange.parse(request)
        let allowed = try await allowedChats()
        guard let client, let grant = access else { throw TelegramError("Сеанс Telegram завершён.") }
        let target: TelegramChat
        if let addressed = try TelegramChat.recipient(in: request, among: allowed) {
            target = addressed
        } else {
            target = try TelegramChat.resolve(chat ?? "", among: allowed, request: request)
        }
        let allMessages = request.range(of: #"\b(?:все\s+сообщения|всю\s+(?:историю|переписку)|all\s+messages)\b"#,
                                        options: [.regularExpression, .caseInsensitive]) != nil
        let count = allMessages ? nil : limit
        let result = try await history(client: client, chat: target, count: count, period: period)
        guard access == grant, ChatToolPreferences.shared.isEnabled(.telegram), self.client === client else {
            throw TelegramError("Доступ к Telegram изменился.")
        }
        return result
    }

    private func history(client: TelegramClient, chat: TelegramChat, count: Int?,
                         period: DateInterval?) async throws -> TelegramHistory {
        var lines: [String] = []
        var newest: Date?
        var oldest: Date?
        var cursor: Int64 = 0
        var authors: [Int64: String] = [:]
        if let period {
            // TDLib returns the last message at or before this second, including the anchor itself.
            let end = min(Int(period.end.timeIntervalSince1970.rounded(.up)) - 1, Int(Int32.max))
            guard end >= 0 else {
                return TelegramHistory(text: "За указанный период сообщений нет.", coverage: "Нет сообщений")
            }
            do {
                let anchor = try await client.request("getChatMessageByDate", ["chat_id": chat.id, "date": end])
                cursor = anchor.id()
                guard cursor != 0 else { throw TelegramError("Telegram не вернул начало истории за указанный период.") }
            } catch let error as TelegramError where error.code == 404 {
                return TelegramHistory(text: "За указанный период сообщений нет.", coverage: "Нет сообщений")
            }
        }

        var finished = false
        while !finished {
            try Task.checkCancellation()
            guard self.client === client, access?.contains(chat.id) == true,
                  ChatToolPreferences.shared.isEnabled(.telegram) else {
                throw TelegramError("Доступ к Telegram изменился.")
            }
            // 100 is TDLib's page size. A short page does not mean the history has ended.
            let response = try await client.request("getChatHistory", [
                "chat_id": chat.id, "from_message_id": cursor, "offset": 0, "limit": 100, "only_local": false
            ])
            let batch = response.objects("messages").filter { cursor == 0 || $0.id() < cursor || (lines.isEmpty && $0.id() == cursor) }
            guard let last = batch.last else { break }
            cursor = last.id()
            for message in batch {
                let date = Date(timeIntervalSince1970: TimeInterval(message.integer("date")))
                if let period {
                    if date >= period.end { continue }
                    if date < period.start { finished = true; break }
                }
                let content = message.object("content")
                let body = content.object(content.type == "messageText" ? "text" : "caption").string("text")
                let sender = message.object("sender_id")
                let id = sender.id(sender.type == "messageSenderUser" ? "user_id" : "chat_id")
                let author: String
                if message["is_outgoing"] as? Bool == true {
                    author = "Я"
                } else if let cached = authors[id] {
                    author = cached
                } else {
                    var name = "ID \(id)"
                    if sender.type == "messageSenderUser", let user = try? await client.request("getUser", ["user_id": id]) {
                        let display = [user.string("first_name"), user.string("last_name")].filter { !$0.isEmpty }.joined(separator: " ")
                        if !display.isEmpty { name = "\(display) (ID \(id))" }
                    }
                    authors[id] = name
                    author = name
                }
                if newest == nil { newest = date }
                oldest = date
                lines.append("\(date.formatted(date: .numeric, time: .shortened)) · ID сообщения \(message.id()) · \(author): \(body.isEmpty ? "[Без текста]" : body)")
                if lines.count == count { finished = true; break }
            }
        }
        guard let oldest, let newest else {
            return TelegramHistory(text: period == nil ? "В чате нет сообщений." : "За указанный период сообщений нет.",
                                   coverage: "Нет сообщений")
        }
        let sameDay = Calendar.current.isDate(oldest, inSameDayAs: newest)
        let first = oldest.formatted(date: .numeric, time: .shortened)
        let last = newest.formatted(date: sameDay ? .omitted : .numeric, time: .shortened)
        let coverage = "\(lines.count) сообщ. · \(first) – \(last)"
        return TelegramHistory(text: coverage + "\n" + lines.reversed().joined(separator: "\n"), coverage: coverage)
    }

    private func confirm(_ draft: TelegramDraft) async throws -> Bool {
        guard pendingConfirmation == nil else { throw TelegramError("Сначала завершите предыдущую отправку.") }
        try Task.checkCancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pendingConfirmation = continuation
                confirmation = draft
            }
        } onCancel: {
            Task { @MainActor in
                if self.confirmation?.id == draft.id { self.cancelConfirmation() }
            }
        }
    }

    func resolveConfirmation(_ id: UUID, send: Bool) {
        guard confirmation?.id == id else { return }
        confirmation = nil
        pendingConfirmation?.resume(returning: send)
        pendingConfirmation = nil
    }

    func cancelConfirmation() {
        if let id = confirmation?.id { resolveConfirmation(id, send: false) }
    }
}
