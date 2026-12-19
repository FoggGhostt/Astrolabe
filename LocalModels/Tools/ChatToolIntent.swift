import Foundation

enum ChatToolIntent {
    enum Route {
        case classify([ChatTool])
        case search(String)
        case read(URL, request: String)
        case latexPDF(source: String?, engine: String?, requiresSource: Bool)
        case writeSkill
        case unavailable(ChatTool)
        case missingAddress
    }

    static func route(
        request: String, messages: [LlamaMessage], enabled: [ChatTool], hasLaTeXAttachment: Bool = false
    ) -> Route {
        let current = UserRequest(request)
        if current.requestsSkillCreation {
            return enabled.contains(.writeSkill) ? .writeSkill : .unavailable(.writeSkill)
        }
        let latexInput = LaTeXInput.extract(from: request)
        let pdfRequest = latexInput.map { UserRequest($0.request) } ?? current
        let hasLaTeXSource = latexInput != nil || hasLaTeXAttachment
        if pdfRequest.requestsLaTeXPDF(hasSource: hasLaTeXSource) || (hasLaTeXSource && pdfRequest.canOfferLaTeXPDF) {
            guard enabled.contains(.latexPDF) else { return .unavailable(.latexPDF) }
            return .latexPDF(source: latexInput?.source, engine: pdfRequest.texEngine, requiresSource: pdfRequest.requiresLaTeXSource)
        }
        let explicitlyRequested = ChatTool.allCases.filter {
            $0 != .latexPDF && $0 != .writeSkill && current.explicitlyRequests($0)
        }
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

        let canReadSuppliedAddress = !current.urls.isEmpty && !current.blocksReading && !current.isAboutCode && !current.isGreeting
        let canOfferSearch = current.urls.isEmpty && !current.blocksSearch
        return .classify(enabled.filter { tool in
            switch tool {
            case .runPython: true
            case .fetchURL: canReadSuppliedAddress
            case .webSearch: canOfferSearch
            case .latexPDF: pdfRequest.canOfferLaTeXPDF
            case .writeSkill: false
            }
        })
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

        var blocksReading: Bool {
            matches(#"\b(?:не\s+(?:(?:надо|нужно|следует)\s+)?(?:читай\w*|прочитай\w*|читать|прочитать|открывай\w*|открой\w*|открывать|переходи\w*|перейди\w*|переходить|ходи\w*|заходи\w*)|(?:не\s+(?:используй\w*|вызови\w*)|а\s+не|без)\s+(?:fetch_url|чтени[ея]\s+(?:веб[ -])?(?:страниц\w*|ссыл\w*))|(?:do\s+not|don['’]t)\s+(?:read|open|follow|fetch|use\s+fetch_url)|without\s+(?:reading|opening|following))\b"#)
        }

        var blocksSearch: Bool {
            matches(#"\b(?:не\s+(?:(?:надо|нужно|следует)\s+)?(?:ищи\w*|искать|гугли\w*|гуглить)|(?:не\s+(?:используй\w*|вызови\w*)|а\s+не|без)\s+(?:поиск\w*|web_search|google|гугл\w*)|(?:do\s+not|don['’]t)\s+(?:search|google|use\s+web_search)|without\s+(?:web\s+)?search)\b"#)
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
            return matches(#"\b(?:без\s+(?:pdf|пдф)|не\s+(?:(?:надо|нужно)\s+)?(?:скомпилируй\w*|компилируй\w*|компилировать)|(?:do\s+not|don['’]t)\s+compile)\b"#)
                || matches(#"\b(?:не\s+(?:(?:надо|нужно)\s+)?(?:сделай\w*|собирай\w*|создавай\w*|делай\w*|генерируй\w*|создавать|собирать|делать|генерировать)|(?:do\s+not|don['’]t)\s+(?:create|generate|make|export|write))\b[^.!?,\n]{0,60}\b(?:pdf|пдф|latex_pdf)\b"#)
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
            }
            let command = #"\b(?:use|call|run|execute|вызови\w*|используй\w*|запусти\w*|выбери\w*)\s+(?:the\s+)?[`"«]?(?:\#(names))\b"#
            switch tool {
            case .runPython:
                return matches(command)
            case .fetchURL:
                return !blocksReading && matches(command)
            case .latexPDF:
                return !blocksLaTeXPDF && matches(command)
            case .writeSkill:
                return requestsSkillCreation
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
