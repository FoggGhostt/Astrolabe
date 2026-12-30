import Foundation

enum TelegramState: Equatable {
    case disconnected, connecting, phone, password(hint: String), email, ready, loggingOut
    case code(destination: String, length: Int, resendAt: Date?)
    case emailCode(destination: String, length: Int)
}

struct TelegramFolder: Identifiable, Equatable {
    let id: Int
    let title: String
}

struct TelegramHistory {
    let text: String
    let coverage: String
}

enum TelegramReplyRequest: Equatable {
    case latest
    case id(Int64)
}

extension TelegramMessagePreview {
    var replyLabel: String {
        let timestamp = date.formatted(date: .numeric, time: .shortened)
        return "Ответ на сообщение \(id) · \(timestamp)\n\(text)"
    }
}

enum TelegramMessageParts {
    static func split(_ text: String, limit: Int = 4096) throws -> [String] {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TelegramError("Модель не подготовила текст сообщения.")
        }
        var result: [String] = []
        var start = text.startIndex
        while start < text.endIndex {
            var end = start
            var size = 0
            var paragraph: String.Index?
            var space: String.Index?
            while end < text.endIndex {
                let character = text[end]
                let length = character.utf16.count
                if size + length > limit { break }
                size += length
                text.formIndex(after: &end)
                if size >= limit / 2 {
                    if character.isNewline { paragraph = end }
                    if character.isWhitespace { space = end }
                }
            }
            guard end != start else { throw TelegramError("Не удалось разделить сообщение по границам символов.") }
            let boundary = end == text.endIndex ? end : (paragraph ?? space ?? end)
            let part = String(text[start..<boundary])
            if !part.allSatisfy(\.isWhitespace) { result.append(part) }
            start = boundary
        }
        return result
    }
}

struct TelegramChat: Identifiable, Hashable {
    enum Kind { case privateChat, group, channel }

    let id: Int64
    let title: String
    let kind: Kind
    let archived: Bool
    let folderIDs: Set<Int>
    let isSavedMessages: Bool
    let photoID: Int?
    let lastMessage: TelegramMessagePreview?

    var displayName: String {
        if isSavedMessages { return "Избранное" }
        return title.isEmpty ? "Чат \(id)" : title
    }
}

extension TelegramChat {
    // Resolve only within the granted chats. A Telegram title may itself contain words
    // such as "группа", so an exact title has priority over descriptive labels.
    static func resolve(_ query: String, among allowed: [Self], request: String = "") throws -> Self {
        let name = normalized(query)
        let referenced = mentioned(in: request, among: allowed)
        let candidates = referenced.isEmpty ? allowed : referenced
        if let id = Int64(name) {
            guard let chat = candidates.first(where: { $0.id == id }) else { throw missingChat }
            return chat
        }
        let exact = candidates.filter { normalized($0.displayName) == name }
        if !exact.isEmpty { return try unique(exact) }

        let described = candidates.filter { chat in
            let title = normalized(chat.displayName)
            let descriptions: [String]
            switch chat.kind {
            case .privateChat: descriptions = ["личный чат", "контакт", "контакту"]
            case .group: descriptions = ["группа", "группе", "группу"]
            case .channel: descriptions = ["канал", "каналу"]
            }
            return descriptions.contains { name == "\($0) \(title)" || name == "\(title) \($0)" }
        }
        if !described.isEmpty { return try unique(described) }
        return try unique(referenced)
    }

    static func mentioned(in request: String, among allowed: [Self]) -> [Self] {
        let text = normalized(request)
        guard !text.isEmpty else { return [] }
        let matches = allowed.filter { chat in
            if chat.isSavedMessages, text.range(of: #"\bизбранн(?:ом|ого|ое)\b"#, options: .regularExpression) != nil {
                return true
            }
            let title = normalized(chat.displayName)
            guard !title.isEmpty else { return false }
            let escaped = NSRegularExpression.escapedPattern(for: title)
            return text.range(of: #"(?<![\p{L}\p{N}_])"# + escaped + #"(?![\p{L}\p{N}_])"#,
                              options: .regularExpression) != nil
        }
        if !matches.isEmpty { return matches }
        // A group with a multi-emoji title is often referred to by its first emoji.
        return allowed.filter { chat in
            guard chat.kind == .group, let first = chat.title.first,
                  first.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) else { return false }
            return text.contains("группе \(first)") || text.contains("группы \(first)")
        }
    }

    static func recipient(in request: String, among allowed: [Self]) throws -> Self? {
        // Only an ID in the address, before the message body, can select a chat.
        let addressEnd = request.range(of: #"\b(?:текст|text)\b|[«“"\n]"#, options: [.regularExpression, .caseInsensitive])
        let address = request[..<(addressEnd?.lowerBound ?? request.endIndex)]
        if let match = address.range(of: #"\b(?:чат\w*|групп\w*|канал\w*|chat|group|channel|telegram|телеграм\w*|тг)\s+ID\s*[:=]?\s*-?\d+\b"#,
                                     options: [.regularExpression, .caseInsensitive]),
           let id = address[match].range(of: #"-?\d+"#, options: .regularExpression) {
            return try resolve(String(address[id]), among: allowed)
        }
        let matches = mentioned(in: request, among: allowed)
        if matches.count == 1 { return matches[0] }
        guard !matches.isEmpty else { return nil }
        let text = normalized(request)
        let qualified = matches.filter { chat in
            let title = normalized(chat.displayName)
            switch chat.kind {
            case .privateChat: return text.contains("\(title) личный чат") || text.contains("контакту \(title)")
            case .group: return text.contains("группе \(title)") || text.contains("группу \(title)")
            case .channel: return text.contains("канал \(title)") || text.contains("каналу \(title)")
            }
        }
        return try unique(qualified.isEmpty ? matches : qualified)
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "«»\"“”'")))
            .lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static var missingChat: TelegramError {
        TelegramError("Чат не найден среди разрешённых. Проверьте название и доступ.")
    }

    private static func unique(_ matches: [Self]) throws -> Self {
        guard let chat = matches.first else { throw missingChat }
        guard matches.count == 1 else {
            throw TelegramError("Подходят несколько чатов. Уточните ID получателя из списка Telegram.")
        }
        return chat
    }
}

