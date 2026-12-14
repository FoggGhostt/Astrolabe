import Foundation
import JavaScriptCore
import SwiftUI

struct CodeSyntaxInput: Hashable, Sendable {
    let source: String
    let language: String

    init?(source: String, language: String?, detectLanguage: Bool) {
        let tag = language?.lowercased() ?? ""
        guard !source.isEmpty, source.utf8.count <= 32_768,
              !["txt", "text", "plain", "plaintext", "none"].contains(tag),
              !tag.isEmpty || detectLanguage else { return nil }
        self.source = source
        self.language = tag
    }
}

actor CodeSyntaxHighlighter {
    static let shared = CodeSyntaxHighlighter()

    private lazy var context: JSContext? = {
        guard let context = JSContext() else { return nil }
        for name in ["highlight.min", "tokenize-code"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "js"),
                  let script = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            _ = context.evaluateScript(script, withSourceURL: url)
            guard context.exception == nil else { return nil }
        }
        return context
    }()

    func highlight(_ input: CodeSyntaxInput) -> AttributedString? {
        guard !Task.isCancelled,
              let result = context?.objectForKeyedSubscript("tokenizeCode")
                .call(withArguments: [input.source, input.language]),
              !result.isNull, !result.isUndefined,
              let segments = result.toArray() as? [[String]] else { return nil }

        var source = ""
        var highlighted = AttributedString()
        for segment in segments {
            guard segment.count == 2 else { return nil }
            source += segment[1]
            var part = AttributedString(segment[1])
            if let color = Self.palette[segment[0]] {
                part[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = color
            }
            highlighted += part
        }
        guard source.utf8.elementsEqual(input.source.utf8) else { return nil }
        return highlighted
    }

    private static let palette: [String: Color] = [
        "keyword": Color(red: 0.79, green: 0.68, blue: 1.00),
        "string": Color(red: 0.65, green: 0.89, blue: 0.71),
        "number": Color(red: 0.97, green: 0.77, blue: 0.47),
        "comment": Color(red: 0.63, green: 0.65, blue: 0.72),
        "name": Color(red: 0.60, green: 0.80, blue: 1.00),
        "deletion": Color(red: 1.00, green: 0.65, blue: 0.70)
    ]
}
