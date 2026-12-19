import Foundation

/// A grammar-constrained request to create a local skill. Validation and durable writes
/// are shared with the library so a model cannot bypass the manual editor's rules.
struct SkillWriteRequest: Decodable {
    let name: String
    let title: String
    let description: String
    let instructions: String

    private enum CodingKeys: String, CodingKey {
        case tool, name, title, description, instructions
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard try fields.decode(String.self, forKey: .tool) == ChatTool.writeSkill.rawValue else {
            throw DecodingError.dataCorruptedError(forKey: .tool, in: fields, debugDescription: "Expected write_skill")
        }
        name = try fields.decode(String.self, forKey: .name)
        title = try fields.decode(String.self, forKey: .title)
        description = try fields.decode(String.self, forKey: .description)
        instructions = try fields.decode(String.self, forKey: .instructions)
    }

    func skill(requestedName: String?) -> ChatSkill {
        ChatSkill(name: requestedName ?? name, title: title, description: description, instructions: instructions)
    }

    static let requestSchema = #"{"tool":"write_skill","name":"<name>","title":"<title>","description":"<description>","instructions":"<Markdown instructions>"}"#

    static func creationPrompt(request: String, requestedName: String?, customDescription: String?) -> String {
        let nameRule = requestedName.map { "The JSON name must be \($0)." }
            ?? "Choose a short unique lowercase name, using letters, numbers and single hyphens, at most 64 characters without @."
        let toolInstructions = customDescription.map { "Tool instructions:\n\($0)\n\n" } ?? ""
        // A concrete example can cause smaller models to copy its contents instead of
        // writing the requested skill. The grammar already specifies the JSON schema.
        return """
        \(toolInstructions)User request:
        \(request)

        Create only the reusable skill described by the request. \(nameRule) Fill title with the requested skill's title, description with what it does, and instructions with the exact behavior the user wants in future conversations. Do not perform that behavior now. Write these fields in the user's language. Output only the JSON tool request.
        """
    }

    static let grammarOption = #""\"write_skill\"" ws "," ws "\"name\"" ws ":" ws skill-name ws "," ws "\"title\"" ws ":" ws string ws "," ws "\"description\"" ws ":" ws string ws "," ws "\"instructions\"" ws ":" ws string"#
    static let nameGrammar = #"skill-name ::= "\"" [a-z0-9]+ ("-" [a-z0-9]+)* "\"""#
}
