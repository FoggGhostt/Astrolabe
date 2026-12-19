import Foundation

enum SkillPrompt {
    static func content(
        for request: String,
        skills: [ChatSkill],
        literal: (String) -> String = { $0 }
    ) -> String {
        guard !skills.isEmpty else { return request }

        let instructions = skills.map { skill in
            """
            The user explicitly selected the skill \(skill.mention) for this message. Follow the skill instructions to answer that request.
            \(literal(skill.instructions))
            """
        }.joined(separator: "\n\n")

        // Keep the selected instructions last, immediately before the assistant's
        // turn. This also helps small instruction-tuned models follow the skill.
        return """
        User request:
        \(request)

        \(instructions)
        """
    }
}
