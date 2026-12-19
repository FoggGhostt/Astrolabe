import Foundation

/// Skill commands are recognized as complete standalone @tokens. The broader
/// token alphabet intentionally keeps an invalid suffix (such as `_other` or
/// Cyrillic letters) attached to its token instead of resolving a known prefix.
enum SkillMentions {
    struct Match: Equatable {
        let range: NSRange
        let skill: ChatSkill
    }

    struct ActiveToken: Equatable {
        let range: NSRange
        let query: String
    }

    private static let tokenPattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}\p{M}_@.+%\-])@([\p{L}\p{N}\p{M}_\-]*)(?![\p{L}\p{N}\p{M}_@\-])"#
    )

    private static func tokens(in text: String) -> [NSTextCheckingResult] {
        tokenPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    static func matches(in text: String, skills: [ChatSkill]) -> [Match] {
        guard !skills.isEmpty, text.contains("@") else { return [] }
        let byName = Dictionary(skills.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let source = text as NSString
        return tokens(in: text).compactMap { token in
            let name = source.substring(with: token.range(at: 1)).lowercased()
            guard let skill = byName[name] else { return nil }
            return Match(range: token.range, skill: skill)
        }
    }

    /// Returns unique skills in the order they were first invoked in the message.
    static func resolve(in text: String, skills: [ChatSkill]) -> [ChatSkill] {
        var names: Set<String> = []
        return matches(in: text, skills: skills).compactMap { match in
            names.insert(match.skill.name).inserted ? match.skill : nil
        }
    }

    /// The query is the part before the caret. The replacement range includes
    /// the rest of the token, so completing a mention in the middle keeps the
    /// rest of the message intact. An active selection is not an autocomplete.
    static func activeToken(in text: String, selection: NSRange?) -> ActiveToken? {
        guard let selection, selection.location != NSNotFound, selection.length == 0,
              selection.location <= text.utf16.count, text.contains("@") else { return nil }
        for token in tokens(in: text) {
            let start = token.range.location + 1
            guard (start...NSMaxRange(token.range)).contains(selection.location) else { continue }
            let queryRange = NSRange(location: start, length: selection.location - start)
            guard let range = Range(queryRange, in: text) else { return nil }
            return ActiveToken(range: token.range, query: String(text[range]))
        }
        return nil
    }

    static func suggestions(for query: String, skills: [ChatSkill]) -> [ChatSkill] {
        guard !query.isEmpty else { return skills }
        return skills.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query)
        }
    }
}
