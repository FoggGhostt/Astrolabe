import Foundation

/// Standalone test executable. Compile together with LocalModels/App/SkillLibrary.swift.
@main
struct SkillLibraryTests {
    @MainActor
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("astrolabe-skill-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        try persistenceTests(in: folder)
        try documentTests(in: folder)
        try validationTests()
        print("SkillLibrary: persistence, validation and SKILL.md import/export passed")
    }

    private static let code = ChatSkill(
        name: "code-review", title: "Проверка кода", description: "Находит ошибки и предлагает безопасные правки.",
        instructions: "# Проверка кода\n\nНайди ошибки в переданном коде и объясни их последствия.\n\n## Формат ответа\n1. Критичные ошибки.\n2. Безопасные исправления.\n3. Что проверить после правок."
    )

    @MainActor
    private static func persistenceTests(in folder: URL) throws {
        let url = folder.appendingPathComponent("library.json")
        let library = SkillLibrary(storageURL: url)
        try expect(library.skills.isEmpty, "Fresh library is empty")
        let original = try library.create(code)
        try expect(original == code, "Create returns canonical stored value")
        try expect(library.skill(named: " @CODE-REVIEW ") == code, "Lookup normalizes mentions")
        let diskAfterCreate = try Data(contentsOf: url)
        try expectThrows(.duplicate(code.name)) { try library.create(code) }
        try expect(library.skills == [code], "Duplicate create leaves memory unchanged")
        try expect(try Data(contentsOf: url) == diskAfterCreate, "Duplicate create leaves disk unchanged")

        let reloaded = SkillLibrary(storageURL: url)
        try expect(reloaded.skills == [code], "Saved skill survives reload")
        let summary = ChatSkill(name: "summarize", title: "Конспект", description: "Кратко выделяет главное.", instructions: "Выдели ключевые факты.")
        try reloaded.create(summary)
        var edited = code
        edited.name = summary.name
        try expectThrows(.duplicate(summary.name)) { try reloaded.update(edited, replacing: code.name) }
        try expect(reloaded.skills == [code, summary], "Rename collision leaves both skills intact")
        edited.name = "Code-Inspect"
        edited.title = "Проверка изменений"
        let renamed = try reloaded.update(edited, replacing: "@code-review")
        try expect(renamed.name == "code-inspect", "Rename normalizes the new slug")
        try expect(reloaded.skill(named: "code-review") == nil, "Renamed skill no longer resolves by old slug")
        try expect(reloaded.skill(named: renamed.mention) == renamed, "Renamed skill resolves by new slug")
        try expect(SkillLibrary(storageURL: url).skills == [renamed, summary], "Rename persists across reload")
        try reloaded.remove(name: renamed.mention)
        try expect(SkillLibrary(storageURL: url).skills == [summary], "Deletion persists across reload")
        try expectThrows(.notFound(renamed.name)) { try reloaded.remove(name: renamed.name) }

        let corruptURL = folder.appendingPathComponent("corrupt.json")
        let corrupt = Data("invalid JSON".utf8)
        try corrupt.write(to: corruptURL)
        let unavailable = SkillLibrary(storageURL: corruptURL)
        try expect(unavailable.loadErrorMessage != nil, "Unreadable library reports an error")
        try expectThrows(.unreadableLibrary) { try unavailable.create(code) }
        try expect(try Data(contentsOf: corruptURL) == corrupt, "Unreadable library is never overwritten")

        // A failed atomic write must not publish the proposed mutation.
        let invalidParent = folder.appendingPathComponent("regular-file")
        let blockedURL = invalidParent.appendingPathComponent("library.json")
        let blocked = SkillLibrary(storageURL: blockedURL)
        try Data("preserve".utf8).write(to: invalidParent)
        do {
            _ = try blocked.create(code)
            throw TestFailure("Writing through a regular file must fail")
        } catch is TestFailure {
            throw TestFailure("Writing through a regular file must fail")
        } catch { }
        try expect(blocked.skills.isEmpty, "Failed persistence does not publish a skill")
        try expect(try Data(contentsOf: invalidParent) == Data("preserve".utf8), "Failed persistence keeps existing data intact")
    }

