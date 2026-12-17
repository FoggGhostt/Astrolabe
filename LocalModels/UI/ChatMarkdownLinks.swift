import Foundation

enum ChatMarkdownLinks {
    private static let rawCitation = try? NSRegularExpression(
        pattern: #"""
        (?ix) (?<![\\!]) \[ (https?:// (?: \[[^\s<>\[\]"\x60]*\] | [^\s<>\[\]"\x60«»“”] )+) (\])?
        """#
    )
    private static let punctuation = ".,!?:;"

    static func citationRepairs(in source: String) -> [Int: (end: Int, markdown: String)] {
        guard source.range(of: "[http", options: .caseInsensitive) != nil, let rawCitation else { return [:] }
        var repairs: [Int: (end: Int, markdown: String)] = [:]
        var cursor = source.startIndex
        var offset = 0
        let matches = rawCitation.matches(in: source, range: NSRange(source.startIndex..., in: source))
        for match in matches {
            guard let whole = Range(match.range, in: source), let token = Range(match.range(at: 1), in: source) else { continue }
            let closed = match.range(at: 2).location != NSNotFound
            // Markdown links and reference definitions already have a destination.
            if closed, source[whole.upperBound...].first.map({ "(:".contains($0) }) == true {
                continue
            }
            let address = closed ? source[token] : trimmedAddress(source[token])
            guard let url = webURL(address) else { continue }
            let end = closed ? whole.upperBound : address.endIndex
            let startOffset = offset + source.distance(from: cursor, to: whole.lowerBound)
            offset = startOffset + source.distance(from: whole.lowerBound, to: end)
            cursor = end
            repairs[startOffset] = (offset, citation(title: displayTitle(for: url) ?? String(address), url: url))
        }
        return repairs
    }

    static func compactRawLinks(in text: AttributedString) -> AttributedString {
        let linkAttribute = AttributeScopes.FoundationAttributes.LinkAttribute.self
        guard text.runs.contains(where: { $0[linkAttribute] != nil }) else { return text }
        var formatted = AttributedString()
        for run in text.runs {
            let segment = text[run.range]
            if let url = run[linkAttribute], let title = displayTitle(for: url),
               webURL(String(segment.characters)[...]) == url {
                formatted.append(AttributedString(title, attributes: run.attributes))
            } else {
                formatted.append(AttributedString(segment))
            }
        }
        return formatted
    }

    static func label(for url: URL) -> String {
        if isGoogleRedirect(url) { return "Google" }
        guard let host = url.host(percentEncoded: false) else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func citation(title: String, url: URL) -> String {
        var escaped = ""
        for character in title {
            if "[]\\*_~$\u{60}<>&".contains(character), let scalar = character.unicodeScalars.first {
                escaped.append("&#\(scalar.value);")
            } else {
                escaped.append(character)
            }
        }
        let destination = url.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
        return "[\(escaped)](<\(destination)>)"
    }

    static func isGoogleRedirect(_ url: URL) -> Bool {
        let host = url.host()?.lowercased()
        return (host == "www.google.com" || host == "google.com")
            && (url.path == "/goto" || url.path == "/url")
    }

    private static func displayTitle(for url: URL) -> String? {
        url.absoluteString.utf8.count > 64 || isGoogleRedirect(url) ? label(for: url) : nil
    }

    private static func trimmedAddress(_ candidate: Substring) -> Substring {
        var address = candidate
        var unmatchedClosers = 0
        for character in address {
            if character == ")" { unmatchedClosers += 1 }
            if character == "(" { unmatchedClosers -= 1 }
        }
        while let last = address.last {
            if punctuation.contains(last) {
                address = address.dropLast()
            } else if last == ")", unmatchedClosers > 0 {
                unmatchedClosers -= 1
                address = address.dropLast()
            } else {
                break
            }
        }
        return address
    }

    private static func webURL(_ address: Substring) -> URL? {
        guard address.utf8.count <= 4_096, let url = URL(string: String(address)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false), !host.isEmpty,
              !host.contains(where: { $0.isWhitespace || "@/\\?#%".contains($0) }),
              url.user() == nil, url.password() == nil else { return nil }
        return url
    }
}
