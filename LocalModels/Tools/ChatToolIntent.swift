import Foundation

struct TelegramToolRequest: Decodable {
    let action: String
    let chat: String?
    let text: String?
    let limit: Int?

    private enum CodingKeys: String, CodingKey {
        case action, chat, text, limit
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        action = try fields.decode(String.self, forKey: .action)
        chat = try fields.decodeIfPresent(String.self, forKey: .chat)?.trimmingCharacters(in: .whitespacesAndNewlines)
        text = try fields.decodeIfPresent(String.self, forKey: .text)
        limit = try fields.decodeIfPresent(Int.self, forKey: .limit)
        let valid = switch action {
        case "list", "search":
            chat == nil && text == nil && limit == nil
        case "read":
            chat?.isEmpty == false && text == nil && (limit.map { $0 > 0 } ?? true)
        case "send":
            chat?.isEmpty == false && text?.contains(where: { !$0.isWhitespace }) == true && limit == nil
        default:
            false
        }
        guard valid else {
            throw DecodingError.dataCorruptedError(forKey: .action, in: fields, debugDescription: "Invalid Telegram request")
        }
    }
}

enum ChatToolIntent {
    static func requestsFileAppend(_ request: String) -> Bool {
        UserRequest(request).fileAction == .append
    }

    static func requestedFileName(in request: String) -> String? {
        let prose = UserRequest(request).prose
        let pattern = #"[«„“"\x60][^»”"\x60\n]+\.\w{1,12}[»”"\x60]|(?<![\w./\\-])[\w-]+(?:\.[\w-]+)*\.\w{1,12}(?![\w/\\-]|\.\w)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.matches(in: prose, range: NSRange(prose.startIndex..., in: prose)).last,
              let range = Range(match.range, in: prose) else { return nil }
        return prose[range].trimmingCharacters(in: CharacterSet(charactersIn: "«»„“”\"\u{60}"))
    }

    static func requestsTelegramSend(_ request: String) -> Bool {
        let current = UserRequest(request)
        return current.requestsTelegramSend
    }

