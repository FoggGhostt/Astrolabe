import Foundation

enum WebPageText {
    private static let tokens = try? NSRegularExpression(
        pattern: #"(?is)<!--.*?(?:-->|$)|<![^>]*>|<(\/?)([a-z][a-z0-9:-]*)(?:"[^"]*"|'[^']*'|[^'"<>])*>"#
    )
    private static let attributes = try? NSRegularExpression(
        pattern: #"(?i)([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>]+))"#
    )
    private static let entities = try? NSRegularExpression(pattern: #"&(#x[\da-fA-F]+|#\d+|[A-Za-z][A-Za-z0-9]+);"#)
    private static let hiddenTags: Set<String> = ["script", "style", "noscript", "template", "nav", "svg", "iframe", "form", "footer", "aside"]
    private static let ignoredClasses: Set<String> = ["mw-editsection", "printfooter", "catlinks", "navbox", "vector-column-start", "vector-column-end"]
    private static let blockTags: Set<String> = ["p", "div", "section", "main", "article", "br", "hr", "blockquote", "pre", "li", "tr", "dt", "dd"]
    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ensp": " ", "thinsp": " ",
        "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "laquo": "«", "raquo": "»", "middot": "·", "copy": "©", "reg": "®", "bull": "•", "euro": "€",
        "times": "×", "minus": "−", "le": "≤", "ge": "≥", "asymp": "≈", "ne": "≠", "plusmn": "±", "divide": "÷"
    ]

    static func decode(_ data: Data, encodingName: String?) -> String {
        switch encodingName?.lowercased() {
        case "windows-1251", "cp1251": return String(data: data, encoding: .windowsCP1251) ?? ""
        case "windows-1252", "iso-8859-1": return String(data: data, encoding: .windowsCP1252) ?? ""
        case "utf-16": return String(data: data, encoding: .utf16) ?? ""
        default: return String(decoding: data, as: UTF8.self)
        }
    }

    static func plain(_ source: String, url: URL, isTruncated: Bool) -> WebPage {
        let blocks = normalize(source).split(separator: "\n").map(String.init)
        return WebPage(
            url: url, title: "", links: [],
            sections: blocks.isEmpty ? [] : [.init(blocks: blocks)], isTruncated: isTruncated
        )
    }

    static func anchorKey(_ text: String) -> String {
        let decoded = text.removingPercentEncoding ?? text
        return decoded.replacingOccurrences(of: "_", with: " ").lowercased().precomposedStringWithCanonicalMapping
    }

