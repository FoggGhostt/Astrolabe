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

    private static func route(_ request: String, enabled: [ChatTool]) -> ChatToolIntent.Route {
        ChatToolIntent.route(request: request, messages: [], enabled: enabled)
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
