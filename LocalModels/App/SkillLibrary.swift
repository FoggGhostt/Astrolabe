import Combine
import Foundation

struct ChatSkill: Codable, Equatable, Hashable, Identifiable, Sendable {
    static let maximumNameLength = 64
    static let maximumTitleLength = 100
    static let maximumDescriptionLength = 1_024
    static let maximumInstructionBytes = 32 * 1_024

    var name: String
    var title: String
    var description: String
    var instructions: String

    var id: String { name }
    var mention: String { "@" + name }

    init(name: String, title: String, description: String, instructions: String) {
        self.name = Self.normalizedName(name)
        self.title = title
        self.description = description
        self.instructions = instructions
    }

    static func normalizedName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed).lowercased()
    }

    static func isValidName(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard !bytes.isEmpty, bytes.count <= maximumNameLength,
              bytes.first != 45, bytes.last != 45 else { return false }
        var previousWasHyphen = false
        for byte in bytes {
            let isHyphen = byte == 45
            guard (isHyphen && !previousWasHyphen) || (48...57).contains(byte) || (97...122).contains(byte) else {
                return false
            }
            previousWasHyphen = isHyphen
        }
        return true
    }

    func validated() throws -> ChatSkill {
        let name = Self.normalizedName(name)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidName(name) else { throw SkillLibraryError.invalidName }
        guard !title.isEmpty, title.count <= Self.maximumTitleLength else { throw SkillLibraryError.invalidTitle }
        guard !description.isEmpty, description.count <= Self.maximumDescriptionLength else {
            throw SkillLibraryError.invalidDescription
        }
        guard !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              instructions.utf8.count <= Self.maximumInstructionBytes else {
            throw SkillLibraryError.invalidInstructions
        }
        // A SKILL.md document is text. Embedded NULs cannot be passed to model or file APIs reliably.
        guard !title.contains("\0"), !description.contains("\0"), !instructions.contains("\0") else {
            throw SkillLibraryError.invalidDocument
        }
        return ChatSkill(name: name, title: title, description: description, instructions: instructions)
    }
}

enum SkillLibraryError: LocalizedError, Equatable {
    case invalidName
    case invalidTitle
    case invalidDescription
    case invalidInstructions
    case duplicate(String)
    case notFound(String)
    case documentTooLarge
    case invalidDocument
    case invalidFrontMatter
    case missingMetadata(String)
    case unreadableLibrary

    var errorDescription: String? {
        switch self {
        case .invalidName:
            "Команда должна содержать от 1 до 64 латинских букв, цифр и одиночных дефисов между словами."
        case .invalidTitle:
            "Введите название скилла (до 100 символов)."
        case .invalidDescription:
            "Введите описание скилла (до 1024 символов)."
        case .invalidInstructions:
            "Укажите инструкцию скилла размером до 32 КБ."
        case .duplicate(let name):
            "Скилл @\(name) уже существует. Выберите другую команду."
        case .notFound(let name):
            "Скилл @\(name) больше недоступен."
        case .documentTooLarge:
            "Размер SKILL.md превышает 64 КБ."
        case .invalidDocument:
            "Файл должен содержать текст SKILL.md в кодировке UTF-8."
        case .invalidFrontMatter:
            "Не удалось прочитать метаданные YAML в SKILL.md."
        case .missingMetadata(let key):
            "В SKILL.md отсутствует обязательное поле \(key)."
        case .unreadableLibrary:
            "Не удалось открыть библиотеку скиллов. Сохранённые данные недоступны."
        }
    }
}

@MainActor
final class SkillLibrary: ObservableObject {
    static let shared = SkillLibrary()

    @Published private(set) var skills: [ChatSkill] = []
    @Published private(set) var loadErrorMessage: String?

    private let storageURL: URL

    init(storageURL: URL = URL.applicationSupportDirectory
        .appending(path: "KonturSkills", directoryHint: .isDirectory)
        .appending(path: "skills.json")) {
        self.storageURL = storageURL
        do {
            let data = try Data(contentsOf: storageURL)
            let decoded = try JSONDecoder().decode([ChatSkill].self, from: data)
            var names = Set<String>()
            let validated = try decoded.map { skill in
                let skill = try skill.validated()
                guard names.insert(skill.name).inserted else { throw SkillLibraryError.duplicate(skill.name) }
                return skill
            }
            skills = validated
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A new installation has no stored skills yet.
        } catch {
            // Retain a damaged or unavailable library on disk. A subsequent write must not erase it.
            loadErrorMessage = SkillLibraryError.unreadableLibrary.localizedDescription
        }
    }