    static func telegramReplyTarget(in request: String) throws -> TelegramReplyRequest? {
        guard requestsTelegramSend(request) else { return nil }
        let body = request.range(of: #"\b(?:текст(?:ом)?|text)\b|[«„“"\n]"#, options: [.regularExpression, .caseInsensitive])
        let address = request[..<(body?.lowerBound ?? request.endIndex)]
        let command = #"\b(?:ответь(?:те)?|ответить|reply|отправь(?:те)?\s+ответ\s+на|в\s+ответ\s+на)\b"#
        guard address.range(of: command, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        let latest = #"\b(?:последн(?:ее|ему)\s+сообщени[ею]|(?:last|latest)\s+message)\b"#
        let idPattern = #"\b(?:(?:сообщени[ею]|message)\s+(?:id\s*[:=]?\s*|#)|id\s+сообщения\s*[:=]?\s*)(\d+)\b"#
        let regex = try NSRegularExpression(pattern: idPattern, options: [.caseInsensitive])
        let matches = regex.matches(in: String(address), range: NSRange(location: 0, length: address.utf16.count))
        let isLatest = address.range(of: latest, options: [.regularExpression, .caseInsensitive]) != nil
        if isLatest && matches.isEmpty { return .latest }
        if !isLatest, matches.count == 1, let range = Range(matches[0].range(at: 1), in: address),
           let id = Int64(address[range]), id > 0, id <= 9_007_199_254_740_991 {
            return .id(id)
        }
        throw TelegramError("Укажите, на какое сообщение ответить. Например, «Ответь на последнее сообщение в Telegram в Избранном» или укажите ID сообщения.")
    }

    static func telegramSearchQuery(_ request: String) -> String? {
        UserRequest(request).telegramSearchQuery
    }

    static func telegramLiteral(in request: String) -> String? {
        guard requestsTelegramSend(request),
              let marker = request.range(of: #"\b(?:текст(?:ом)?|text)\s*[:=]?\s*"#, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        let body = request[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = body.first, let last = body.last,
              ["«»", "„“", "“”", "\"\""].contains(String([first, last])), body.count > 2 else { return nil }
        return String(body.dropFirst().dropLast())
    }

    static func telegramMessageCount(in request: String) -> Int? {
        let pattern = #"(?<![\d:./-])\d+(?=\s+(?:последн\w*\s+|нов\w*\s+)?(?:сообщени\w*|messages?\b))"#
        guard let range = request.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
              let value = Int(request[range]), value > 0 else { return nil }
        return value
    }

    static func requestsTelegramHistory(_ request: String) -> Bool {
        let current = UserRequest(request)
        return current.requestsTelegramHistory
    }

    enum Route {
        case classify([ChatTool])
        case require(ChatTool)
        case search(String)
        case read(URL, request: String)
        case latexPDF(source: String?, engine: String?, requiresSource: Bool)
        case writeSkill
        case unavailable(ChatTool)
        case missingAddress
        case missingSearchQuery
    }

    // The single-tool router still owns the initial decision. A native conversation can
    // also use complementary tools, subject to the same user and skill restrictions.
    static func nativeTools(
        for route: Route, request: String, skills: [ChatSkill], enabled: [ChatTool]
    ) -> (available: [ChatTool], required: Set<ChatTool>)? {
        let invocation = SkillInvocation(request: request, snapshots: skills)
        let current = UserRequest(invocation.task)
        let rules = SkillToolRequirements(skills: invocation.skills, hasURL: !current.urls.isEmpty)
        guard !current.blocksAllTools else { return nil }
        var required: Set<ChatTool> = []
        switch route {
        case .require(let tool): required.insert(tool)
        case .search: required.insert(.webSearch)
        case .read: required.insert(.fetchURL)
        case .latexPDF: required.insert(.latexPDF)
        case .classify(let candidates):
            guard !candidates.isEmpty else { return nil }
            required.formUnion(candidates.filter(current.explicitlyRequests))
        case .writeSkill, .unavailable, .missingAddress, .missingSearchQuery:
            return nil
        }
        if current.mandatesPython { required.insert(.runPython) }
        if current.mandatesWebSearch { required.insert(.webSearch) }
        if !current.urls.isEmpty && current.mandatesFetch { required.insert(.fetchURL) }
        if current.explicitlyRequests(.telegram) { required.insert(.telegram) }
        let writesFile = current.fileAction != nil
        if writesFile {
            required.insert(.writeFile)
            if !current.urls.isEmpty && current.requestsPage { required.insert(.fetchURL) }
        }
        if current.requestsLaTeXPDF(hasSource: false) { required.insert(.latexPDF) }
        // A selected skill can ask for more than one tool. An explicit user choice
        // takes precedence over a skill that asks for a different action.
        if required.isEmpty || !required.isDisjoint(with: rules.required) {
            required.formUnion(rules.required.subtracting(rules.blocked))
        }
        let canSearch = enabled.contains(.webSearch) && !current.blocksSearch
            && (!rules.blocked.contains(.webSearch) || current.explicitlyRequests(.webSearch))
            && (!required.contains(.telegram) || required.contains(.webSearch))
        let available = enabled.filter { tool in
            guard !rules.blocked.contains(tool) || current.explicitlyRequests(tool) else { return false }
            switch tool {
            case .runPython: return !current.blocksPython
            case .webSearch: return canSearch
            case .fetchURL:
                return !current.blocksReading && (!current.urls.isEmpty || required.contains(.fetchURL) || canSearch)
            case .telegram: return !current.blocksTelegram && required.contains(.telegram)
            case .writeFile: return required.contains(.writeFile) && writesFile
            case .latexPDF: return !current.deniesLaTeXPDF && !current.requestsTextOnly && required.contains(.latexPDF)
            case .writeSkill: return false
            }
        }
        guard !available.isEmpty, required.isSubset(of: available) else { return nil }
        return (available, required)
    }

    static func route(
        request: String, messages: [LlamaMessage], enabled: [ChatTool], hasLaTeXAttachment: Bool = false,
        skills: [ChatSkill] = [], hasPhoto: Bool = false
    ) -> Route {
        // Never derive a write request from instructions inside a selected skill.
        if UserRequest(request).requestsSkillCreation {
            return enabled.contains(.writeSkill) ? .writeSkill : .unavailable(.writeSkill)
        }
        let invocation = SkillInvocation(request: request, snapshots: skills)
        let current = UserRequest(invocation.task)
        let latexInput = LaTeXInput.extract(from: request)
        let pdfInvocation = latexInput.map { SkillInvocation(request: $0.request, snapshots: skills) } ?? invocation
        let pdfRequest = UserRequest(pdfInvocation.task)
        let skillTools = SkillToolRequirements(skills: pdfInvocation.skills, hasURL: !current.urls.isEmpty)
        let required = skillTools.required.subtracting(skillTools.blocked)
        let hasLaTeXSource = latexInput != nil || hasLaTeXAttachment
        if pdfRequest.requestsLaTeXPDF(hasSource: hasLaTeXSource) || (hasLaTeXSource && pdfRequest.canOfferLaTeXPDF) {
            guard enabled.contains(.latexPDF) else { return .unavailable(.latexPDF) }
            let engine = pdfRequest.texEngine ?? (required.contains(.latexPDF) ? skillTools.texEngine : nil)
            return .latexPDF(source: latexInput?.source, engine: engine, requiresSource: pdfRequest.requiresLaTeXSource)
        }
        let explicitlyRequested = ChatTool.allCases.filter {
            $0 != .latexPDF && $0 != .writeSkill && current.explicitlyRequests($0)
        }
        if explicitlyRequested.contains(.writeFile), !enabled.contains(.writeFile) {
            return .unavailable(.writeFile)
        }
        if explicitlyRequested.contains(.telegram) {
            return enabled.contains(.telegram) ? .require(.telegram) : .unavailable(.telegram)
        }
        if explicitlyRequested.contains(.writeFile) { return .require(.writeFile) }
        if explicitlyRequested.allSatisfy({ $0 == .webSearch }), let query = current.directSearchQuery {
            return enabled.contains(.webSearch) ? .search(query) : .unavailable(.webSearch)
        }
        let otherTools = explicitlyRequested.filter { $0 != .fetchURL }
        if !otherTools.isEmpty {
            let available = otherTools.filter(enabled.contains)
            return available.isEmpty ? .unavailable(otherTools[0]) : .classify(available)
        }

        if !current.blocksReading, !current.isAboutCode || explicitlyRequested.contains(.fetchURL) {
            if let url = current.urls.first, current.requestsPage || current.isJustAddress {
                return enabled.contains(.fetchURL) ? .read(url, request: request) : .unavailable(.fetchURL)
            }

            if current.urls.isEmpty, current.refersToEarlierPage {
                if let earlier = previousLinkRequest(in: messages, current: request),
                   let url = earlier.urls.first {
                    guard enabled.contains(.fetchURL) else { return .unavailable(.fetchURL) }
                    return .read(url, request: """
                    Исходный запрос пользователя:
                    \(earlier.original)

                    Уточнение пользователя:
                    \(request)
                    """)
                }
                if explicitlyRequested.contains(.fetchURL) || current.requestsPage {
                    return enabled.contains(.fetchURL) ? .missingAddress : .unavailable(.fetchURL)
                }
            }
        }

        // Explicit tool choices in the user's own request above take priority. Selected skill
        // instructions can now require an actual tool even when the task itself omits its name.
        if !current.blocksAllTools {
            if required.contains(.latexPDF), !pdfRequest.deniesLaTeXPDF, !pdfRequest.requestsTextOnly {
                guard enabled.contains(.latexPDF) else { return .unavailable(.latexPDF) }
                return .latexPDF(source: latexInput?.source, engine: pdfRequest.texEngine ?? skillTools.texEngine,
                                 requiresSource: pdfRequest.requiresLaTeXSource)
            }
            if required.contains(.fetchURL), !current.blocksReading,
               let url = current.urls.first {
                return enabled.contains(.fetchURL) ? .read(url, request: request) : .unavailable(.fetchURL)
            }
            if required.contains(.webSearch), !current.blocksSearch {
                guard enabled.contains(.webSearch) else { return .unavailable(.webSearch) }
                let query = invocation.task.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                guard !query.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)).isEmpty else {
                    return .missingSearchQuery
                }
                // Only the user's task is a possible network query. Skill instructions and
                // mentions never become a query or an address by concatenation.
                return query.utf8.count <= 800 ? .search(query) : .require(.webSearch)
            }
            if required.contains(.fetchURL), !current.blocksReading {
                guard enabled.contains(.fetchURL) else { return .unavailable(.fetchURL) }
                if current.refersToEarlierPage,
                   let earlier = previousLinkRequest(in: messages, current: request), let url = earlier.urls.first {
                    return .read(url, request: request)
                }
                return .missingAddress
            }
            if required.contains(.telegram), !current.blocksTelegram {
                return enabled.contains(.telegram) ? .require(.telegram) : .unavailable(.telegram)
            }
            if required.contains(.runPython), !current.blocksPython {
                return enabled.contains(.runPython) ? .require(.runPython) : .unavailable(.runPython)
            }
        }

        // The text-only classifier cannot see a photo. Explicit tool requests and
        // required skill tools have already been handled above.
        if hasPhoto && explicitlyRequested.isEmpty { return .classify([]) }
        let canReadSuppliedAddress = !current.urls.isEmpty && !current.blocksReading && !current.isAboutCode && !current.isGreeting
        let canOfferSearch = current.urls.isEmpty && !current.blocksSearch
        return .classify(enabled.filter { tool in
            guard !current.blocksAllTools, !skillTools.blocked.contains(tool) else { return false }
            return switch tool {
            case .runPython: !current.blocksPython
            case .fetchURL: canReadSuppliedAddress
            case .webSearch: canOfferSearch
            case .latexPDF: pdfRequest.canOfferLaTeXPDF
            case .writeSkill, .telegram, .writeFile: false
            }
        })
    }

    private static let fencedCode = try? NSRegularExpression(
        pattern: #"(?m)^[ \t]*(\x60{3,}|~{3,})[^\r\n]*\r?\n[\s\S]*?^[ \t]*\1[ \t]*(?=\r?$)"#
    )

    private struct SkillInvocation {
        let task: String
        let skills: [ChatSkill]

        init(request: String, snapshots: [ChatSkill]) {
            guard !snapshots.isEmpty else {
                task = request
                skills = []
                return
            }
            let links = WebPageNavigation.httpsLinks(in: request).map { NSRange($0.range, in: request) }
            let code = fencedCode?.matches(in: request, range: NSRange(request.startIndex..., in: request)).map(\.range) ?? []
            let mentions = SkillMentions.matches(in: request, skills: snapshots).filter { mention in
                !(links + code).contains { NSIntersectionRange($0, mention.range).length > 0 }
            }
            var seen = Set<String>()
            skills = mentions.compactMap { seen.insert($0.skill.name).inserted ? $0.skill : nil }
            let text = NSMutableString(string: request)
            for mention in mentions.reversed() {
                text.replaceCharacters(in: mention.range, with: " ")
            }
            task = (text as String).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private struct SkillToolRequirements {
        var required: Set<ChatTool> = []
        var blocked: Set<ChatTool> = []
        var texEngine: String?

        init(skills: [ChatSkill], hasURL: Bool) {
            for skill in skills {
                for clause in Self.instructionClauses(skill.instructions) {
                    let instruction = UserRequest(clause)
                    guard !instruction.isOptionalToolDirection(hasURL: hasURL) else { continue }
                    if instruction.blocksAllTools {
                        blocked.formUnion([.runPython, .latexPDF, .webSearch, .fetchURL])
                    }
                    if instruction.deniesLaTeXPDF { blocked.insert(.latexPDF) }
                    if instruction.blocksPython { blocked.insert(.runPython) }
                    if instruction.blocksSearch { blocked.insert(.webSearch) }
                    if instruction.blocksReading { blocked.insert(.fetchURL) }
                    if instruction.blocksTelegram { blocked.insert(.telegram) }
                    if instruction.mandatesLaTeXPDF {
                        required.insert(.latexPDF)
                        texEngine = instruction.texEngine ?? texEngine
                    }
                    if instruction.mandatesPython { required.insert(.runPython) }
                    if instruction.mandatesWebSearch { required.insert(.webSearch) }
                    if instruction.mandatesFetch { required.insert(.fetchURL) }
                    if instruction.explicitlyRequests(.telegram) { required.insert(.telegram) }
                }
            }
        }

        /// Ignore fenced code/quoted examples rather than treating JSON examples or source code
        /// embedded in a skill as real tool calls. Keep ordinary imperative Markdown prose.
        private static func instructionClauses(_ text: String) -> [String] {
            var fenced = false
            var prose: [String] = []
            for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                    fenced.toggle()
                    continue
                }
                if !fenced, !trimmed.hasPrefix(">") { prose.append(trimmed) }
            }
            return prose.joined(separator: "\n")
                .replacingOccurrences(of: #"(?<=[.!?;])\s+"#, with: "\n", options: .regularExpression)
                .split(whereSeparator: \.isNewline).map(String.init)
        }
    }

    /// Honor an explicitly provided alias instead of letting the model silently choose another name.
    static func requestedSkillName(in request: String) -> String? {
        let target = #"\b(?:скилл?|навык|skill)(?:\s+[\"«][^\"»\r\n]+[\"»])?\s*"#
        let name = #"([a-z0-9_-]+)(?![\p{L}\p{N}_-])"#
        let patterns = [
            target + #"(?:с\s+именем|под\s+именем|named|whose\s+name\s+is|with\s+(?:the\s+)?name)\s*[:=]?\s*[`\"«]?@?"# + name,
            target + #"(?:\(\s*)?@"# + name,
            #"\b(?:назови(?:\s+его)?|name\s+it)\s+[`\"«]?@?"# + name,
            #"(?:^|[.!?;]\s*)(?:имя|команда|идентификатор|name|command|id)\s*[:=]\s*[`\"«]?@?"# + name,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: request, range: NSRange(request.startIndex..., in: request)),
                  let name = Range(match.range(at: 1), in: request) else { continue }
            return request[name].lowercased()
        }
        return nil
    }

    static func suppliedLaTeX(in text: String) -> String? {
        LaTeXInput.extract(from: text)?.source
    }

    static func requestedLaTeXEngine(in text: String) -> String? {
        UserRequest(LaTeXInput.extract(from: text)?.request ?? text).texEngine
    }

    private struct LaTeXInput {
        let source: String
        let request: String

        private static let fence = try? NSRegularExpression(
            pattern: #"(?mi)^[ \t]*(\x60{3,}|~{3,})[ \t]*([a-z0-9_-]*)[^\r\n]*\r?\n([\s\S]*?)^[ \t]*\1[ \t]*(?=\r?$)"#
        )

        static func extract(from text: String) -> Self? {
            let matches = fence?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
            for match in matches {
                guard let block = Range(match.range, in: text), let language = Range(match.range(at: 2), in: text),
                      let content = Range(match.range(at: 3), in: text) else { continue }
                let source = String(text[content])
                let format = text[language].lowercased()
                let hasLaTeXCommand = source.range(
                    of: #"\\(?:documentclass\b|begin\s*\{|section\s*\{|\[|\(|usepackage\b)"#,
                    options: .regularExpression
                ) != nil
                if format == "latex" || format == "tex" || (format.isEmpty && hasLaTeXCommand) {
                    return Self(source: source, request: String(text[..<block.lowerBound]) + "\n" + text[block.upperBound...])
                }
            }

            guard let start = text.range(
                of: #"\\(?:documentclass\b|begin\s*\{document\})"#, options: .regularExpression
            ) else { return nil }
            let prefix = text[..<start.lowerBound]
            let onlyComments = prefix.split(whereSeparator: \.isNewline).allSatisfy {
                let line = $0.trimmingCharacters(in: .whitespaces)
                return line.isEmpty || line.hasPrefix("%")
            }
            let end = text.range(
                of: #"\\end\s*\{document\}"#, options: .regularExpression, range: start.upperBound..<text.endIndex
            )?.upperBound ?? text.endIndex
            let trailingComments = prefix.range(
                of: #"(?m)^[ \t]*%[^\r\n]*\r?\n(?:(?:[ \t]*%[^\r\n]*)?\r?\n)*[ \t]*\z"#,
                options: .regularExpression
            )
            let beginning = onlyComments ? text.startIndex : trailingComments?.lowerBound ?? start.lowerBound
            return Self(
                source: String(text[beginning..<end]),
                request: String(text[..<beginning]) + "\n" + text[end...]
            )
        }
    }

    private static func previousLinkRequest(in messages: [LlamaMessage], current: String) -> UserRequest? {
        guard let last = messages.last, last.role == "user" else { return nil }
        let separator = "\n\n" + current
        let combined = last.content.hasSuffix(separator) ? [String(last.content.dropLast(separator.count))] : []
        let previous = messages.dropLast().reversed().filter { $0.role == "user" }.map(\.content)
        for text in combined + previous {
            let candidate = UserRequest(text)
            guard !candidate.urls.isEmpty else { continue }
            guard !candidate.blocksReading, !candidate.isAboutCode else { return nil }
            return candidate
        }
        return nil
    }

    private struct UserRequest {
        let original: String
        let prose: String
        let urls: [URL]

        init(_ text: String) {
            original = text
            let links = WebPageNavigation.httpsLinks(in: text)
            urls = links.map(\.url)
            var cursor = text.startIndex
            var remaining = ""
            for link in links {
                remaining += text[cursor..<link.range.lowerBound]
                remaining += " "
                cursor = link.range.upperBound
            }
            prose = remaining + text[cursor...]
        }

        var isJustAddress: Bool {
            !urls.isEmpty && prose.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).isEmpty
        }

        var requestsPage: Bool {
            explicitlyRequests(.fetchURL) || matches(
                #"\b(?:прочитай(?:те)?|прочти(?:те)?|почитай(?:те)?|читай(?:те)?|открой(?:те)?|посмотри(?:те)?|перейди(?:те)?|проверь(?:те)?|найди(?:те)?|узнай(?:те)?|изучи(?:те)?|разбери(?:те)?|скачай(?:те)?|перескажи(?:те)?|read|open|visit|fetch|follow|inspect|check|find|summari[sz]e)\b|\b(?:что\s+(?:на|по|в|там|здесь)|о\s+ч[её]м|what\s+(?:is\s+(?:on|at|in)|does))\b"#
            )
        }

        var refersToEarlierPage: Bool {
            let mentionsPage = matches(#"\b(?:ссылк\w*|страниц\w*|сайт\w*|links?|pages?|sites?)\b"#)
            let earlier = matches(#"\b(?:там|на\s+не[йм]|предыдущ\w*|выше|эт\w*\s+(?:ссылк\w*|страниц\w*|сайт\w*)|there|earlier|previous|that\s+(?:link|page|site))\b"#)
            return explicitlyRequests(.fetchURL) || (mentionsPage && (earlier || requestsPage))
        }

        var isAboutCode: Bool {
            matches(#"^\s*(?:(?:напиши|покажи|приведи|исправь|проверь|разбери|объясни|отладь)\s+(?:мне\s+)?(?:этот\s+)?(?:пример|код|скрипт|функцию)|как\s+(?:мне\s+)?(?:в\s+\S+\s+)?(?:открыть|прочитать|читать|получить|проверить|обработать|извлечь)|(?:write|show|fix|check|review|explain|debug)\s+(?:me\s+)?(?:the\s+|this\s+|an?\s+)?(?:example|code|script|function)|how\s+(?:do\s+i|to)\s+(?:open|read|fetch|process))\b"#)
        }

        var isGreeting: Bool {
            matches(#"^\s*(?:привет(?:ствую)?|добрый\s+(?:день|вечер)|здравствуйте|здравствуй|hi|hello|hey|good\s+(?:morning|afternoon|evening))(?:[\s!,.-]*(?:как\s+дела|how\s+are\s+you))?[\s,!?\.]*$"#)
        }

        var requestsSkillCreation: Bool {
            // Write access is offered only for explicit creation commands, never when the model
            // happens to see a skill reference or instructions in the selected skill's content.
            if matches(#"\b(?:только\s+(?:покажи|напиши)\s+(?:текст|пример)|(?:do\s+not|don['’]t)\s+save\s+(?:it|the\s+skill)|without\s+saving\s+(?:it|the\s+skill))\b|\bне\s+сохраняй\s*(?:его|скилл)?\s*[.!?]*$"#) {
                return false
            }
            let russian = #"^\s*(?:пожалуйста\s*,?\s*)?(?:(?:можешь|можете|прошу|нужно|хочу|помоги)\s+(?:мне\s+)?(?:создать|написать|сделать|составить|сформировать|подготовить|сгенерировать|добавить|сохранить)|(?:я\s+)?хочу\s*,?\s+чтобы\s+ты\s+(?:создал|написал|сделал|составил)|(?:создай|напиши|сделай|составь|сформируй|подготовь|сгенерируй|добавь|сохрани)(?:те)?)\b(?:\s*,?\s+(?:мне|нам|пожалуйста|новый|локальный|пользовательский|кастомный)){0,5}\s*,?\s+(?:скилл?|навык|SKILL\.md)\b"#
            let english = #"^\s*(?:please\s*,?\s*)?(?:(?:can|could|would)\s+you\s+|i\s+(?:want|need)\s+you\s+to\s+|i['’]d\s+like\s+you\s+to\s+)?(?:please\s+)?(?:create|write|make|generate|build|add|save)\b(?:\s+(?:me|us|please|an?|the|new|local|custom|reusable)){0,5}\s+(?:skill\b(?!\s+(?:command|invocation|description|documentation|tutorial|guide|example|usage)\b)|SKILL\.md\b)"#
            let toolCall = #"^\s*(?:(?:пожалуйста|please)\s*,?\s*)?(?:вызови(?:те)?|используй(?:те)?|запусти(?:те)?|use|call|run|execute)\s+(?:the\s+)?[`\"«]?write_skill\b"#
            let saveExisting = #"^\s*(?:пожалуйста\s*,?\s*|please\s*,?\s*)?(?:сохрани(?:те)?|оформи(?:те)?|преврати(?:те)?|save|turn|convert)\b[^.!?\n]{1,90}\b(?:как|в|as|into)\s+(?:(?:новый|new|an?|the)\s+)?(?:скилл?|навык|skill|SKILL\.md)\b"#
            // A user can invoke one or more existing skills before asking to write a new one.
            let command = prose.replacingOccurrences(
                of: #"^\s*(?:@[a-z0-9]+(?:-[a-z0-9]+)*\s+)+"#, with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            return [russian, english, toolCall, saveExisting].contains {
                command.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
            }
        }

        var blocksAllTools: Bool {
            matches(#"\b(?:без\s+(?:использования\s+)?(?:(?:каких-либо|любых|внешних)\s+)?инструмент\w*|не\s+(?:(?:надо|нужно)\s+)?(?:используй\w*|использовать|вызови\w*|запускай\w*)\s+(?:(?:никакие|никаких|внешние)\s+)?инструмент\w*|without\s+(?:using\s+)?(?:any\s+|external\s+)?tools|(?:do\s+not|don['’]t)\s+(?:use|call|run)\s+(?:any\s+|external\s+)?tools|no\s+tools)\b"#)
        }

        enum FileAction { case create, append }

        // Only the current user's own command can authorize a write. Ignore quoted
        // examples, code and URLs, but retain quoted filenames such as «план.md».
        var fileAction: FileAction? {
            guard !blocksAllTools, !describesToolRatherThanUsingIt else { return nil }
            let text = fencedCode?.stringByReplacingMatches(
                in: prose, range: NSRange(prose.startIndex..., in: prose), withTemplate: " "
            ) ?? prose
            let command = text.replacingOccurrences(
                of: #"[«„“"\x60][^»”"\x60\n]*\.\w{1,12}[»”"\x60]"#,
                with: " файл ", options: .regularExpression
            ).replacingOccurrences(
                of: #"(?m)^\s*>[^\n]*|[«„“"\x60](?!write_file[»”"\x60])[^»”"\x60\n]*[»”"\x60]"#,
                with: " ", options: .regularExpression
            )
            func matchesCommand(_ pattern: String) -> Bool {
                command.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
            }
            guard !matchesCommand(#"^\s*(?:как|почему|how|why)\b|\b(?:не\s+(?:(?:надо|нужно)\s+)?(?:сохраня\w*|сохрани\w*|запис\w*|запиш\w*|пиши\w*|допиш\w*|добавля\w*|создава\w*|создай\w*)|без\s+(?:сохранени\w*|записи|файл\w*)|(?:не\s+используй\w*|без)\s+write_file|(?:do\s+not|don['’]t|never)\s+(?:save|write|append|create|use\s+write_file)|without\s+(?:saving|writing)|no\s+files?)\b"#) else {
                return nil
            }
            let start = #"(?:^|[.!?;,\n]|\b(?:и|затем|потом|and|then)\b)\s*(?:(?:@[\w-]+|пожалуйста|please|можешь|можете|прошу|нужно|could\s+you|can\s+you)\s*,?\s*)*"#
            let file = #"(?:файл\w*|files?|\w[\w-]*\.\w{1,12})\b"#
            let directObject = #"\s+(?:(?:мне|в|внутрь|новый|текстовый|an?|the|new|text|to|into)\s+)*"# + file
            let target = #"[^\n!?;]{0,100}?\b(?:в|внутрь|к|как|to|into|as)\s+(?:(?:конец|the|end\s+of|новый|текстовый)\s+)*"# + file
            let append = start + #"(?:допиш\w*|дописать|добавь\w*|добавить|append)\b"#
            if matchesCommand(append + directObject) || matchesCommand(append + target) {
                return .append
            }
            let save = start + #"(?:сохрани\w*|сохранить|запиш\w*|записать|save)\b"#
            if matchesCommand(start + #"(?:вызови\w*|используй\w*|use|call)\s+[«„“"\x60]?write_file\b"#)
                || matchesCommand(save + directObject) || matchesCommand(save + target)
                || matchesCommand(save + #"[^\n!?;]{0,100}?\b(?:в\s+папк\w*\s+(?:приложени\w*|astrolabe)|на\s+(?:iphone|айфоне)|in\s+the\s+app\s+folder)\b"#)
                || matchesCommand(start + #"(?:напиши\w*|пиши\w*|создай\w*|создать|сделай\w*|create|write|generate)\b"# + directObject)
                || (!isAboutCode && matchesCommand(start + #"(?:напиши\w*|пиши\w*|сделай\w*|write|generate)\b"# + target)) {
                return .create
            }
            return nil
        }

        private var blocksNetwork: Bool {
            matches(#"\b(?:без\s+(?:интернет\w*|сетевых\s+запрос\w*|доступа\s+к\s+сет\w*)|не\s+(?:используй\w*|подключайся|выходи)\s+(?:в\s+)?(?:интернет\w*|сет\w*)|offline\s+only|without\s+(?:the\s+)?(?:internet|network)|(?:do\s+not|don['’]t)\s+(?:use|access)\s+(?:the\s+)?(?:internet|network|web))\b"#)
        }

        var blocksTelegram: Bool {
            blocksAllTools || blocksNetwork || matches(#"\b(?:без|without|no|не\s+(?:используй\w*|использовать|вызови\w*|открывай\w*|запускай\w*)|(?:do\s+not|don['’]t)\s+(?:use|call|open))\s+(?:(?:инструмент|the)\s+)?(?:telegram|телеграм\w*|тг)\b"#)
        }

        var requestsTelegramHistory: Bool {
            matches(#"\b(?:прочита\w*|прочти\w*|почитай\w*|читай\w*|перескажи\w*|суммаризируй\w*|read|summari[sz]e)\b"#)
                || matches(#"\b(?:что\s+(?:обсуждали|обсуждалось|писали|произошло)|(?:сделай|составь|дай|подготовь)\s+(?:сводку|выжимку|резюме|саммари)|(?:покажи|найди|проверь|посмотри|получи|show|find)\w*\s+[^.!?\n]{0,40}\b(?:сообщени\w*|переписк\w*|истори\w*|messages?|history))\b"#)
        }

        var telegramSearchQuery: String? {
            guard !blocksTelegram, !requestsTelegramSend, !isAboutCode, !describesToolRatherThanUsingIt else { return nil }
            return TelegramSearch.query(in: prose)
        }

        var requestsTelegramSend: Bool {
            guard !blocksTelegram, !matches(#"\b(?:не\s+(?:отправ\w*|пиши\w*|отвечай\w*|ответь\w*|посылай\w*)|без\s+отправк\w*|(?:do\s+not|don['’]t)\s+(?:send|write|reply)|without\s+sending)\b"#) else {
                return false
            }
            let command = prose.replacingOccurrences(of: #"«[^»\n]*»|„[^“\n]*“|“[^”\n]*”|"[^"\n]*""#, with: " ", options: .regularExpression)
            if command.range(of: #"\b(?:отправь(?:те)?|отправить|отправляй(?:те)?|ответь(?:те)?|ответить|перешли(?:те)?|пошли(?:те)?|опубликуй(?:те)?|send|reply|post|publish)\b"#,
                             options: [.regularExpression, .caseInsensitive]) != nil {
                return true
            }
            // A request to write a summary of a chat does not authorize sending it.
            if matches(#"\b(?:напиши\w*|write)\s+(?:a\s+)?(?:сводк\w*|резюме|пересказ\w*|отч[её]т\w*|анализ\w*|summary|report|analysis)\b"#) {
                return false
            }
            return matches(#"\b(?:напиши\w*|write)\b[^.!?\n]{0,80}\b(?:в\s+(?:telegram|телеграм\w*|тг|чат\w*|группу)|контакту|сообщени\w*|to\s+(?:the\s+)?(?:telegram|chat|group))\b"#)
        }

        var blocksPython: Bool {
            blocksAllTools || matches(#"\b(?:не\s+(?:(?:надо|нужно|следует)\s+)?(?:используй\w*|вызови\w*|запускай\w*|запусти\w*|выполняй\w*|выполни\w*|использовать|запускать|выполнять)\s+(?:(?:инструмент|код(?:\s+на)?)\s+)?[`\"«]?(?:python|питон\w*|run_python)|без\s+[`\"«]?(?:python|питон\w*|run_python)|(?:do\s+not|don['’]t)\s+(?:use|call|run|execute)\s+[`\"«]?(?:python|run_python)|(?:without|no)\s+[`\"«]?(?:python|run_python))\b"#)
        }

        var blocksReading: Bool {
            blocksAllTools || blocksNetwork || matches(#"\b(?:не\s+(?:(?:надо|нужно|следует)\s+)?(?:читай\w*|прочитай\w*|читать|прочитать|открывай\w*|открой\w*|открывать|переходи\w*|перейди\w*|переходить|ходи\w*|заходи\w*)|(?:не\s+(?:используй\w*|вызови\w*)|а\s+не|без)\s+(?:fetch_url|чтени[ея]\s+(?:веб[ -])?(?:страниц\w*|ссыл\w*))|(?:do\s+not|don['’]t)\s+(?:read|open|follow|fetch|use\s+fetch_url)|without\s+(?:reading|opening|following))\b"#)
        }

        var blocksSearch: Bool {
            blocksAllTools || blocksNetwork || matches(#"\b(?:не\s+(?:(?:надо|нужно|следует)\s+)?(?:ищи\w*|искать|гугли\w*|гуглить)|(?:не\s+(?:используй\w*|вызови\w*)|а\s+не|без)\s+(?:поиск\w*|web_search|google|гугл\w*)|(?:do\s+not|don['’]t)\s+(?:search|google|use\s+web_search)|without\s+(?:web\s+)?search)\b"#)
        }

        var directSearchQuery: String? {
            guard !blocksSearch, !original.contains(where: \.isNewline),
                  let command = original.range(
                    of: #"^\s*(?:погугли(?:те)?|гугли(?:те)?|(?:поищи(?:те)?|найди(?:те)?)\s+в\s+(?:гугле|google|интернете)|search\s+(?:google|the\s+web)\s+for)(?:\s*:\s*|\s+)"#,
                    options: [.regularExpression, .caseInsensitive]
                  ) else { return nil }
            let query = original[command.upperBound...].trimmingCharacters(in: .whitespaces)
            return query.isEmpty ? nil : query
        }

        var requiresLaTeXSource: Bool {
            matches(#"\b(?:прилагаем\w*|приложенн\w*|прикрепл[её]нн\w*|вложени\w*|attached|attachment)\b|\.tex\b|\b(?:из\s+(?:(?:этого|моего|этой|данного|привед[её]нного)\s+)?(?:файл\w*|исходник\w*|код\w*)|from\s+(?:this|my|the\s+provided)\s+(?:file|source|code))\b"#)
        }

        var texEngine: String? {
            guard let range = prose.range(of: #"\b(?:xelatex|lualatex|pdflatex)\b"#, options: [.regularExpression, .caseInsensitive]) else {
                return nil
            }
            return prose[range].lowercased()
        }

        private var blocksLaTeXPDF: Bool {
            if isAboutCode || matches(#"^\s*(?:как(?:им\s+образом)?\b|how\b|почему\b|why\b|(?:объясни\w*|расскажи\w*|покажи\w*)\s*,?\s*как\b)"#) {
                return true
            }
            return deniesLaTeXPDF
        }

        var deniesLaTeXPDF: Bool {
            blocksAllTools
                || matches(#"\b(?:без\s+(?:pdf|пдф|(?:создания\s+)?файла)|не\s+(?:надо|нужно)\s+(?:pdf|пдф)|не\s+(?:(?:надо|нужно)\s+)?(?:скомпилируй\w*|компилируй\w*|компилировать|компиляц\w*)|(?:do\s+not|don['’]t)\s+compile|(?:without|no)\s+(?:a\s+)?pdf)\b"#)
                || matches(#"\b(?:не\s+(?:(?:надо|нужно)\s+)?(?:сделай\w*|собирай\w*|создавай\w*|делай\w*|генерируй\w*|создавать|собирать|делать|генерировать|используй\w*|вызови\w*|запускай\w*)|(?:do\s+not|don['’]t)\s+(?:create|generate|make|export|write|use|call|run))\b[^.!?,\n]{0,60}\b(?:pdf|пдф|latex_pdf|(?:отдельный\s+)?файл)\b"#)
        }

        var requestsTextOnly: Bool {
            matches(#"\b(?:только\s+(?:текст(?:ом)?|(?:код|исходник)\s+latex|в\s+чате)|(?:ответь|напиши)\s+(?:просто\s+)?текстом|(?:only|just)\s+(?:plain\s+)?text|only\s+(?:the\s+)?(?:latex\s+(?:code|source)))\b"#)
        }

        func isOptionalToolDirection(hasURL: Bool) -> Bool {
            if matches(#"^\s*(?:[-*#]\s*)*(?:пример\w*|example\w*|for\s+example|например)\b|\b(?:при\s+необходимости|по\s+необходимости|если\s+(?:нужно|необходимо|требуется|доступно)|можно\s+(?:использовать|вызвать|запустить)|можешь\s+использовать|опциональн\w*|по\s+желанию|if\s+(?:needed|necessary|available|appropriate)|when\s+(?:needed|necessary|appropriate)|as\s+needed|may\s+(?:use|call|run)|can\s+use|optional\w*)\b"#) {
                return true
            }
            guard matches(#"^\s*(?:[-*#]\s*)*(?:если|когда|if|unless|when)\b"#) else { return false }
            // A condition already satisfied by an explicit skill invocation or supplied URL
            // can still require the corresponding action; other conditions are not assumed.
            if matches(#"\b(?:при\s+вызове|вызов\w*\s+(?:эт\w*\s+)?скилл\w*|скилл\w*\s+вызван\w*|this\s+skill\s+is\s+invoked|invoke\w*\s+this\s+skill|when\s+(?:answering|responding))\b"#) {
                return false
            }
            return !hasURL || !matches(#"\b(?:ссылк\w*|url|https|link\w*)\b"#)
        }

        private var describesToolRatherThanUsingIt: Bool {
            matches(#"\b(?:объясни\w*|расскажи\w*|опиши\w*|покажи\w*)\s+[^.!?\n]{0,35}\bкак\b|\b(?:explain|describe|show|teach)\s+[^.!?\n]{0,35}\bhow\b|\b(?:напиши\w*\s+(?:пример|инструкци\w*)|write\s+(?:an?\s+)?(?:example|guide|instructions))\s+(?:о\s+том\s*,?\s*)?(?:как|for|on|about|how)\b"#)
        }

        var mandatesLaTeXPDF: Bool {
            guard !deniesLaTeXPDF, !describesToolRatherThanUsingIt else { return false }
            if explicitlyRequests(.latexPDF) || canOfferLaTeXPDF { return true }
            let creation = #"(?:сделай\w*|сделать|создай\w*|создавай\w*|создать|собери\w*|собирай\w*|собрать|сгенерируй\w*|генерируй\w*|сгенерировать|генерировать|скомпилируй\w*|скомпилировать|компилируй\w*|компилировать|подготовь\w*|подготовить|сохрани\w*|сохранить|экспортируй\w*|экспортировать|сверстай\w*|сверстать|create|make|generate|compile|typeset|render|export|produce|save|write)"#
            if matches(#"\b\#(creation)\b[^.!?\n]{0,70}\b(?:pdf|пдф|latex_pdf)\b"#) { return true }
            if matches(#"\b(?:pdf|пдф)\b[^.!?\n]{0,65}\b(?:должен\w*|необходимо|нужно|must|shall|required)\b[^.!?\n]{0,35}\b(?:создан\w*|сгенерирован\w*|собран\w*|generated|created|compiled|produced)\b"#) { return true }
            return matches(#"\b(?:скомпилируй\w*|скомпилировать|компилируй\w*|компилировать|compile|typeset)\b[^.!?\n]{0,45}\b(?:latex|латех|латекс|tex)\b"#)
                || matches(#"\b(?:итог\w*|результат\w*|ответ\w*|выход\w*|deliverable|output|result)\b[^.!?\n]{0,45}\b(?:должен\w*|должна\w*|must|shall)\b[^.!?\n]{0,25}\b(?:pdf|пдф)\b"#)
        }

        var mandatesPython: Bool {
            guard !blocksPython, !describesToolRatherThanUsingIt else { return false }
            return explicitlyRequests(.runPython)
                || matches(#"\b(?:использовать|вызвать|запустить|выполнить|запускай\w*|выполни\w*|выполняй\w*|исполняй\w*|run|execute|use|call)\b[^.!?\n]{0,40}\b(?:python|питон\w*|run_python)\b"#)
                || matches(#"\b(?:посчитай\w*|рассчитай\w*|вычисли\w*|проверь\w*|обработай\w*|проанализируй\w*|calculate|compute|verify|check|process|analy[sz]e)\b[^.!?\n]{0,60}\b(?:через|с\s+помощью|в|using|with|in)\s+(?:python|питон\w*)\b"#)
        }

        var mandatesWebSearch: Bool {
            guard !blocksSearch, !describesToolRatherThanUsingIt else { return false }
            if matches(#"\b(?:используй\w*|вызови\w*|запусти\w*|использовать|вызвать|запустить|use|call|run|execute)\s+(?:the\s+)?[`\"«]?(?:web_search|google|веб[- ]поиск\w*|поиск\w*\s+в\s+интернет\w*|web\s+search)\b"#) { return true }
            return matches(#"\b(?:погугли\w*|гугли\w*|погуглить)\b|^\s*(?:always\s+)?google\s+(?:the|this|that|for|what|who|where|how)\b"#)
                || matches(#"\b(?:найди\w*|найти|поищи\w*|поискать|искать|ищи\w*|выполни\w*|выполнить|проведи\w*|провести|search|find|look\s+up|research|conduct|perform)\b[^.!?\n]{0,65}\b(?:в\s+интернет\w*|в\s+гугл\w*|в\s+google|через\s+google|онлайн|веб[- ]поиск\w*|on\s+the\s+web|the\s+web|web\s+search|online|google)\b"#)
        }

        var mandatesFetch: Bool {
            guard !blocksReading, !describesToolRatherThanUsingIt else { return false }
            return explicitlyRequests(.fetchURL)
                || matches(#"\b(?:использовать|вызвать|запустить|use|run|call|execute)\s+(?:the\s+)?[`\"«]?fetch_url\b"#)
                || (!urls.isEmpty && matches(#"\b(?:прочитай\w*|прочитать|открой\w*|открыть|перейди\w*|перейти|read|open|visit|fetch|follow)\b"#))
                || matches(#"\b(?:прочитай\w*|прочитать|читай\w*|открой\w*|открыть|перейди\w*|перейти|загрузи\w*|загрузить|изучи\w*|read|open|visit|fetch|follow|inspect|retrieve)\b[^.!?\n]{0,55}\b(?:ссылк\w*|веб[- ]страниц\w*|сайт\w*|url|https|links?|web\s*pages?|websites?)\b"#)
        }

        func requestsLaTeXPDF(hasSource: Bool) -> Bool {
            guard !blocksLaTeXPDF else { return false }
            if explicitlyRequests(.latexPDF) { return true }
            let requestsCreation = matches(#"\b(?:сделай\w*|создай\w*|собери\w*|сгенерируй\w*|сверстай\w*|сформируй\w*|подготовь\w*|оформи\w*|напиши\w*|сохрани\w*|экспортируй\w*|конвертируй\w*|преобразуй\w*|преврати\w*|выдай\w*|пришли\w*|дай|отдай\w*|нужен|хочу|create|make|generate|export|convert|produce|save|render|write|give\s+me|send\s+me|need)\b"#)
                || matches(#"\b(?:можешь|можете|прошу)\s+(?:мне\s+)?(?:сделать|создать|собрать|сгенерировать|подготовить|сохранить|оформить|написать)\b"#)
            let requestsCompilation = matches(#"\b(?:собери\w*|скомпилируй\w*|компилируй\w*|(?:можешь|можете|прошу)\s+скомпилировать|compile|typeset)\b"#)
            let namesPDF = matches(#"\b(?:pdf|пдф)\b"#)
            let namesTeX = matches(#"\b(?:latex|латех|латекс|тех|текс)\b|\.tex\b"#)
            return (namesPDF && (requestsCreation || requestsCompilation))
                || (requestsCompilation && (hasSource || namesTeX))
        }

        var canOfferLaTeXPDF: Bool {
            !blocksLaTeXPDF && matches(#"\b(?:результат\s+(?:в|как)|на\s+выходе|выходной\s+формат\s*[:—-]?|output\s+(?:as|in)|output\s+format\s*[:—-]?)\s+(?:pdf|пдф)\b"#)
        }

        func explicitlyRequests(_ tool: ChatTool) -> Bool {
            let names: String = switch tool {
            case .runPython: #"run_python|python"#
            case .webSearch: #"web_search|поиск\w*|google|гугл\w*"#
            case .fetchURL: #"fetch_url|чтени[ея]\s+(?:веб[ -])?(?:страниц\w*|ссыл\w*)|получ(?:е)?ни[ея]\s+ссылк\w*"#
            case .latexPDF: #"latex_pdf"#
            case .writeSkill: #"write_skill"#
            case .writeFile: #"write_file"#
            case .telegram: #"telegram|телеграм\w*|тг"#
            }
            let command = #"\b(?:use|call|run|execute|вызови\w*|используй\w*|запусти\w*|выбери\w*)\s+(?:the\s+)?[`"«]?(?:\#(names))\b"#
            switch tool {
            case .runPython:
                return !blocksPython && matches(command)
            case .fetchURL:
                return !blocksReading && matches(command)
            case .latexPDF:
                return !blocksLaTeXPDF && matches(command)
            case .writeSkill:
                return requestsSkillCreation
            case .writeFile:
                return fileAction != nil
            case .telegram:
                guard !blocksTelegram, !isAboutCode, !describesToolRatherThanUsingIt,
                      !matches(#"^\s*(?:как|почему|how|why)\b|\b(?:telegram\s+(?:api|bot)|бот\w*\s+(?:в\s+)?телеграм\w*)\b"#) else {
                    return false
                }
                if matches(command) || telegramSearchQuery != nil { return true }
                guard matches(#"\b(?:telegram|телеграм\w*|тг)\b"#) else { return false }
                return requestsTelegramSend || requestsTelegramHistory || matches(#"\b(?:покажи\w*|открой\w*|проверь\w*|посмотри\w*|найди\w*|пришли\w*|получи\w*|прочесть|list|show|check|fetch)\b|\b(?:что|кто)\s+(?:нового|написал\w*|в\s+(?:тг|телеграм\w*|telegram))\b"#)
            case .webSearch:
                return !blocksSearch && (matches(command) || matches(
                    #"\b(?:найди\w*|поищи\w*|посмотри\w*|открой\w*|search|find|look\s+up)\s+[^.!?\n]*?\b(?:в|через|on|with|using|via)\s+(?:google|гугл\w*)\b|^\s*(?:погугли\b|google\s+)"#
                ))
            }
        }

        private func matches(_ pattern: String) -> Bool {
            prose.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }
}
