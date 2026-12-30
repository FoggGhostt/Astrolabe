import Foundation

struct TelegramFormattedText {
    let text: String
    let entities: [TelegramJSON]

    var json: TelegramJSON {
        ["@type": "formattedText", "text": text, "entities": entities]
    }

    static func split(_ text: String, limit: Int = 4096) throws -> [TelegramFormattedText] {
        var parser = Parser()
        parser.parse(text)
        let parts = try TelegramMessageParts.split(parser.output, limit: limit)
        let output = parser.output as NSString
        var offset = 0
        return parts.map { part in
            // The splitter skips whitespace-only parts. Locate each part in the displayed text.
            let search = NSRange(location: offset, length: output.length - offset)
            let match = output.range(of: part, options: .literal, range: search)
            let range = match.location..<NSMaxRange(match)
            offset = range.upperBound
            let entities: [TelegramJSON] = parser.entities.compactMap { entity in
                let overlap = entity.range.clamped(to: range)
                guard !overlap.isEmpty else { return nil }
                return ["@type": "textEntity", "offset": overlap.lowerBound - range.lowerBound,
                        "length": overlap.count, "type": entity.type]
            }
            return TelegramFormattedText(text: part, entities: entities)
        }
    }

    private struct Entity {
        let range: Range<Int>
        let type: TelegramJSON
    }

    private struct Parser {
        private static let blocks = try! NSRegularExpression(
            pattern: #"(?m)\x60{3}(?:([a-zA-Z0-9_+#.-]*)\r?\n)?([\s\S]+?)\x60{3}|^>(?:[ \t]?)[^\r\n]+(?:\r?\n>[ \t]?[^\r\n]+)*"#
        )
        private static let inline: NSRegularExpression = {
            let escape = #"\\([\\*_~|\x60\[\]>])"#
            let code = #"\x60([^\x60\r\n]+)\x60"#
            let link = #"\[([^\]\r\n]+)\]\((https?://[^\s()]+(?:\([^\s()]*\)[^\s()]*)*)\)"#
            let emphasis = #"(\*\*\*|\*\*|__|~~|\|\||\*(?!\*)|(?<!\w)_(?!_))(?=\S)([^\r\n]+?)(?<![\s*_])\5(?![*_])"#
            return try! NSRegularExpression(pattern: [escape, code, link, emphasis].joined(separator: "|"))
        }()
        private static let styles = [
            "***": "Bold", "**": "Bold", "*": "Italic", "_": "Italic", "__": "Underline",
            "~~": "Strikethrough", "||": "Spoiler"
        ]

        private(set) var output = ""
        private(set) var entities: [Entity] = []
        private var offset = 0

        private mutating func append(_ value: String) {
            output.append(value)
            offset += value.utf16.count
        }

        mutating func parse(_ source: String) {
            let content = source as NSString
            var start = 0
            for block in Self.blocks.matches(in: source, range: NSRange(location: 0, length: content.length)) {
                parseInline(content.substring(with: NSRange(location: start, length: block.range.location - start)))
                let begin = offset
                let type: TelegramJSON
                if block.range(at: 2).location != NSNotFound {
                    append(content.substring(with: block.range(at: 2)))
                    if block.range(at: 1).length > 0 {
                        type = ["@type": "textEntityTypePreCode", "language": content.substring(with: block.range(at: 1))]
                    } else {
                        type = ["@type": "textEntityTypePre"]
                    }
                } else {
                    let quote = content.substring(with: block.range).replacingOccurrences(
                        of: #"(?m)^>[ \t]?"#, with: "", options: .regularExpression
                    )
                    parseInline(quote)
                    type = ["@type": "textEntityTypeBlockQuote"]
                }
                if begin < offset { entities.append(Entity(range: begin..<offset, type: type)) }
                start = NSMaxRange(block.range)
            }
            parseInline(content.substring(from: start))
            entities.sort {
                $0.range.lowerBound == $1.range.lowerBound
                    ? $0.range.upperBound > $1.range.upperBound
                    : $0.range.lowerBound < $1.range.lowerBound
            }
        }

        private mutating func parseInline(_ source: String, depth: Int = 0) {
            let content = source as NSString
            var start = 0
            for token in Self.inline.matches(in: source, range: NSRange(location: 0, length: content.length)) {
                append(content.substring(with: NSRange(location: start, length: token.range.location - start)))
                start = NSMaxRange(token.range)
                let begin = offset
                let type: TelegramJSON
                if token.range(at: 1).length > 0 {
                    append(content.substring(with: token.range(at: 1)))
                    continue
                } else if token.range(at: 2).length > 0 {
                    append(content.substring(with: token.range(at: 2)))
                    type = ["@type": "textEntityTypeCode"]
                } else if token.range(at: 3).length > 0 {
                    let url = content.substring(with: token.range(at: 4))
                    guard URL(string: url)?.host != nil else {
                        append(content.substring(with: token.range))
                        continue
                    }
                    append(content.substring(with: token.range(at: 3)))
                    type = ["@type": "textEntityTypeTextUrl", "url": url]
                } else {
                    let marker = content.substring(with: token.range(at: 5))
                    guard let style = Self.styles[marker], depth < Self.styles.count else {
                        append(content.substring(with: token.range))
                        continue
                    }
                    parseInline(content.substring(with: token.range(at: 6)), depth: depth + 1)
                    type = ["@type": "textEntityType" + style]
                    if marker == "***", begin < offset {
                        entities.append(Entity(range: begin..<offset, type: ["@type": "textEntityTypeItalic"]))
                    }
                }
                if begin < offset { entities.append(Entity(range: begin..<offset, type: type)) }
            }
            append(content.substring(from: start))
        }
    }
}