    private static func documentTests(in folder: URL) throws {
        let bytes = try SkillDocument.encode(code)
        let text = String(decoding: bytes, as: UTF8.self)
        try expect(text.hasPrefix("---\nname: code-review\ndescription: "), "Export contains YAML metadata")
        try expect(!text.contains("\ntitle:"), "Markdown heading supplies the display title")
        try expect(try SkillDocument.decode(bytes) == code, "Russian UTF-8 round trip keeps all fields")

        for name in ["123", "true", "null", "on"] {
            var ambiguous = code
            ambiguous.name = name
            let encoded = try SkillDocument.encode(ambiguous)
            try expect(String(decoding: encoded, as: UTF8.self).contains("\nname: \"\(name)\"\n"),
                       "YAML type-like skill identifiers are exported as strings")
            try expect(try SkillDocument.decode(encoded) == ambiguous, "Type-like name round trip")
        }

        let custom = ChatSkill(name: "custom", title: "Название без заголовка", description: "Первая строка\nВторая \"строка\" \\ путь", instructions: "\n  Точная инструкция.\r\n\r\n   \n")
        let customBytes = try SkillDocument.encode(custom)
        try expect(String(decoding: customBytes, as: UTF8.self).contains("\ntitle: "), "Export preserves a distinct display title")
        try expect(try SkillDocument.decode(customBytes) == custom, "Round trip preserves instruction whitespace, CRLF and title")

        let plain = try decode("""
        ---
        name: explain # slug comment
        description: Объясняет сложное простыми словами. # описание
        metadata:
          author: Astrolabe
        ---
        # Объяснение
        Приводи понятный пример.
        """)
        try expect(plain.name == "explain" && plain.title == "Объяснение" && plain.description == "Объясняет сложное простыми словами.", "Plain YAML metadata and comments")

        let quoted = try decode(#"""
        ---
        name: "notes"
        description: "Опиши \"цитату\", C:\\Files, \u0410 и \uD83D\uDE00.\nВторая строка."
        title: 'Пользователь''ский заголовок'
        ---
        Инструкция.
        """#)
        try expect(quoted.description == "Опиши \"цитату\", C:\\Files, А и 😀.\nВторая строка.", "Double-quoted YAML escapes and surrogate pair")
        try expect(quoted.title == "Пользователь'ский заголовок", "Single-quoted YAML apostrophe")

        let folded = try decode("""
        ---
        name: explain
        description: >-
          Объясняет сложное
          простыми словами.

          Приводит примеры.
        ---
        # Объяснение
        Инструкция.
        """)
        try expect(folded.description == "Объясняет сложное простыми словами.\nПриводит примеры.", "Folded block scalar")

        let literal = try decode("""
        ---
        name: explain
        description: |2-
          Первая строка
          Вторая строка
        ---
        Инструкция.
        """)
        try expect(literal.description == "Первая строка\nВторая строка", "Literal block scalar and explicit indentation")

        let multiline = try decode("""
        ---
        name: explain
        description: "Продолжение
          строки и
          описания."
        ---
        Инструкция.
        """)
        try expect(multiline.description == "Продолжение строки и описания.", "Multiline quoted scalar folding")

        let crlf = "\u{FEFF}---\r\nname: explain\r\ndescription: Простое описание\r\n---\r\n\r\n# Объяснение\r\nТекст.\r\n"
        try expect(try decode(crlf).instructions == "# Объяснение\r\nТекст.\r\n", "Import preserves CRLF body and consumes UTF-8 BOM")

        try expectThrows(.invalidDocument) { try SkillDocument.decode(Data([0xFF, 0xFE])) }
        try expectThrows(.invalidFrontMatter) { try decode("# Missing YAML") }
        try expectThrows(.invalidFrontMatter) { try decode("---\nname: foo\nname: bar\ndescription: foo\n---\nbody") }
        try expectThrows(.invalidFrontMatter) { try decode("---\nname: foo\ndescription: [a, b]\n---\nbody") }
        try expectThrows(.invalidFrontMatter) { try decode("---\nname: foo\ndescription: *unknown\n---\nbody") }
        try expectThrows(.invalidFrontMatter) { try decode("---\nname: foo\ndescription: \"unclosed\n---\nbody") }
        try expectThrows(.missingMetadata("description")) { try decode("---\nname: foo\n---\nbody") }
        let large = Data(repeating: 65, count: SkillDocument.maximumBytes + 1)
        try expectThrows(.documentTooLarge) { try SkillDocument.decode(large) }
        let file = folder.appendingPathComponent("SKILL.md")
        try bytes.write(to: file)
        try expect(try SkillDocument.read(from: file) == code, "Reads an ordinary local SKILL.md through the file coordinator")
        try large.write(to: file)
        try expectThrows(.documentTooLarge) { try SkillDocument.read(from: file) }
    }

    private static func validationTests() throws {
        let normalized = try ChatSkill(name: " @CODE-REVIEW ", title: " Заголовок ", description: " Описание ", instructions: " Текст ").validated()
        try expect(normalized.name == "code-review" && normalized.title == "Заголовок" && normalized.instructions == " Текст ", "Validation normalizes metadata, not Markdown")
        for name in ["", "-first", "last-", "two--hyphens", "русский", "under_score", "space inside", String(repeating: "a", count: 65)] {
            var invalid = code
            invalid.name = name
            try expectThrows(.invalidName) { try invalid.validated() }
        }
        var invalid = code
        invalid.title = String(repeating: "я", count: 101)
        try expectThrows(.invalidTitle) { try invalid.validated() }
        invalid = code
        invalid.description = "  "
        try expectThrows(.invalidDescription) { try invalid.validated() }
        invalid = code
        invalid.instructions = "  \n"
        try expectThrows(.invalidInstructions) { try invalid.validated() }
        invalid.instructions = String(repeating: "я", count: ChatSkill.maximumInstructionBytes / 2 + 1)
        try expectThrows(.invalidInstructions) { try invalid.validated() }
    }

    private static func decode(_ text: String) throws -> ChatSkill {
        try SkillDocument.decode(Data(text.utf8))
    }

    private static func expect(_ predicate: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !predicate() { throw TestFailure(message) }
    }

    private static func expectThrows<T>(_ expected: SkillLibraryError, _ operation: () throws -> T) throws {
        do {
            _ = try operation()
        } catch let error as SkillLibraryError {
            if error == expected { return }
            throw TestFailure("Expected \(expected), received \(error)")
        } catch {
            throw TestFailure("Expected \(expected), received \(error)")
        }
        throw TestFailure("Expected \(expected), but operation succeeded")
    }

    private struct TestFailure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