struct TelegramMessagePreview: Hashable {
    struct Topic: Hashable {
        private let type: String
        private let key: String
        private let id: Int64

        init?(_ data: TelegramJSON) {
            type = data.type
            switch type {
            case "messageTopicForum": key = "forum_topic_id"
            case "messageTopicThread": key = "message_thread_id"
            case "messageTopicDirectMessages": key = "direct_messages_chat_topic_id"
            case "messageTopicSavedMessages": key = "saved_messages_topic_id"
            default: return nil
            }
            id = data.id(key)
            guard id != 0 else { return nil }
        }

        var json: TelegramJSON { ["@type": type, key: id] }
    }

    let id: Int64
    let chatID: Int64
    let topic: Topic?
    let date: Date
    private let editDate: Int
    let outgoing: Bool
    let text: String

    init?(message: TelegramJSON) {
        guard !message.isEmpty else { return nil }
        id = message.id()
        chatID = message.id("chat_id")
        topic = Topic(message.object("topic_id"))
        date = Date(timeIntervalSince1970: TimeInterval(message.integer("date")))
        editDate = message.integer("edit_date")
        outgoing = message["is_outgoing"] as? Bool == true
        text = Self.preview(message.object("content"))
    }

    private init(original: Self, content: TelegramJSON) {
        id = original.id
        chatID = original.chatID
        topic = original.topic
        date = original.date
        editDate = original.editDate
        outgoing = original.outgoing
        text = Self.preview(content)
    }

    func edited(_ content: TelegramJSON) -> Self {
        Self(original: self, content: content)
    }

    private static func preview(_ content: TelegramJSON) -> String {
        let body = content.object("text").string("text")
        let caption = content.object("caption").string("text")
        let label: String
        switch content.type {
        case "messageText": label = body
        case "messagePhoto": label = "Фото"
        case "messageVideo": label = "Видео"
        case "messageVideoNote": label = "Видеосообщение"
        case "messageVoiceNote": label = "Голосовое сообщение"
        case "messageAudio": label = "Аудио"
        case "messageDocument": label = "Файл"
        case "messageAnimation": label = "GIF"
        case "messageSticker": label = "Стикер"
        case "messageLocation", "messageVenue": label = "Геопозиция"
        case "messageContact": label = "Контакт"
        case "messageCall": label = "Звонок"
        case "messagePoll": label = "Опрос"
        case "messageAnimatedEmoji", "messageDice": label = content.string("emoji")
        default: label = "Сообщение"
        }
        let value = caption.isEmpty ? label : "\(label) · \(caption)"
        return String(value.prefix(200)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

enum TelegramAccess: Equatable, Codable {
    case all
    case selected(Set<Int64>)

    func contains(_ id: Int64) -> Bool {
        switch self {
        case .all: true
        case .selected(let ids): ids.contains(id)
        }
    }
}

struct TelegramError: LocalizedError {
    let errorDescription: String?
    let code: Int?

    init(_ message: String, code: Int? = nil) {
        errorDescription = message
        self.code = code
    }

    init(code: Int, message: String) {
        switch message {
        case "API_ID_INVALID", "API_ID_PUBLISHED_FLOOD": self.init("Проверьте API ID и API Hash приложения Telegram.")
        case "PHONE_NUMBER_INVALID": self.init("Проверьте номер телефона и код страны.")
        case "PHONE_CODE_INVALID", "EMAIL_CODE_INVALID": self.init("Код не подошёл. Проверьте его и введите снова.")
        case "PHONE_CODE_EXPIRED": self.init("Срок действия кода истёк. Запросите новый код.")
        case "PASSWORD_HASH_INVALID": self.init("Неверный облачный пароль Telegram.")
        case "EMAIL_INVALID": self.init("Проверьте адрес электронной почты.")
        case "CHAT_WRITE_FORBIDDEN", "CHAT_ADMIN_REQUIRED", "USER_BANNED_IN_CHANNEL":
            self.init("У аккаунта нет права отправлять сообщения в этот чат.")
        default:
            if code == 429 {
                self.init("Telegram ограничил частоту запросов. Попробуйте позже.")
            } else {
                self.init("Telegram не выполнил запрос (код \(code)).", code: code)
            }
        }
    }
}

typealias TelegramJSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    var type: String { self["@type"] as? String ?? "" }
    func object(_ key: String) -> TelegramJSON { self[key] as? TelegramJSON ?? [:] }
    func objects(_ key: String) -> [TelegramJSON] { self[key] as? [TelegramJSON] ?? [] }
    func string(_ key: String) -> String { self[key] as? String ?? "" }
    func integer(_ key: String) -> Int { self[key] as? Int ?? 0 }
    func id(_ key: String = "id") -> Int64 { self[key] as? Int64 ?? 0 }
}
