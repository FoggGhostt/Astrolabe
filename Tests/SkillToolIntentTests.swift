import Foundation

// Minimal transport stub for the standalone test: the real GGUF runtime is not loaded.
struct LlamaMessage {
    struct Attachment {
        let name: String
        let text: String?
        let usesFullContext: Bool
    }

    let role: String
    let content: String
    var attachments: [Attachment] = []
}

@main
struct SkillToolIntentTests {
    static func main() throws {
        let enabled = ChatTool.allCases
        let positive = [
            "Создай скилл «Заметки к релизу» (@release-notes), который собирает короткие заметки.",
            "Напиши новый скилл для проверки кода.",
            "Пожалуйста, создай локальный скилл.",
            "Создай, пожалуйста, локальный скилл.",
            "Сделай мне скилл для работы с PDF.",
            "Можешь создать скилл для поиска в интернете?",
            "Сохрани этот текст как скилл.",
            "Create a reusable skill for reviewing code.",
            "Please write a new skill named release-notes.",
            "Could you make me a skill for generating PDF files?",
            "Can you please create a skill for release notes?",
            "Use write_skill to save these instructions.",
            "Создай SKILL.md с инструкцией для модели.",
            "@code-review @writing Создай скилл для проверки документа."
        ]
        for request in positive {
            guard case .writeSkill = route(request, enabled: enabled) else {
                throw TestFailure("Explicit creation was not routed to write_skill: \(request)")
            }
            guard case .unavailable(.writeSkill) = route(request, enabled: []) else {
                throw TestFailure("Disabled write_skill was not reported for: \(request)")
            }
        }

        let ordinary = [
            "@release-notes подготовь заметки к релизу.",
            "Используй скилл @release-notes.",
            "Создай отчёт @release-notes.",
            "Объясни, как создать новый скилл.",
            "Расскажи о write_skill и как он работает.",
            "Напиши инструкцию для скилла, не создавая файл.",
            "Не создавай скилл, просто объясни идею.",
            "Напиши скилл, но не сохраняй.",
            "How do I create a skill?",
            "Explain how to create a skill.",
            "Use the existing skill @release-notes.",
            "Write a skill invocation example.",
            "Create a skill, but do not save it.",
        ]
        for request in ordinary {
            switch route(request, enabled: enabled) {
            case .writeSkill, .unavailable(.writeSkill):
                throw TestFailure("Creation was incorrectly offered: \(request)")
            case .classify(let tools):
                try expect(!tools.contains(.writeSkill), "Classifier gained write access for: \(request)")
            default:
                break
            }
        }
        guard case .latexPDF = route("Создай PDF из LaTeX", enabled: enabled) else {
            throw TestFailure("Ordinary PDF creation no longer routes correctly")
        }
        guard case .writeSkill = route("Создай скилл для генерации PDF из LaTeX", enabled: enabled) else {
            throw TestFailure("PDF keyword overrode explicit skill creation")
        }
        guard case .search(let query) = route("Погугли примеры скиллов", enabled: enabled), query == "примеры скиллов" else {
            throw TestFailure("Ordinary Google search no longer routes correctly")
        }
        try checkSkillToolRouting(enabled: enabled)
        try checkTelegramRouting(enabled: enabled)
        try checkFileRouting(enabled: enabled)
        try checkNativeRouting(enabled: enabled)
        try checkTelegramDates()
        try checkTelegramRecipients()
        try checkTelegramMessageParts()
        let photoQuestion = "Что изображено на фото?"
        let photoTurn = LlamaMessage(role: "user", content: photoQuestion)
        guard case .classify(let tools) = ChatToolIntent.route(
            request: photoQuestion, messages: [photoTurn], enabled: enabled, hasPhoto: true
        ), tools.isEmpty else {
            throw TestFailure("A photo question reached the text-only tool classifier")
        }
        guard case .search = ChatToolIntent.route(
            request: "Погугли примеры скиллов", messages: [photoTurn], enabled: enabled, hasPhoto: true
        ) else {
            throw TestFailure("A previous photo suppressed an explicit search request")
        }

        try expect(ChatToolIntent.requestedSkillName(in: positive[0]) == "release-notes", "Parenthesized alias was lost")
        try expect(ChatToolIntent.requestedSkillName(in: "Создай скилл с именем @Release-Notes") == "release-notes", "Explicit name should normalize")
        try expect(ChatToolIntent.requestedSkillName(in: "Create a skill named release-notes") == "release-notes", "English alias was lost")
        try expect(ChatToolIntent.requestedSkillName(in: "Создай скилл на основе @existing") == nil, "Reference confused with a new name")
        try expect(ChatToolIntent.requestedSkillName(in: "Create a skill about reading a file with name report.txt") == nil, "A file name was confused with the skill name")
        try expect(ChatToolIntent.requestedSkillName(in: "Создай скилл (@invalid-)") == "invalid-", "An invalid requested alias was silently shortened")

        let payload = #"{"tool":"write_skill","name":"release-notes","title":"Заметки к релизу","description":"Собирает краткие заметки о новой версии из списка изменений.","instructions":"Сгруппируй изменения по темам и подготовь заметки к релизу."}"#
        let example = try JSONDecoder().decode(SkillWriteRequest.self, from: Data(payload.utf8))
        let skill = try example.skill(requestedName: nil).validated()
        try expect(skill.name == "release-notes" && !skill.instructions.isEmpty, "Valid tool request did not produce a skill")
        try expect(example.skill(requestedName: "explicit-name").name == "explicit-name", "Model can override the explicitly requested name")
        let authoringRequest = "Create a skill named @hello-world that always replies Hello."
        let authoringPrompt = SkillWriteRequest.creationPrompt(request: authoringRequest, requestedName: "hello-world", customDescription: nil)
        try expect(authoringPrompt.hasPrefix("User request:\n" + authoringRequest), "Authoring prompt lost the actual request")
        try expect(authoringPrompt.contains("The JSON name must be hello-world."), "Prompt lost the explicit name")
        try expect(!authoringPrompt.contains("release-notes"), "An unrelated concrete example biased the skill writer")
        let customizedPrompt = SkillWriteRequest.creationPrompt(request: authoringRequest, requestedName: nil, customDescription: "Include test examples.")
        try expect(customizedPrompt.contains("Include test examples.") && customizedPrompt.contains("at most 64 characters"), "Custom tool instructions or name rules were lost")
        let escaped = ##"{"tool":"write_skill","name":"markdown-test","title":"Markdown","description":"Test","instructions":"# Заголовок\n\n- \"цитата\"\n```swift\nlet value = 2\n```"}"##
        let markdown = try JSONDecoder().decode(SkillWriteRequest.self, from: Data(escaped.utf8)).skill(requestedName: nil).validated()
        try expect(markdown.instructions.contains("\n```swift\n") && markdown.instructions.contains("\"цитата\""), "Multiline Markdown was not preserved")
        try expectDecodingFailure(#"{"tool":"none","name":"a","title":"x","description":"x","instructions":"x"}"#)
        try expectDecodingFailure(#"{"tool":"write_skill","name":"name","title":"x","description":"x"}"#)
        try expectDecodingFailure(#"{"tool":"write_skill","name":"name","title":"x","description":"x","instructions":"unfinished"#)
        try expectDecodingFailure(#"{"tool":"write_skill","name":"name","title":"x","description":"x","instructions":42}"#)
        do {
            _ = try example.skill(requestedName: "invalid_slug").validated()
            throw TestFailure("Invalid explicit alias bypassed library validation")
        } catch SkillLibraryError.invalidName {}

        print("SkillToolIntentTests passed (\(positive.count) creation cases, \(ordinary.count) ordinary cases, route and payload checks).")
    }

    private static func checkTelegramMessageParts() throws {
        let paragraph = String(repeating: "История. ", count: 390) + "\n"
        let body = paragraph + String(repeating: "👨‍👩‍👧‍👦", count: 520) + "Конец."
        let parts = try TelegramMessageParts.split(body)
        try expect(parts.count > 1 && parts.allSatisfy { $0.utf16.count <= 4096 }, "Oversized Telegram part")
        try expect(parts.joined() == body && parts.first == paragraph, "Split lost text or broke a paragraph")
        let exact = try TelegramMessageParts.split(String(repeating: "а", count: 4096))
        try expect(exact.count == 1, "The exact Telegram limit should fit in one message")
        let longWord = String(repeating: "а", count: 8193)
        let split = try TelegramMessageParts.split(longWord)
        try expect(split.count == 3 && split.joined() == longWord, "Text without spaces should split safely")
        let marked = try TelegramFormattedText.split("😀 **важно**\n> Цитата\n[ссылка](https://example.com)")
        try expect(marked.first?.text == "😀 важно\nЦитата\nссылка", "Markdown markers leaked into the message")
        let entities = marked.first?.entities ?? []
        try expect(entities.map { $0.object("type").type } == ["textEntityTypeBold", "textEntityTypeBlockQuote", "textEntityTypeTextUrl"],
                   "Missing Telegram formatting")
        try expect(entities.first?.integer("offset") == 3 && entities.first?.integer("length") == 5,
                   "Entity offsets must use UTF-16")
        let many = try TelegramFormattedText.split("**" + longWord + "**")
        try expect(many.count == 3 && many.allSatisfy { $0.entities.first?.integer("length") == $0.text.utf16.count },
                   "Formatting was lost across parts")
    }

    private static func checkFileRouting(enabled: [ChatTool]) throws {
        let create = [
            "Создай файл с планом", "Сохрани ответ в «план.md»", "Запиши в файл заметку",
            "Напиши python-скрипт и сохрани в hello.py", "Напиши текст в файл", "Используй write_file",
            "Save the summary as notes.txt", "Create a file", "Write to report.csv",
            "Сохрани в папку приложения", "Сохрани ответ как «Мой план.md»", "Use `write_file`"
        ]
        let append = ["Допиши строку в notes.txt", "Добавь в файл «дневник.md» запись", "Append this to log.txt",
                      "Добавь в конец отчёта.md раздел", "@report Допиши в файл отчет.md"]
        try expect(ChatToolIntent.requestedFileName(in: "Сохрани в «Мой план.md»") == "Мой план.md",
                   "Keep the complete quoted file name")
        try expect(ChatToolIntent.requestedFileName(in: "Сохрани https://example.com в итог.txt.") == "итог.txt",
                   "Ignore web addresses and trailing punctuation")
        try expect(ChatToolIntent.requestedFileName(in: "Сохрани в файл") == nil, "Allow an automatic name")
        for request in create + append {
            guard case .require(.writeFile) = route(request, enabled: enabled),
                  case .unavailable(.writeFile) = route(request, enabled: []) else {
                throw TestFailure("Unexpected file routing: \(request)")
            }
            try expect(ChatToolIntent.requestsFileAppend(request) == append.contains(request),
                       "Unexpected append permission: \(request)")
        }
        let skill = ChatSkill(name: "report", title: "Отчёт", description: "Итоги", instructions: "Сохрани в файл.")
        for request in [
            "Покажи как сохранить файл", "Напиши код для записи в файл", "Не сохраняй в файл",
            "Добавь в ответ данные из файла", "Сохрани в файл, но не используй write_file",
            "Создай файл без инструментов", "Напиши рассказ", "Переведи «Сохрани в файл»",
            "Переведи «Сохрани в notes.md»", "Как создать файл?", "Write a script that saves a file",
            "Do not append to notes.txt", "Объясни этот код\n~~~\ncreate a file\n~~~", "@report Сделай сводку"
        ] {
            let result = route(request, enabled: enabled, skills: [skill])
            try expectFallback(result, excluding: [.writeFile])
            let plan = ChatToolIntent.nativeTools(for: result, request: request, skills: [skill], enabled: enabled)
            try expect(plan?.available.contains(.writeFile) != true, "Unrequested write permission: \(request)")
            try expect(!ChatToolIntent.requestsFileAppend(request), "Unrequested append permission: \(request)")
        }
    }

    private static func checkNativeRouting(enabled: [ChatTool]) throws {
        func plan(_ request: String) -> (available: [ChatTool], required: Set<ChatTool>)? {
            ChatToolIntent.nativeTools(for: route(request, enabled: enabled), request: request,
                                       skills: [], enabled: enabled)
        }

        let research = plan("Найди в интернете данные и посчитай в Python")
        try expect(plan("Найди в интернете данные и сохрани в файл")?.required == [.webSearch, .writeFile],
                   "Saving search results must require both tools")
        try expect(plan("Прочитай https://example.com и сохрани сводку в summary.md")?.required == [.fetchURL, .writeFile],
                   "Saving a page summary must require both tools")
        try expect(plan("Прочитай Telegram и сохрани сводку в файл")?.required == [.telegram, .writeFile],
                   "Saving Telegram history must require both tools")
        try expect(plan("Посчитай в Python и запиши в results.csv")?.required == [.runPython, .writeFile],
                   "Saving Python output must require both tools")
        try expect(research?.required == [.webSearch, .runPython], "Both explicit tools must run")
        try expect(research?.available.contains(.fetchURL) == true, "Search results must be readable")
        let privateChat = plan("Прочитай Telegram и посчитай в Python")
        try expect(privateChat?.required == [.telegram, .runPython], "Telegram and Python should work together")
        try expect(privateChat?.available.contains(.webSearch) == false, "Unexpected network access after Telegram")
        let restricted = plan("Погугли примеры, затем прочитай Telegram, но не используй Python")
        try expect(restricted?.required == [.telegram, .webSearch], "Explicit search was lost")
        try expect(restricted?.available.contains(.runPython) == false, "A blocked tool was offered")
        try expect(plan("Ответь без инструментов") == nil, "A tool was offered against the user request")
        try expect(!ChatToolIntent.requestsTelegramSend("Напиши сводку по сообщениям в Telegram"),
                   "A summary must not authorize a send")
        try expect(ChatToolIntent.telegramMessageCount(in: "Прочитай последние 206 сообщений в Telegram") == 206,
                   "The requested count must be preserved")
        try expect(ChatToolIntent.telegramMessageCount(in: "Прочитай сообщения за 27 декабря") == nil,
                   "A date must not become a message count")
        try expect(ChatToolIntent.telegramMessageCount(in: "Покажи до 11:30 сообщения в Telegram") == nil,
                   "Minutes must not become a message count")
        try expect(plan("Что обсуждали в Telegram в группе Проект с 12 по 15 декабря?")?.required == [.telegram],
                   "A discussion for a period needs Telegram history")
    }

    private static func checkTelegramDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3 * 3600)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 0, minute: 34))!
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 27))!
        for request in [
            "Прочитай сообщения в телеграмме в группе 💀 за 27 число",
            "Прочитай все сообщения за 27 декабря в группе 💀",
            "Сообщения за 27.12.2026", "Вчера"
        ] {
            let day = TelegramDateRange.resolve(request, now: now, calendar: calendar)
            try expect(day?.start == start && day?.end == calendar.startOfDay(for: now), "Wrong Telegram date: \(request)")
        }
        let january = calendar.date(from: DateComponents(year: 2027, month: 1, day: 2))!
        let previous = TelegramDateRange.resolve("за 27 число", now: january, calendar: calendar)
        try expect(previous?.start == start, "A day without month must resolve across a year boundary")
        let morning = TelegramDateRange.resolve("за утро 27 декабря", now: now, calendar: calendar)
        try expect(morning?.start == start && morning?.duration == 12 * 3600, "Morning request should end at local noon")
        let today = TelegramDateRange.resolve("за сегодня", now: now, calendar: calendar)
        try expect(today?.start == calendar.startOfDay(for: now), "Today should start at local midnight")
        for request in ["Прочитай последние 27 сообщений", "за 31 февраля", "Покажи 20 сообщений в Telegram"] {
            try expect(TelegramDateRange.resolve(request, now: now, calendar: calendar) == nil, "Invalid date: \(request)")
        }

        func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        let periods: [(String, Date, Date)] = [
            ("с 12 по 15 декабря", date(12), date(16)),
            ("с 27 декабря 2026 10:30 до 28 декабря 14:00", date(27, 10, 30), date(28, 14)),
            ("вчера с 9:00 до 11:30", date(27, 9), date(27, 11, 30)),
            ("с 09:00 по 11:30 27 декабря", date(27, 9), date(27, 11, 31)),
            ("27.12.2026 20:00–02:00", date(27, 20), date(28, 2)),
            ("с вчера 18:00 до сегодня 08:00", date(27, 18), date(28, 8)),
            ("с 18:00 до 20:00", date(28, 18), date(28, 20)),
            ("2026-12-27 21:00 — 2026-12-28 00:15", date(27, 21), date(28, 0, 15)),
            ("чат ID -100123 за 27.12.2026 с 10:00 до 11:00", date(27, 10), date(27, 11))
        ]
        for (request, first, end) in periods {
            let interval = try TelegramDateRange.parse(request, now: now, calendar: calendar)
            try expect(interval?.start == first && interval?.end == end, "Wrong period: \(request)")
        }
        let crossYear = try TelegramDateRange.parse("с 30 декабря по 1 января", now: january, calendar: calendar)
        try expect(crossYear?.start == date(30) && crossYear?.end == january, "Year boundary was lost")
        for request in ["с 31 февраля по 1 марта", "вчера с 25:00 до 26:00", "с 28.12.2026 по 27.12.2026"] {
            let rejected: Bool
            do {
                _ = try TelegramDateRange.parse(request, now: now, calendar: calendar)
                rejected = false
            } catch {
                rejected = true
            }
            try expect(rejected, "Invalid period must not fall back to unrestricted history: \(request)")
        }
    }

    private static func checkTelegramRecipients() throws {
        let contact = TelegramChat(id: 101, title: "Бюллетень", kind: .privateChat, archived: false,
                                   folderIDs: [], isSavedMessages: false, photoID: nil, lastMessage: nil)
        let group = TelegramChat(id: -202, title: "Бюллетень", kind: .group, archived: true,
                                 folderIDs: [], isSavedMessages: false, photoID: nil, lastMessage: nil)
        let prompt = "Отправь первый вариант в телеграмме контакту Бюллетень личный чат"
        let qualified = try TelegramChat.resolve("Бюллетень личный чат", among: [contact, group], request: prompt)
        try expect(qualified.id == contact.id, "The chat type was treated as part of the name")
        let direct = try TelegramChat.recipient(in: prompt, among: [contact, group])
        try expect(direct?.id == contact.id, "The explicit recipient should be resolved before drafting")
        let saved = TelegramChat(id: 99, title: "", kind: .privateChat, archived: false,
                                 folderIDs: [], isSavedMessages: true, photoID: nil, lastMessage: nil)
        let history = try TelegramChat.recipient(in: "Прочитай Telegram в Избранном за вчера", among: [saved, group])
        try expect(history?.id == saved.id, "Saved Messages in a declined form should resolve")
        let byID = try TelegramChat.recipient(in: "Отправь в Telegram в чат ID -202 текст 101", among: [contact, group])
        try expect(byID?.id == group.id, "The explicit chat ID should disambiguate recipients")
        let number = try TelegramChat.recipient(in: "Отправь в Telegram число 101", among: [contact])
        try expect(number == nil, "A number in the message should not select a chat")
        let bodyID = try TelegramChat.recipient(in: "Отправь в Telegram контакту Бюллетень текст «чат ID -202»",
                                                among: [contact, group])
        try expect(bodyID?.id == contact.id, "An ID in the message must not redirect a send")
        let deniedID = try? TelegramChat.recipient(in: "Отправь в Telegram в чат ID -202", among: [contact])
        try expect(deniedID == nil, "An inaccessible ID should not authorize sending")
        let recovered = try TelegramChat.resolve("личный чат", among: [contact], request: prompt)
        try expect(recovered.id == contact.id, "The named contact was lost in the tool arguments")
        let exact = try TelegramChat.resolve("«БЮЛЛЕТЕНЬ»", among: [contact])
        try expect(exact.id == contact.id, "Quoted names should resolve")
        let ambiguous = try? TelegramChat.resolve("Бюллетень", among: [contact, group])
        try expect(ambiguous == nil, "A duplicate title cannot silently pick a chat")
        let denied = try? TelegramChat.resolve("-202", among: [contact], request: prompt)
        try expect(denied == nil, "An inaccessible ID should never fall back to another chat")
    }

    private static func checkTelegramRouting(enabled: [ChatTool]) throws {
        let latest = try ChatToolIntent.telegramReplyTarget(in: "Ответь на последнее сообщение в Telegram в Избранном")
        let specific = try ChatToolIntent.telegramReplyTarget(in: "Ответь в Telegram в чат ID 99 на сообщение ID 1048576 текстом «Принято»")
        try expect(latest == .latest && specific == .id(1048576), "Telegram reply target lost")
        let plain = try ChatToolIntent.telegramReplyTarget(in: "Отправь в Telegram в Избранное текст «Ответь на сообщение ID 123»")
        try expect(plain == nil, "Quoted text cannot select a reply")
        try expect(ChatToolIntent.telegramLiteral(in: "Ответь в Telegram в Избранном на последнее сообщение текстом «**Принято**»") == "**Принято**",
                   "A literal response should retain its formatting before conversion")
        do {
            _ = try ChatToolIntent.telegramReplyTarget(in: "Ответь в Telegram в Избранном на сообщение ID 0")
            throw TestFailure("Invalid reply could become a new message")
        } catch is TelegramError {}
        let search = "Найди в Telegram сообщения про релиз за вчера"
        try expect(ChatToolIntent.telegramSearchQuery(search) == "релиз", "Search query included the date")
        try expect(ChatToolIntent.telegramSearchQuery("Поищи во всех доступных чатах «проект»") == "проект",
                   "Cross-chat search not recognized")
        try expect(ChatToolIntent.telegramSearchQuery("Не используй Telegram, найди сообщения про релиз") == nil,
                   "Search ignored an explicit prohibition")
        try expect(!ChatToolIntent.requestsTelegramSend("Найди в Telegram сообщения «ответь»"),
                   "A search phrase must not authorize sending")
        try expect(ChatToolIntent.requestsTelegramSend("Отправь Анне сообщение в Telegram"), "Explicit send was blocked")
        try expect(!ChatToolIntent.requestsTelegramSend("Прочитай Telegram, но не отправляй сообщения"), "Reading permitted a send")
        for request in [
            "Покажи чаты в Telegram", "Прочитай последние сообщения в телеграмме",
            "Отправь в ТГ Анне «Привет»", "Read my Telegram messages", "Use telegram", search,
            "Ответь на последнее сообщение в Telegram в Избранном"
        ] {
            guard case .require(.telegram) = route(request, enabled: enabled),
                  case .unavailable(.telegram) = route(request, enabled: [.webSearch]) else {
                throw TestFailure("Unexpected Telegram routing: \(request)")
            }
        }
        for request in ["Что такое Telegram?", "Как написать бота для Telegram?", "Не используй Telegram",
                        "Прочитай сообщения в Telegram без инструментов", "Посмотри последние новости"] {
            try expectFallback(route(request, enabled: enabled), excluding: [.telegram])
        }
        let skill = ChatSkill(name: "inbox", title: "Входящие", description: "Сводка", instructions: "Используй Telegram.")
        guard case .require(.telegram) = route("@inbox Составь сводку", enabled: enabled, skills: [skill]) else {
            throw TestFailure("Required Telegram tool was ignored")
        }
        try expectFallback(route("@inbox Без Telegram", enabled: enabled, skills: [skill]), excluding: [.telegram])
        for payload in [
            #"{"action":"list"}"#, #"{"action":"search"}"#, #"{"action":"read","chat":"-100123","limit":10}"#,
            #"{"action":"read","chat":"Группа","limit":500}"#, #"{"action":"read","chat":"Группа","limit":null}"#,
            #"{"action":"send","chat":"Группа","text":"Привет"}"#
        ] {
            _ = try JSONDecoder().decode(TelegramToolRequest.self, from: Data(payload.utf8))
        }
        for payload in [
            #"{"action":"delete","chat":"Группа"}"#, #"{"action":"read","chat":"","limit":5}"#,
            #"{"action":"read","chat":"Группа","limit":0}"#, #"{"action":"send","chat":"Группа","text":" "}"#,
            #"{"action":"list","text":"Сообщение"}"#
        ] {
            let result = try? JSONDecoder().decode(TelegramToolRequest.self, from: Data(payload.utf8))
            try expect(result == nil, "Invalid Telegram call accepted: \(payload)")
        }
    }

    private static func checkSkillToolRouting(enabled: [ChatTool]) throws {
        let tex = ChatSkill(name: "tex", title: "Создание pdf", description: "Генерация pdf по latex файлу", instructions: """
            Необходимо сделать latex файл с указанным пользователем содержимым. Если pdf файл был сгенерирован заранее, то необходимо внести требуемые пользователем правки в latex. Далее нужно через встроенный инструмент сгенерировать pdf файл из latex исходника.
            """)
        let proof = "@tex доказательство того, что определитель матрицы неполного ранга равен нулю"
        guard case .latexPDF(let source, let engine, let requiresSource) = route(proof, enabled: enabled, skills: [tex]),
              source == nil, engine == nil, !requiresSource else {
            throw TestFailure("The actual @tex proof workflow did not require a generated PDF")
        }
        guard case .unavailable(.latexPDF) = route(proof, enabled: [.runPython], skills: [tex]) else {
            throw TestFailure("Disabled PDF tool was silently bypassed")
        }
        guard case .latexPDF = route("@tex Как доказать равенство?", enabled: enabled, skills: [tex]) else {
            throw TestFailure("A proof question hid the explicitly invoked mandatory PDF workflow")
        }
        try expectFallback(route("@tex Докажи теорему без PDF, только текст.", enabled: enabled, skills: [tex]), excluding: [.latexPDF])
        try expectFallback(route("@tex Ответь без инструментов", enabled: enabled, skills: [tex]), excluding: enabled)
        try expectFallback(route("Создай PDF без инструментов", enabled: enabled), excluding: enabled)
        try expectFallback(route("Докажи теорему", enabled: enabled, skills: [tex]), excluding: [.latexPDF, .writeSkill])
        try expectFallback(route("@tex-other Докажи теорему", enabled: enabled, skills: [tex]), excluding: [.latexPDF, .writeSkill])

        guard case .search(let query) = route("@tex Погугли примеры определителей", enabled: enabled, skills: [tex]),
              query == "примеры определителей" else {
            throw TestFailure("Raw explicit search did not override the skill's PDF tool")
        }
        guard case .unavailable(.webSearch) = route("@tex Погугли примеры определителей", enabled: [.latexPDF], skills: [tex]) else {
            throw TestFailure("A disabled explicitly requested tool was replaced with the skill tool")
        }

        let engineSkill = ChatSkill(name: "compile", title: "Build a PDF", description: "Compiles the document", instructions: "Use the built-in latex_pdf tool with lualatex to compile the document into a PDF.")
        let latexSource = "\\documentclass{article}\n\\begin{document}\nLiteral @compile\n\\end{document}\n"
        let sourceRequest = "@compile Используй xelatex\n```latex\n" + latexSource + "```"
        guard case .latexPDF(let supplied, let selectedEngine, _) = route(sourceRequest, enabled: enabled, skills: [engineSkill]),
              supplied == latexSource, selectedEngine == "xelatex" else {
            throw TestFailure("Raw LaTeX source or explicit engine was replaced by inferred skill content")
        }
        guard case .latexPDF(nil, let selectedEngine, true) = route("@compile Собери из вложения", enabled: enabled, skills: [engineSkill], hasLaTeXAttachment: true),
              selectedEngine == "lualatex" else {
            throw TestFailure("Skill PDF engine or attached-source requirement was lost")
        }

        let optional = ChatSkill(name: "optional", title: "Optional tools", description: "Uses tools when necessary", instructions: "If the user asks for PDF, use latex_pdf. При необходимости используй Python. May use web search. Explain how to create a PDF.\n```json\n{\"tool\":\"write_skill\"}\n```")
        try expectFallback(route("@optional Answer normally.", enabled: enabled, skills: [optional]), excluding: [.latexPDF, .writeSkill])
        let mentionOnly = ChatSkill(name: "plain", title: "PDF, Python and Google", description: "Talks about tools", instructions: "Explain how to create a PDF and show a guide for Python. Google is a search engine. Do not execute code.\n```text\nUse latex_pdf.\n```")
        try expectFallback(route("@plain Explain the concepts.", enabled: enabled, skills: [mentionOnly]), excluding: [.latexPDF, .writeSkill])

        let python = ChatSkill(name: "python-check", title: "Check calculations", description: "Runs Python", instructions: "Всегда выполняй вычисления через Python. Используй инструмент run_python перед ответом.")
        guard case .require(.runPython) = route("@python-check Проверь арифметику", enabled: enabled, skills: [python]) else {
            throw TestFailure("Mandatory Python execution was left to optional classification")
        }
        guard case .unavailable(.runPython) = route("@python-check Проверь арифметику", enabled: [.latexPDF], skills: [python]) else {
            throw TestFailure("Disabled mandatory Python was ignored")
        }
        try expectFallback(route("@python-check Не используй Python, посчитай вручную", enabled: enabled, skills: [python]), excluding: [.runPython])
        try expectFallback(route("Не используй Python", enabled: enabled), excluding: [.runPython])
        guard case .latexPDF = route("@python-check @tex Докажи утверждение", enabled: enabled, skills: [python, tex]) else {
            throw TestFailure("One-turn output selection failed to prefer the final PDF artifact")
        }
        guard case .classify(let explicitTools) = route("@tex Используй Python для проверки", enabled: enabled, skills: [tex]),
              explicitTools == [.runPython] else {
            throw TestFailure("Explicit raw Python request did not override the PDF skill")
        }

        let research = ChatSkill(name: "research", title: "Research", description: "Searches current information", instructions: "Always search the web for current facts via web_search. Private skill-only marker: DO_NOT_SEND_THIS_TEXT.")
        guard case .search(let rawQuery) = route("@research текущие правила перевозки багажа", enabled: enabled, skills: [research]),
              rawQuery == "текущие правила перевозки багажа" else {
            throw TestFailure("Skill-aware search did not use only the raw user task as its query")
        }
        guard case .unavailable(.webSearch) = route("@research правила перевозки багажа", enabled: [.runPython], skills: [research]) else {
            throw TestFailure("Disabled mandatory search was ignored")
        }
        guard case .missingSearchQuery = route("@research", enabled: enabled, skills: [research]) else {
            throw TestFailure("Skill text alone can be sent as a network query")
        }
        guard case .require(.webSearch) = route("@research " + String(repeating: "данные ", count: 100), enabled: enabled, skills: [research]) else {
            throw TestFailure("Long search task must be shortened by the local classifier")
        }
        try expectFallback(route("@research Ответь без интернета", enabled: enabled, skills: [research]), excluding: [.webSearch, .fetchURL])

        let reader = ChatSkill(name: "reader", title: "Read URL", description: "Reads supplied links", instructions: "Always use fetch_url to read the supplied web page. A private example URL is https://internal.example.com/.")
        guard case .read(let url, _) = route("@reader Проанализируй аргументацию https://example.com/", enabled: enabled, skills: [reader]),
              url.absoluteString == "https://example.com/" else {
            throw TestFailure("Skill did not require reading the user's supplied address")
        }
        guard case .missingAddress = route("@reader Перескажи статью", enabled: enabled, skills: [reader]) else {
            throw TestFailure("A skill's example URL became an unintended destination")
        }
        try expectFallback(route("@reader Не открывай ссылки, ответь своими словами", enabled: enabled, skills: [reader]), excluding: [.fetchURL])

        let author = ChatSkill(name: "author", title: "Author", description: "Describes skills", instructions: "Always call write_skill to save a new skill.")
        try expectFallback(route("@author Расскажи об этом", enabled: enabled, skills: [author]), excluding: [.writeSkill])
        print("Skill tool routing passed: real @tex regression, source/engine, direct overrides, disabled tools, optional and ordinary instructions, safe network targets and multiple skills.")
    }

    private static func expectFallback(_ route: ChatToolIntent.Route, excluding forbidden: [ChatTool]) throws {
        guard case .classify(let tools) = route, forbidden.allSatisfy({ !tools.contains($0) }) else {
            throw TestFailure("Unexpected tool required or offered: \(String(describing: route))")
        }
    }

    private static func route(
        _ request: String, enabled: [ChatTool], skills: [ChatSkill] = [], hasLaTeXAttachment: Bool = false
    ) -> ChatToolIntent.Route {
        ChatToolIntent.route(request: request, messages: [], enabled: enabled, hasLaTeXAttachment: hasLaTeXAttachment, skills: skills)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw TestFailure(message) }
    }

    private static func expectDecodingFailure(_ text: String) throws {
        do {
            _ = try JSONDecoder().decode(SkillWriteRequest.self, from: Data(text.utf8))
        } catch {
            return
        }
        throw TestFailure("Malformed write_skill request was accepted: \(text)")
    }

    private struct TestFailure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