    func skill(named name: String) -> ChatSkill? {
        let name = ChatSkill.normalizedName(name)
        return skills.first { $0.name == name }
    }

    @discardableResult
    func create(_ skill: ChatSkill) throws -> ChatSkill {
        let skill = try skill.validated()
        guard self.skill(named: skill.name) == nil else { throw SkillLibraryError.duplicate(skill.name) }
        try save(skills + [skill])
        return skill
    }

    @discardableResult
    func update(_ skill: ChatSkill, replacing originalName: String) throws -> ChatSkill {
        let originalName = ChatSkill.normalizedName(originalName)
        let skill = try skill.validated()
        guard let index = skills.firstIndex(where: { $0.name == originalName }) else {
            throw SkillLibraryError.notFound(originalName)
        }
        if skill.name != originalName, self.skill(named: skill.name) != nil {
            throw SkillLibraryError.duplicate(skill.name)
        }
        var updated = skills
        updated[index] = skill
        try save(updated)
        return skill
    }

    func remove(name: String) throws {
        let name = ChatSkill.normalizedName(name)
        guard skills.contains(where: { $0.name == name }) else { throw SkillLibraryError.notFound(name) }
        try save(skills.filter { $0.name != name })
    }

    private func save(_ updated: [ChatSkill]) throws {
        guard loadErrorMessage == nil else { throw SkillLibraryError.unreadableLibrary }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(updated)
        try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Publish the replacement only after its complete atomic file write has succeeded.
        try data.write(to: storageURL, options: .atomic)
        skills = updated
    }
}

/// The standalone UTF-8 SKILL.md format. Only scalar metadata fields are read;
/// additional unknown YAML metadata is ignored and cannot execute anything.
enum SkillDocument {
    static let maximumBytes = 64 * 1_024

    static func encode(_ skill: ChatSkill) throws -> Data {
        let skill = try skill.validated()
        // A numeric or YAML boolean-like identifier must remain a string when a
        // separate YAML implementation reads the document.
        let ambiguousNames: Set<String> = ["null", "true", "false", "yes", "no", "on", "off", "y", "n"]
        let nameScalar = skill.name.first?.isNumber == true || ambiguousNames.contains(skill.name)
            ? try quoted(skill.name) : skill.name
        var fields = ["---", "name: \(nameScalar)", "description: \(try quoted(skill.description))"]
        if markdownTitle(in: skill.instructions) != skill.title {
            fields.append("title: \(try quoted(skill.title))")
        }
        fields.append("---")
        // One blank separator after the front matter. The original Markdown body is unchanged.
        let document = fields.joined(separator: "\n") + "\n\n" + skill.instructions
        let data = Data(document.utf8)
        guard data.count <= maximumBytes else { throw SkillLibraryError.documentTooLarge }
        return data
    }

    static func decode(_ data: Data) throws -> ChatSkill {
        guard data.count <= maximumBytes else { throw SkillLibraryError.documentTooLarge }
        guard var text = String(data: data, encoding: .utf8), !text.contains("\0") else {
            throw SkillLibraryError.invalidDocument
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        // Isolate only the header's newline conventions; retain the exact Markdown body.
        guard let firstBreak = text.firstIndex(where: isDocumentLineBreak),
              text[..<firstBreak].trimmingCharacters(in: .whitespacesAndNewlines) == "---" else {
            throw SkillLibraryError.invalidFrontMatter
        }
        var lineStart = text.index(after: firstBreak)
        var header: [String] = []
        var bodyStart: String.Index?
        while lineStart < text.endIndex {
            let end = text[lineStart...].firstIndex(where: isDocumentLineBreak) ?? text.endIndex
            let line = String(text[lineStart..<end])
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if line.first?.isWhitespace == false, trimmed == "---" || trimmed == "..." {
                bodyStart = end < text.endIndex ? text.index(after: end) : end
                break
            }
            header.append(line)
            guard end < text.endIndex else { break }
            lineStart = text.index(after: end)
        }
        guard var bodyStart else { throw SkillLibraryError.invalidFrontMatter }
        // Consume a conventional empty separator line (if present).
        if bodyStart < text.endIndex, isDocumentLineBreak(text[bodyStart]) {
            bodyStart = text.index(after: bodyStart)
        }
        let instructions = String(text[bodyStart...])
        let metadata = try SkillYAMLMetadata.parse(header)
        guard let name = metadata["name"], !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SkillLibraryError.missingMetadata("name")
        }
        guard let description = metadata["description"], !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SkillLibraryError.missingMetadata("description")
        }
        let title = metadata["title"].flatMap { value in
            value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        } ?? markdownTitle(in: instructions) ?? ChatSkill.normalizedName(name).split(separator: "-").joined(separator: " ")
        return try ChatSkill(name: name, title: title, description: description, instructions: instructions).validated()
    }

    static func read(from url: URL) throws -> ChatSkill {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<ChatSkill, Error>?
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readingURL in
            result = Result {
                let handle = try FileHandle(forReadingFrom: readingURL)
                defer { try? handle.close() }
                var data = Data()
                while data.count <= maximumBytes,
                      let chunk = try handle.read(upToCount: maximumBytes + 1 - data.count), !chunk.isEmpty {
                    data.append(chunk)
                }
                return try decode(data)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw SkillLibraryError.invalidDocument }
        return try result.get()
    }

    private static func quoted(_ value: String) throws -> String {
        // JSON string literals are a valid subset of YAML double-quoted scalars.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func isDocumentLineBreak(_ character: Character) -> Bool {
        character == "\n" || character == "\r\n" || character == "\r"
    }

    private static func markdownTitle(in instructions: String) -> String? {
        // ATX title from the document; an explicit `title` field overrides it on import.
        instructions.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("# ") }).flatMap {
            let title = $0.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? nil : title
        }
    }
}

