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
    let isTruncated: Bool

    var hasContent: Bool { !sections.isEmpty || !links.isEmpty }

    func rankedLinks(focus: String, limit: Int) -> [WebPageLink] {
        guard limit > 0 else { return [] }
        let terms = PageFocus(focus)
        let scores: [Rank] = links.indices.map { index in
            let link = links[index]
            return Rank(index: index, score: 4 * terms.score(link.label) + terms.score(link.context))
        }
        return scores.sorted(by: Rank.precedes).prefix(limit).map { links[$0.index] }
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

    func excerpt(focus: String = "", limit: Int = 5000) -> String {
        guard limit > 0 else { return "" }
        let heading = [title, url.absoluteString].filter { !$0.isEmpty }.joined(separator: "\n")
        let notice = "\n[Текст показан фрагментами.]"
        let room = max(0, limit - heading.count - notice.count - 2)
        let fragment = url.fragment
        let matchingSection = fragment.flatMap { name in
            sections.firstIndex { $0.anchors.contains(WebPageText.anchorKey(name)) }
        }
        let focus = PageFocus([focus, fragment ?? ""].joined(separator: " "))
        var candidates = Array(sections.indices)
        if let index = matchingSection {
            let level = sections[index].level
            let next = sections.indices.dropFirst(index + 1).first { sections[$0].level <= level } ?? sections.endIndex
            candidates = Array(index..<next)
        } else if !focus.terms.isEmpty {
            let ranks: [Rank] = candidates.map { index in
                let section = sections[index]
                let bestBlock = section.blocks.map { focus.score($0) }.max() ?? 0
                return Rank(index: index, score: focus.score(section.title) * 5 + bestBlock * 2)
            }
            let ranked = ranks.sorted(by: Rank.precedes)
            if let best = ranked.first, best.score > 0 {
                candidates = ranked.filter { $0.score > 0 }.prefix(5).map(\.index)
            }
        }

        var output = ""
        var includedBlocks = 0
        var includedSections = 0
        for (position, index) in candidates.enumerated() {
            let available = room - output.count
            guard available > 1 else { break }
            let section = sections[index]
            let prioritize = candidates.count > 1 && (!focus.terms.isEmpty || matchingSection != nil)
            let budget = prioritize && position == 0 ? min(available, max(room * 3 / 4, 800)) : available
            let separator = output.isEmpty ? "" : "\n\n"
            let sectionTitle = section.title.isEmpty ? "" : section.title + "\n"
            var remaining = budget - separator.count - sectionTitle.count
            guard remaining > 0 else { continue }
            let blockIndices = Self.selectedBlocks(section.blocks, focus: focus, budget: remaining)
            guard !blockIndices.isEmpty || !sectionTitle.isEmpty else { continue }
            output += separator + sectionTitle
            includedSections += 1
            for blockIndex in blockIndices {
                let block = section.blocks[blockIndex]
                guard remaining > 0 else { break }
                let text = String(block.prefix(remaining))
                output += text
                if text == block { includedBlocks += 1 }
                remaining -= text.count
                if remaining > 0, blockIndex != blockIndices.last {
                    output += "\n"
                    remaining -= 1
                }
            }
        }
        let totalBlocks = sections.reduce(0) { $0 + $1.blocks.count }
        let clipped = isTruncated || includedBlocks < totalBlocks || includedSections < sections.count
        let result = output.isEmpty ? heading : heading + "\n\n" + output
        return String((clipped ? result + notice : result).prefix(limit))
    }

    private static func selectedBlocks(_ blocks: [String], focus: PageFocus, budget: Int) -> [Int] {
        let total = blocks.reduce(0) { $0 + $1.count + 1 }
        guard total > budget, !focus.terms.isEmpty else { return Array(blocks.indices) }
        let ranks: [Rank] = blocks.indices.map { Rank(index: $0, score: focus.score(blocks[$0])) }
        let ranked = ranks.sorted(by: Rank.precedes)
        guard let best = ranked.first, best.score > 0 else { return Array(blocks.indices) }
        var selected: Set<Int> = [best.index]
        var available = budget - blocks[best.index].count - 1
        for item in ranked.dropFirst() where item.score > 0 && available > 0 {
            let count = blocks[item.index].count + 1
            if count <= available {
                selected.insert(item.index)
                available -= count
            }
        }
        for index in selected.sorted() {
            for neighbor in [index - 1, index + 1] where blocks.indices.contains(neighbor) && !selected.contains(neighbor) {
                let count = blocks[neighbor].count + 1
                if count <= available {
                    selected.insert(neighbor)
                    available -= count
                }
            }
        }
        return selected.sorted()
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
