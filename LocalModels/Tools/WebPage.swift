import Foundation

struct WebPageLink: Sendable, Equatable {
    let label: String
    let url: URL
    let context: String
}

struct WebPage: Sendable {
    struct Section: Sendable {
        var title = ""
        var level = 0
        var anchors: Set<String> = []
        var blocks: [String] = []
    }

    let url: URL
    let title: String
    let links: [WebPageLink]
    let sections: [Section]

    var hasContent: Bool { !sections.isEmpty || !links.isEmpty }

    var fullText: String {
        formattedText(sections.map { formattedSection($0, blocks: $0.blocks) })
    }

    func rankedLinks(focus: String) -> [WebPageLink] {
        let terms = PageFocus(focus)
        guard !terms.terms.isEmpty else { return links }
        let scores: [Rank] = links.indices.map { index in
            let link = links[index]
            return Rank(index: index, score: 4 * terms.score(link.label) + terms.score(link.context))
        }
        return scores.sorted(by: Rank.precedes).map { links[$0.index] }
    }

    func confidentLink(focus: String, candidates: [WebPageLink]) -> WebPageLink? {
        let query = PageFocus(focus).lexicalTerms
        var best: WebPageLink?
        var bestCount = 0
        var isTied = false
        for candidate in candidates {
            let label = PageFocus(candidate.label).lexicalTerms
            let count = query.intersection(label).count
            guard count >= 2, count * 10 >= label.count * 7 else { continue }
            if count > bestCount {
                best = candidate
                bestCount = count
                isTied = false
            } else if count == bestCount {
                isTied = true
            }
        }
        return isTied ? nil : best
    }

    func prioritizedText(focus: String) -> String {
        let query = PageFocus([focus, url.fragment ?? ""].joined(separator: " "))
        guard !query.terms.isEmpty else { return fullText }
        let matchingSection = url.fragment.flatMap { name in
            sections.firstIndex { $0.anchors.contains(WebPageText.anchorKey(name)) }
        }
        let anchored: Range<Int>
        if let index = matchingSection {
            let level = sections[index].level
            let next = sections.indices.dropFirst(index + 1).first { sections[$0].level <= level } ?? sections.endIndex
            anchored = index..<next
        } else {
            anchored = 0..<0
        }

        var ranks: [Rank] = []
        var rendered = sections.map { _ in "" }
        for (index, section) in sections.enumerated() {
            let blockRanks = section.blocks.enumerated().map { Rank(index: $0.offset, score: query.score($0.element)) }
            let bestBlock = blockRanks.reduce(0) { max($0, $1.score) }
            let ordered = blockRanks.sorted(by: Rank.precedes).map { section.blocks[$0.index] }
            rendered[index] = formattedSection(section, blocks: ordered)
            if !anchored.contains(index) {
                ranks.append(Rank(index: index, score: query.score(section.title) * 5 + bestBlock * 2))
            }
        }
        let ordered = anchored.map { rendered[$0] } + ranks.sorted(by: Rank.precedes).map { rendered[$0.index] }
        return formattedText(ordered)
    }

    private func formattedText(_ sections: [String]) -> String {
        let heading = [title, url.absoluteString].filter { !$0.isEmpty }.joined(separator: "\n")
        return ([heading] + sections).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private func formattedSection(_ section: Section, blocks: [String]) -> String {
        if section.title.isEmpty { return blocks.joined(separator: "\n") }
        return ([section.title] + blocks).joined(separator: "\n")
    }

    private struct Rank {
        let index: Int
        let score: Int

        static func precedes(_ left: Rank, _ right: Rank) -> Bool {
            left.score == right.score ? left.index < right.index : left.score > right.score
        }
    }
}

private struct PageFocus {
    private static let common: Set<String> = [
        "https", "http", "www", "это", "этой", "этот", "для", "ссылке", "ссылка", "странице", "страницы",
        "найди", "открой", "перейди", "узнай", "какая", "какой", "какие", "где", "что", "есть",
        "find", "open", "visit", "follow", "read", "the", "with", "and", "from", "page", "link", "this", "what"
    ]

    let terms: Set<String>
    private let phrases: Set<String>

    var lexicalTerms: Set<String> { terms.filter { !$0.allSatisfy(\.isNumber) } }

    init(_ text: String) {
        let keywords = Self.words(text).filter { !Self.common.contains($0) }.map(Self.stem)
        terms = Set(keywords)
        phrases = Set(Self.pairs(keywords))
    }

    func score(_ text: String) -> Int {
        guard !terms.isEmpty else { return 0 }
        let keywords = Self.words(text).map(Self.stem)
        let matchedTerms = terms.intersection(keywords)
        let wordScore = matchedTerms.reduce(0) { $0 + ($1.allSatisfy(\.isNumber) ? 1 : 2) }
        return wordScore + phrases.intersection(Self.pairs(keywords)).count * 2
    }

    private static func pairs(_ words: [String]) -> [String] {
        zip(words, words.dropFirst()).map { $0 + " " + $1 }
    }

    private static func words(_ text: String) -> [String] {
        let pieces: [Substring] = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        return pieces.filter { word in word.count > 2 || word.allSatisfy(\.isNumber) }.map { String($0) }
    }

    private static func stem(_ word: String) -> String {
        if word.count <= 4 { return word }
        return String(word.prefix(word.count < 8 ? 4 : 6))
    }
}
