import Foundation

enum SkillPrompt {
    enum Purpose: Equatable, Sendable {
        case reply
        case tool
    }

    static func content(
        for request: String,
        skills: [ChatSkill],
        purpose: Purpose = .reply,
        literal: (String) -> String = { $0 }
    ) -> String {
        guard !skills.isEmpty else { return request }

        if purpose == .tool {
            let instructions = skills.map { skill in
                "Skill \(skill.mention):\n\(literal(skill.instructions))"
            }.joined(separator: "\n\n")
            // A tool already has an execution stage and a required output format.
            // Apply the skill's content requirements within that stage; the app runs tools.
            return """
            The user selected these skills for the task. Use their relevant instructions to guide the content. The application executes tools. Follow the tool task and its required output format below; do not simulate tool execution or claim a result that is not provided.

            \(instructions)

            Tool task:
            \(request)
            """
        }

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
