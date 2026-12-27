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