private enum SkillYAMLMetadata {
    private static let supportedKeys: Set<String> = ["name", "description", "title"]

    static func parse(_ lines: [String]) throws -> [String: String] {
        var fields: [String: String] = [:]
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard indentation(of: line) == 0, let colon = line.firstIndex(of: ":") else {
                throw SkillLibraryError.invalidFrontMatter
            }
            var key = line[..<colon].trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("\"") || key.hasPrefix("'") { key = try quotedScalar(key) }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            var continuation: [String] = []
            while index < lines.count {
                let next = lines[index]
                guard next.trimmingCharacters(in: .whitespaces).isEmpty || indentation(of: next) > 0 else { break }
                continuation.append(next)
                index += 1
            }
            // Unknown metadata and its indented values are not interpreted.
            guard supportedKeys.contains(key) else { continue }
            guard fields[key] == nil else { throw SkillLibraryError.invalidFrontMatter }
            fields[key] = try scalar(value, continuation: continuation)
        }
        return fields
    }

    private static func scalar(_ value: String, continuation: [String]) throws -> String {
        if value.hasPrefix("\"") || value.hasPrefix("'") {
            return try quotedScalar(([value] + continuation).joined(separator: "\n"))
        }
        if value.hasPrefix("|") || value.hasPrefix(">") {
            return try blockScalar(value, continuation: continuation)
        }
        // No collections, aliases, anchors or tags are accepted in the three scalar fields.
        guard !["[", "{", "*", "&", "!"].contains(where: { value.hasPrefix($0) }) else {
            throw SkillLibraryError.invalidFrontMatter
        }
        let lines = ([value] + continuation.map { $0.trimmingCharacters(in: .whitespaces) })
            .filter { !$0.hasPrefix("#") }
            .map { stripComment($0) }
        return folded(lines)
    }

    private static func indentation(of line: String) -> Int {
        line.prefix(while: { $0 == " " }).count
    }

    private static func stripComment(_ value: String) -> String {
        var precededByWhitespace = true
        for index in value.indices {
            let character = value[index]
            if character == "#", precededByWhitespace {
                return value[..<index].trimmingCharacters(in: .whitespaces)
            }
            precededByWhitespace = character.isWhitespace
        }
        return value.trimmingCharacters(in: .whitespaces)
    }

    private static func blockScalar(_ value: String, continuation: [String]) throws -> String {
        let header = stripComment(value)
        guard let style = header.first, style == "|" || style == ">" else { throw SkillLibraryError.invalidFrontMatter }
        var explicitIndent: Int?
        var chomping: Character?
        for character in header.dropFirst() {
            if let digit = character.wholeNumberValue, (1...9).contains(digit), explicitIndent == nil {
                explicitIndent = digit
            } else if (character == "+" || character == "-"), chomping == nil {
                chomping = character
            } else {
                throw SkillLibraryError.invalidFrontMatter
            }
        }
        let indent = explicitIndent ?? continuation.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
            .map { indentation(of: $0) } ?? 1
        let lines = try continuation.map { line -> String in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return "" }
            guard indentation(of: line) >= indent else { throw SkillLibraryError.invalidFrontMatter }
            return String(line.dropFirst(indent))
        }
        let text = (style == "|" ? lines.joined(separator: "\n") : folded(lines)) + "\n"
        if chomping == "+" { return text }
        let stripped = String(text.reversed().drop(while: { $0 == "\n" }).reversed())
        return chomping == "-" || stripped.isEmpty ? stripped : stripped + "\n"
    }

    private static func folded(_ lines: [String]) -> String {
        guard !lines.isEmpty else { return "" }
        var result = lines[0]
        for i in 1..<lines.count {
            let previous = lines[i - 1]
            let current = lines[i]
            let preserve = previous.hasPrefix(" ") || current.hasPrefix(" ")
            if preserve || previous.isEmpty {
                result += "\n"
            } else if !current.isEmpty {
                result += " "
            }
            // The first blank after a normal line consumes its folded break;
            // additional blanks and the following line produce literal newlines.
            result += current
        }
        return result
    }

    private static func quotedScalar(_ source: String) throws -> String {
        let characters = Array(source.unicodeScalars)
        guard let quote = characters.first, quote == "\"" || quote == "'" else {
            throw SkillLibraryError.invalidFrontMatter
        }
        let escapes: [Unicode.Scalar: Unicode.Scalar] = [
            "0": "\0", "a": "\u{7}", "b": "\u{8}", "t": "\t", "n": "\n", "v": "\u{B}",
            "f": "\u{C}", "r": "\r", "e": "\u{1B}", " ": " ", "\"": "\"", "/": "/", "\\": "\\",
            "N": "\u{85}", "_": "\u{A0}", "L": "\u{2028}", "P": "\u{2029}"
        ]
        var output = ""
        var index = 1
        while index < characters.count {
            let char = characters[index]
            index += 1
            if char == quote {
                if quote == "'", index < characters.count, characters[index] == "'" {
                    output += "'"
                    index += 1
                    continue
                }
                let trailing = String(String.UnicodeScalarView(characters[index...]))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard trailing.isEmpty || trailing.hasPrefix("#") else { throw SkillLibraryError.invalidFrontMatter }
                return output
            }
            if char == "\\", quote == "\"" {
                guard index < characters.count else { throw SkillLibraryError.invalidFrontMatter }
                let escaped = characters[index]
                index += 1
                if escaped == "\n" {
                    while index < characters.count, characters[index] == " " || characters[index] == "\t" { index += 1 }
                } else if let value = escapes[escaped] {
                    output.unicodeScalars.append(value)
                } else if escaped == "x" || escaped == "u" || escaped == "U" {
                    let count = escaped == "x" ? 2 : escaped == "u" ? 4 : 8
                    var code = try readHex(in: characters, index: &index, count: count)
                    // Also accept JSON-compatible surrogate pairs in YAML double-quoted scalars.
                    if (0xD800...0xDBFF).contains(code), escaped == "u" {
                        guard index + 2 <= characters.count, characters[index] == "\\", characters[index + 1] == "u" else {
                            throw SkillLibraryError.invalidFrontMatter
                        }
                        index += 2
                        let low = try readHex(in: characters, index: &index, count: 4)
                        guard (0xDC00...0xDFFF).contains(low) else { throw SkillLibraryError.invalidFrontMatter }
                        code = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)
                    }
                    guard let scalar = Unicode.Scalar(code) else { throw SkillLibraryError.invalidFrontMatter }
                    output.unicodeScalars.append(scalar)
                } else {
                    throw SkillLibraryError.invalidFrontMatter
                }
                continue
            }
            if char == "\n" {
                while output.last == " " || output.last == "\t" { output.removeLast() }
                var breaks = 1
                while index < characters.count {
                    if characters[index] == "\n" {
                        breaks += 1
                    } else if characters[index] != " " && characters[index] != "\t" {
                        break
                    }
                    index += 1
                }
                output += breaks == 1 ? " " : String(repeating: "\n", count: breaks - 1)
            } else {
                output.unicodeScalars.append(char)
            }
        }
        throw SkillLibraryError.invalidFrontMatter
    }

    private static func readHex(in characters: [Unicode.Scalar], index: inout Int, count: Int) throws -> UInt32 {
        guard index + count <= characters.count else { throw SkillLibraryError.invalidFrontMatter }
        let digits = String(String.UnicodeScalarView(characters[index..<(index + count)]))
        guard let value = UInt32(digits, radix: 16) else { throw SkillLibraryError.invalidFrontMatter }
        index += count
        return value
    }
}