    static func html(_ source: String, url: URL, isTruncated: Bool) -> WebPage {
        guard let tokens else { return plain("", url: url, isTruncated: isTruncated) }
        let input = source as NSString
        let range = NSRange(location: 0, length: input.length)
        var title = ""
        var scopes = [Content(), Content(), Content()]
        var hidden: [String] = []
        var insideHead = false
        var insideTitle = false
        var mainDepth = 0
        var wikiRoot: String?
        var wikiDepth = 0
        var cursor = 0

        func scope() -> Int { wikiDepth > 0 ? 2 : mainDepth > 0 ? 1 : 0 }

        func append(_ text: String) {
            if insideTitle { title += text }
            if !insideHead && !insideTitle && hidden.isEmpty {
                scopes[scope()].append(text)
            }
        }

        tokens.enumerateMatches(in: source, range: range) { match, _, _ in
            guard let match else { return }
            append(input.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            cursor = NSMaxRange(match.range)
            guard match.range(at: 2).location != NSNotFound else { return }
            let tag = input.substring(with: match.range(at: 2)).lowercased()
            let closing = match.range(at: 1).length > 0
            if let parent = hidden.last {
                if tag == parent {
                    if closing { hidden.removeLast() } else if !["script", "style"].contains(parent) { hidden.append(tag) }
                }
                return
            }
            if tag == "head" { insideHead = !closing; return }
            if tag == "title" { insideTitle = !closing; return }
            guard !insideHead else { return }

            let level = tag.count == 2 && tag.first == "h" ? Int(tag.suffix(1)) : nil
            let attributes = closing ? [:] : tagAttributes(input.substring(with: match.range))
            let classes = Set((attributes["class"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init))
            let id = attributes["id"]
            if !closing && (hiddenTags.contains(tag) || !ignoredClasses.isDisjoint(with: classes)
                || attributes["hidden"] != nil || attributes["aria-hidden"] == "true"
                || (attributes["role"] == "navigation" && id != "toc")) {
                if !["img", "br", "hr", "link", "meta", "input"].contains(tag) { hidden.append(tag) }
                return
            }
            if !closing {
                if tag == "main" || tag == "article" { mainDepth += 1 }
                if wikiRoot == tag {
                    wikiDepth += 1
                } else if wikiRoot == nil, ["div", "section"].contains(tag),
                          id == "mw-content-text" || classes.contains("mw-parser-output") {
                    wikiRoot = tag
                    wikiDepth = 1
                }
            }

            let index = scope()
            if let level, (1...6).contains(level) {
                if closing { scopes[index].endHeading() }
                else { scopes[index].beginHeading(level: level) }
            } else if blockTags.contains(tag) {
                scopes[index].breakBlock()
            } else if ["td", "th"].contains(tag) {
                scopes[index].append(" ")
            }
            if !closing, let id, !id.isEmpty {
                scopes[index].section.anchors.insert(anchorKey(id))
            }
            if tag == "a" {
                if closing {
                    scopes[index].endLink()
                } else if let href = attributes["href"], let destination = linkURL(href, base: url) {
                    scopes[index].beginLink(destination, title: attributes["title"])
                }
            }
            if !closing && tag == "math", let alt = attributes["alttext"], !alt.isEmpty {
                append(alt)
                hidden.append(tag)
            }
            if closing {
                if tag == wikiRoot {
                    wikiDepth -= 1
                    if wikiDepth == 0 { wikiRoot = nil }
                }
                if ["main", "article"].contains(tag) { mainDepth = max(0, mainDepth - 1) }
            }
        }
        append(input.substring(from: cursor))
        for index in scopes.indices { scopes[index].finish() }
        let chosen = scopes.reversed().first { $0.sections.contains { !$0.blocks.isEmpty } } ?? scopes[0]
        var seen = Set<URL>()
        let links = chosen.links.filter { seen.insert($0.url).inserted }
        return WebPage(
            url: url, title: String(normalize(decodeEntities(title)).prefix(200)), links: links,
            sections: chosen.sections, isTruncated: isTruncated
        )
    }

    private static func linkURL(_ href: String, base: URL) -> URL? {
        let value = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let url = URL(string: value, relativeTo: base)?.absoluteURL,
              url.scheme?.lowercased() == "https", url.host() != nil, url.user() == nil,
              url.password() == nil, url.port == nil || url.port == 443,
              url.absoluteString.utf8.count <= 2_048 else { return nil }
        return url
    }

    private static func tagAttributes(_ token: String) -> [String: String] {
        guard let attributes else { return [:] }
        let source = token as NSString
        let range = NSRange(location: 0, length: source.length)
        var result: [String: String] = [:]
        attributes.enumerateMatches(in: token, range: range) { match, _, _ in
            guard let match else { return }
            let name = source.substring(with: match.range(at: 1)).lowercased()
            for index in 2...4 where match.range(at: index).location != NSNotFound {
                result[name] = decodeEntities(source.substring(with: match.range(at: index)))
            }
        }
        return result
    }

    private static func normalize(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { line in
            let clean = String(line.unicodeScalars.filter { $0 == "\t" || !CharacterSet.controlCharacters.contains($0) })
            return clean.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func decodeEntities(_ text: String) -> String {
        guard let entities, text.contains("&") else { return text }
        let source = text as NSString
        let range = NSRange(location: 0, length: source.length)
        var result = ""
        var cursor = 0
        for match in entities.matches(in: text, range: range) {
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let entity = source.substring(with: match.range(at: 1))
            let scalar: UnicodeScalar?
            if entity.hasPrefix("#x") {
                scalar = UInt32(entity.dropFirst(2), radix: 16).flatMap(UnicodeScalar.init)
            } else if entity.hasPrefix("#") {
                scalar = UInt32(entity.dropFirst()).flatMap(UnicodeScalar.init)
            } else {
                scalar = nil
            }
            result += scalar.map(String.init) ?? namedEntities[entity] ?? source.substring(with: match.range)
            cursor = NSMaxRange(match.range)
        }
        result += source.substring(from: cursor)
        return result
    }

    private struct Content {
        var sections: [WebPage.Section] = []
        var links: [WebPageLink] = []
        var section = WebPage.Section()
        var block = ""
        var insideHeading = false
        var activeLink: (url: URL, text: String, title: String?)?
        var blockLinks: [(url: URL, label: String)] = []

        mutating func append(_ text: String) {
            block += text
            if activeLink != nil { activeLink?.text += text }
        }

        mutating func beginHeading(level: Int) {
            finishSection()
            section.level = level
            insideHeading = true
        }

        mutating func endHeading() {
            guard insideHeading else { return }
            insideHeading = false
            section.title = normalize(decodeEntities(block))
            saveLinks(context: section.title)
            block = ""
        }

        mutating func beginLink(_ url: URL, title: String?) {
            endLink()
            activeLink = (url, "", title)
        }

        mutating func endLink() {
            guard let link = activeLink else { return }
            let text = normalize(decodeEntities(link.text))
            let label = text.isEmpty ? normalize(link.title ?? "") : text
            if !label.isEmpty { blockLinks.append((link.url, String(label.prefix(240)))) }
            activeLink = nil
        }

        mutating func breakBlock() {
            guard !insideHeading, activeLink == nil else { return }
            let text = normalize(decodeEntities(block))
            if !text.isEmpty { section.blocks.append(text) }
            let context = [section.title, text].filter { !$0.isEmpty }.joined(separator: " — ")
            saveLinks(context: context)
            block = ""
        }

        mutating func finish() {
            finishSection()
        }

        private mutating func finishSection() {
            endLink()
            endHeading()
            breakBlock()
            if !section.title.isEmpty || !section.blocks.isEmpty { sections.append(section) }
            section = WebPage.Section()
        }

        private mutating func saveLinks(context: String) {
            guard !blockLinks.isEmpty else { return }
            links += blockLinks.map { WebPageLink(label: $0.label, url: $0.url, context: String(context.prefix(420))) }
            blockLinks.removeAll(keepingCapacity: true)
        }
    }
}
