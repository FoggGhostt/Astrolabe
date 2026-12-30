import Foundation

enum TelegramSearch {
    static func query(in request: String) -> String? {
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        let scope = #"\b(?:telegram|телеграм\w*|тг|во\s+всех\s+доступных\s+чатах)\b"#
        let command = #"\b(?:найди(?:те)?|поищи(?:те)?|ищи(?:те)?|поискать|search|find)\b"#
        let quotes = #"«[^»\n]+»|“[^”\n]+”|"[^"\n]+"|„[^“\n]+“"#
        let instructions = request.replacingOccurrences(of: quotes, with: " ", options: .regularExpression)
        let forbidden = #"\b(?:не\s+(?:ищи\w*|поищи\w*|найди\w*|искать)|без\s+(?:поиска|telegram|телеграм\w*|тг)|отправь\w*|ответь\w*|перешли\w*|пошли\w*|опубликуй\w*|send|reply|publish|в\s+(?:интернет\w*|гугл\w*|google))\b"#
        guard instructions.range(of: scope, options: options) != nil,
              instructions.range(of: command, options: options) != nil,
              let verb = request.range(of: command, options: options),
              instructions.range(of: forbidden, options: options) == nil,
              instructions.range(of: #"^\s*(?:как|почему|объясни|расскажи|how|why)\b"#, options: options) == nil else {
            return nil
        }

        let tail = String(request[verb.upperBound...])
        let messages = #"\b(?:сообщени\w*|упоминани\w*|переписк\w*|совпадени\w*|messages?)\b"#
        let marker = #"\b(?:про|о|об|по\s+теме|на\s+тему|с(?:о)?\s+(?:текстом|фразой|словом|ключевым\s+словом)|содержащ\w*|где\s+(?:писали|обсуждали)|about|containing)\b"#
        let text = tail.replacingOccurrences(
            of: #"\b(?:чат[аеу]?|групп[еуы]|канал[аеу]?)\s+(?:"# + quotes + ")", with: " ", options: options
        )
        if let quoted = text.range(of: quotes, options: .regularExpression) {
            let phrase = text[quoted].dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
            return phrase.isEmpty ? nil : phrase
        }
        let subject = text.range(of: marker, options: options).map { String(text[$0.upperBound...]) } ?? text

        let period = #"\s+(?:за\s+)?(?:вчера|сегодня|позавчера|последни[ех]\s+\d+\s+(?:дн\w*|час\w*|минут\w*)|(?:с\s+)?\d{1,4}(?:\s+(?:по|до)\s+\d{1,2}|[./:\-]|\s+(?:числ\w*|января|февраля|марта|апреля|мая|июня|июля|августа|сентября|октября|ноября|декабря)))"#
        let suffix = #"\s+(?:(?:в|по)\s+(?:telegram|телеграм\w*|тг|чат\w*|групп\w*|канал\w*)|во\s+всех\s+чатах|и\s+(?:покажи|сделай|составь|подготовь|сохрани)\w*)\b"#
        let prefix = #"\b(?:во\s+всех\s+(?:доступных\s+)?чатах|(?:в|по)\s+(?:telegram|телеграм\w*|тг)|все|всех|последни[ех]\s+\d+\s+сообщени\w*)\b"#
        let normalized = subject.replacingOccurrences(of: prefix + "|" + messages, with: " ", options: options)
            .replacingOccurrences(of: #"^\s*(?:за\s+)?(?:вчера|сегодня|позавчера)\b"#, with: " ", options: options)
        let end = normalized.range(of: period + "|" + suffix, options: options)?.lowerBound ?? normalized.endIndex
        let result = normalized[..<end].trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,:!?")))
        guard !result.isEmpty, result.range(of: #"^(?:чат\w*|групп\w*|канал\w*|последн\w*|по\s+id|в\s+чат\w*)\b"#,
                                            options: options) == nil else { return nil }
        return result
    }

    private struct Hit {
        let date: Date
        let messageID: Int64
        let chat: TelegramChat
        let text: String
    }

    @MainActor
    static func search(query: String, chats: [TelegramChat], period: DateInterval?, limit: Int?,
                       request: (String, TelegramJSON) async throws -> TelegramJSON) async throws -> TelegramHistory {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TelegramError("Укажите текст для поиска в Telegram.")
        }
        guard !chats.isEmpty else { throw TelegramError("Выберите доступные чаты Telegram.") }
        let count = min(limit ?? 1000, 1000)
        guard count > 0 else { throw TelegramError("Укажите положительное число сообщений.") }
        var hits: [Hit] = []
        var truncated = false
        for chat in chats {
            var cursor: Int64 = 0
            var seen = Set<Int64>()
            var matches = 0
            repeat {
                try Task.checkCancellation()
                let page = try await request("searchChatMessages", [
                    "chat_id": chat.id, "query": query, "from_message_id": cursor, "offset": 0, "limit": 100
                ])
                try Task.checkCancellation()
                let next = page.id("next_from_message_id")
                guard next == 0 || cursor == 0 || next < cursor else {
                    throw TelegramError("Telegram повторил страницу поиска. Уточните запрос.")
                }
                cursor = next
                for item in page.objects("messages") {
                    let id = item.id()
                    guard item.id("chat_id") == chat.id, id != 0 else {
                        throw TelegramError("Telegram вернул некорректный результат поиска.")
                    }
                    guard seen.insert(id).inserted else { continue }
                    let date = Date(timeIntervalSince1970: TimeInterval(item.integer("date")))
                    if let period {
                        if date >= period.end { continue }
                        if date < period.start { cursor = 0; break }
                    }
                    if matches == count { truncated = true; cursor = 0; break }
                    let content = item.object("content")
                    let body = content.object(content.type == "messageText" ? "text" : "caption").string("text")
                    let sender = item.object("sender_id")
                    let senderID = sender.id(sender.type == "messageSenderUser" ? "user_id" : "chat_id")
                    let author = item["is_outgoing"] as? Bool == true ? "Я" : "ID \(senderID)"
                    hits.append(Hit(date: date, messageID: id, chat: chat, text: "\(author): \(body.isEmpty ? "[Без текста]" : body)"))
                    matches += 1
                }
            } while cursor != 0
            if hits.count > count {
                truncated = true
                hits.sort(by: earlier)
                hits.removeFirst(hits.count - count)
            }
        }
        guard !hits.isEmpty else {
            let message = "В выбранных чатах совпадений нет."
            return TelegramHistory(text: message, coverage: message)
        }
        hits.sort(by: earlier)
        var coverage = "Найдено сообщений: \(hits.count) · Чатов: \(Set(hits.map(\.chat.id)).count)"
        if truncated { coverage += " · Показаны последние \(count) совпадений" }
        let lines = hits.map { hit in
            "\(hit.date.formatted(date: .numeric, time: .shortened)) · \(hit.chat.displayName) (ID \(hit.chat.id)) · сообщение ID \(hit.messageID) · \(hit.text)"
        }
        return TelegramHistory(text: coverage + "\n" + lines.joined(separator: "\n"), coverage: coverage)
    }

    private static func earlier(_ a: Hit, _ b: Hit) -> Bool {
        (a.date, a.chat.id, a.messageID) < (b.date, b.chat.id, b.messageID)
    }
}
