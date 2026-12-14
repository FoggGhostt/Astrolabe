import AppIntents
import SwiftUI

struct ShowModelAnswerIntent: AppIntent {
    static let title: LocalizedStringResource = "Показать оформленный ответ"
    static let description = IntentDescription("Показывает текст из предыдущего действия с форматированием Markdown.")

    @Parameter(title: "Ответ", requestValueDialog: "Какой текст показать?")
    var answer: String

    static var parameterSummary: some ParameterSummary {
        Summary("Показать оформленный ответ \(\.$answer)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ShowsSnippetView {
        .result(value: answer, view: await ShortcutAnswerView.prepared(text: answer))
    }
}

struct ShortcutAnswerView: View {
    private let blocks: [ChatMarkdownBlock]
    private let highlightedCode: [CodeSyntaxInput: AttributedString]

    static func prepared(text: String) async -> Self {
        let blocks = ChatMarkdownCache().blocks(for: text)
        let highlightedCode = await ChatMarkdownView.prepareHighlights(for: blocks)
        return Self(blocks: blocks, highlightedCode: highlightedCode)
    }

    var body: some View {
        ShortcutMarkdownView(blocks: blocks, highlightedCode: highlightedCode)
            .padding(12)
    }
}
