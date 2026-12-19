import Foundation
import OSLog
import UIKit
import WebKit

@MainActor
enum LaTeXPDFTool {
    struct Result {
        let data: Data
        let filename: String
        let engine: String
        let log: String
    }

    struct CompilationError: LocalizedError {
        let detail: String
        let log: String
        let canReviseSource: Bool

        var errorDescription: String? { detail }

        var diagnosticLog: String {
            guard log.contains(where: { !$0.isWhitespace }) else { return detail }
            return log.hasPrefix(detail) ? log : "\(detail)\n\n\(log)"
        }

        init(detail: String, log: String, canReviseSource: Bool = true) {
            self.detail = detail.contains(where: { !$0.isWhitespace }) ? detail : "Ошибка LaTeX."
            self.log = log
            self.canReviseSource = canReviseSource
        }
    }

    fileprivate enum Failure: LocalizedError {
        case invalidSource(String)
        case invalidFilename(String)
        case missingMain(String?)
        case duplicateFile(String)
        case invalidResourceOverride(String)
        case unsupportedEngine(String)
        case inputTooLarge
        case unavailable
        case timedOut
        case pdfTooLarge

        var errorDescription: String? {
            switch self {
            case .invalidSource(let filename): "Не удалось прочитать \(filename). Сохраните исходник в UTF‑8, UTF‑16 или UTF‑32."
            case .invalidFilename(let filename): "Имя файла \(filename) не подходит для LaTeX-проекта. Переименуйте файл и прикрепите его заново."
            case .missingMain(let filename):
                if let filename {
                    "Главный файл \(filename) не найден среди вложений."
                } else {
                    "Прикрепите файл .tex или вставьте полный LaTeX-документ. Если файлов несколько, укажите имя главного."
                }
            case .duplicateFile(let filename): "В проекте два файла с именем \(filename). Прикрепите по одному файлу с каждым именем."
            case .invalidResourceOverride(let filename): "Нельзя исправить файл \(filename): он должен быть дополнительным текстовым исходником LaTeX из вложений."
            case .unsupportedEngine(let engine): "Этот документ требует \(engine). В Astrolabe доступен pdfLaTeX."
            case .inputTooLarge: "Исходник может занимать до 1 МБ, один дополнительный файл — до 12 МБ, весь проект — до 24 МБ и 64 файлов."
            case .unavailable: "Не удалось запустить локальный LaTeX-движок."
            case .timedOut: "LaTeX не завершил сборку за отведённое время. Проверьте подключения пакетов и доступ к сети."
            case .pdfTooLarge: "Готовый PDF превышает ограничение в 24 МБ."
            }
        }
    }

    private struct Input: Sendable {
        let source: String
        let mainFile: String
        let files: [String: String]
    }

    nonisolated private static let maximumFileBytes = 12 * 1_024 * 1_024
    nonisolated private static let maximumProjectBytes = 24 * 1_024 * 1_024
    fileprivate static let maximumPDFBytes = 24 * 1_024 * 1_024
    nonisolated private static let maximumSourceBytes = 1_024 * 1_024
    nonisolated private static let extensions: Set<String> = [
        "bbl", "bbx", "bib", "bst", "cbx", "cfg", "clo", "cls", "csv", "dat", "dbx", "def", "enc",
        "eps", "fd", "jpeg", "jpg", "ldf", "ltx", "map", "otf", "pdf", "pfb", "pgf", "png", "sty",
        "tex", "tfm", "tikz", "tsv", "ttc", "ttf", "txt"
    ]
    nonisolated private static let textExtensions: Set<String> = [
        "bbl", "bbx", "bib", "bst", "cbx", "cfg", "clo", "cls", "csv", "dat", "dbx", "def", "enc",
        "fd", "ldf", "ltx", "map", "pgf", "sty", "tex", "tikz", "tsv", "txt"
    ]
    nonisolated private static let editableExtensions: Set<String> = [
        "bbl", "bbx", "bib", "bst", "cbx", "cfg", "clo", "cls", "dbx", "def", "fd", "ldf", "ltx",
        "pgf", "sty", "tex", "tikz"
    ]

    static func compile(
        source: String?, mainFile: String?, assets: [ChatAttachment], engine: String?,
        resourceOverrides: [String: String] = [:]
    ) async throws -> Result {
        let input = try await Self.readProject(source: source, mainFile: mainFile, assets: assets, engine: engine,
                                               resourceOverrides: resourceOverrides)
        try Task.checkCancellation()
        let run = try LaTeXRun()
        let output = try await run.execute(arguments: [
            "source": input.source,
            "mainFile": input.mainFile,
            "files": input.files,
            "maximumPDFBytes": maximumPDFBytes
        ])
        let stem = (input.mainFile as NSString).deletingPathExtension
        return Result(data: output.data, filename: "\(stem).pdf", engine: "pdfLaTeX", log: output.log)
    }

    nonisolated static func source(from attachment: ChatAttachment) async throws -> String {
        try Task.checkCancellation()
        return try decodeUnicodeText(read(attachment, limit: maximumSourceBytes), filename: attachment.name)
    }

    nonisolated static func editableResource(from attachment: ChatAttachment) async throws -> String? {
        try Task.checkCancellation()
        let name = attachment.name
        guard attachment.kind == .document, editableExtensions.contains((name as NSString).pathExtension.lowercased()) else {
            return nil
        }
        guard validFilename(name) else { throw Failure.invalidFilename(name) }
        return try decodeUnicodeText(read(attachment, limit: maximumFileBytes), filename: name)
    }

    nonisolated private static func readProject(
        source: String?, mainFile: String?, assets: [ChatAttachment], engine: String?, resourceOverrides: [String: String]
    ) async throws -> Input {
        try Task.checkCancellation()
        var names = Set<String>()
        let resources = assets.filter { extensions.contains(($0.name as NSString).pathExtension.lowercased()) }
        guard resources.count <= 64 else { throw Failure.inputTooLarge }
        for resource in resources {
            let name = resource.name
            guard validFilename(name) else { throw Failure.invalidFilename(name) }
            guard names.insert(name.lowercased()).inserted else { throw Failure.duplicateFile(name) }
        }
        let chosen: ChatAttachment?
        if source != nil {
            chosen = nil
        } else if let mainFile {
            guard let match = resources.first(where: { $0.name.caseInsensitiveCompare(mainFile) == .orderedSame }) else {
                throw Failure.missingMain(mainFile)
            }
            chosen = match
        } else {
            let texFiles = resources.filter { ($0.name as NSString).pathExtension.lowercased() == "tex" }
            chosen = texFiles.count == 1 ? texFiles.first : texFiles.first { $0.name.lowercased() == "main.tex" }
        }

        let text: String
        if let source {
            text = source
        } else if let chosen {
            text = try await Self.source(from: chosen)
        } else {
            throw Failure.missingMain(nil)
        }
        guard text.utf8.count <= maximumSourceBytes else { throw Failure.inputTooLarge }
        let document = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let filename = chosen?.name ?? mainFile ?? "document.tex"
        guard validFilename(filename), (filename as NSString).pathExtension.lowercased() == "tex" else {
            throw Failure.invalidFilename(filename)
        }
        guard !document.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.invalidSource(filename)
        }
        var total = document.utf8.count
        var additionalFiles: [String: String] = [:]
        var overrides = resourceOverrides
        for attachment in resources where attachment.id != chosen?.id {
            try Task.checkCancellation()
            guard attachment.name.caseInsensitiveCompare(filename) != .orderedSame else { throw Failure.duplicateFile(filename) }
            var contents: Data
            if let replacement = overrides.removeValue(forKey: attachment.name) {
                guard try await editableResource(from: attachment) != nil else {
                    throw Failure.invalidResourceOverride(attachment.name)
                }
                guard replacement.utf8.count <= maximumFileBytes else { throw Failure.inputTooLarge }
                contents = Data(try decodeUnicodeText(Data(replacement.utf8), filename: attachment.name).utf8)
            } else {
                contents = try read(attachment, limit: maximumFileBytes)
                // pdfLaTeX expects UTF-8 input files, including chapters and bibliographies.
                // Convert explicitly marked Unicode text without altering binary resources or unmarked code/data files.
                if textExtensions.contains((attachment.name as NSString).pathExtension.lowercased()),
                   unicodeBOM(contents) != nil {
                    contents = Data(try decodeUnicodeText(contents, filename: attachment.name).utf8)
                }
            }
            guard contents.count <= maximumFileBytes else { throw Failure.inputTooLarge }
            total += contents.count
            guard total <= maximumProjectBytes else { throw Failure.inputTooLarge }
            additionalFiles[attachment.name] = contents.base64EncodedString()
        }
        if let filename = overrides.keys.sorted().first { throw Failure.invalidResourceOverride(filename) }
        try validateEngine(engine, document: document)
        return Input(source: document, mainFile: filename, files: additionalFiles)
    }

    nonisolated private static func validFilename(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && name.utf8.count <= 200 &&
            name.rangeOfCharacter(from: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))) == nil
    }

    nonisolated private static func read(_ attachment: ChatAttachment, limit: Int) throws -> Data {
        guard attachment.byteCount <= Int64(limit) else { throw Failure.inputTooLarge }
        let contents = try Data(contentsOf: attachment.fileURL, options: .mappedIfSafe)
        guard contents.count <= limit else { throw Failure.inputTooLarge }
        return contents
    }

    nonisolated private static func decodeUnicodeText(_ data: Data, filename: String) throws -> String {
        guard let decoded = String(data: data, encoding: unicodeBOM(data) ?? .utf8),
              !decoded.contains("\0") else { throw Failure.invalidSource(filename) }
        return decoded.hasPrefix("\u{FEFF}") ? String(decoded.dropFirst()) : decoded
    }

    nonisolated private static func unicodeBOM(_ data: Data) -> String.Encoding? {
        if data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) || data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) { return .utf32 }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return .utf16 }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return .utf8 }
        return nil
    }

    nonisolated static func validateEngine(_ requested: String?, document: String = "") throws {
        let preamble = document.components(separatedBy: "\\begin{document}").first ?? document
        let directive = preamble.split(whereSeparator: \.isNewline).prefix(20).compactMap { line -> String? in
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].range(
                of: #"^\s*%\s*!\s*TEX\s+(program|TS-program)\s*$"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil else { return nil }
            return parts[1].trimmingCharacters(in: .whitespaces)
        }.first
        if let requested {
            guard requested.lowercased() == "pdflatex" else { throw Failure.unsupportedEngine(requested) }
        } else if let directive, !["pdflatex", "xelatex", "lualatex"].contains(directive.lowercased()) {
            throw Failure.unsupportedEngine(directive)
        }
    }
}

@MainActor
private final class LaTeXRun: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private typealias Output = (data: Data, log: String)
    private static let name = "latexResult"
    private static let logger = Logger(subsystem: "dev.kontur.localmodels", category: "LaTeX")
    private static let dataStoreIdentifier = UUID(uuidString: "561D8002-1A71-46F7-92F5-5A7E207A2C0F")!
    private let page: URL
    private let script: URL
    private let runtime: URL
    private var server: LaTeXRuntimeServer?
    private var pageURL: URL?
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Output, Error>?
    private var arguments: [String: Any]?
    private var deadline: Task<Void, Never>?
    private var startupDeadline: Task<Void, Never>?
    private var start: Task<Void, Never>?

    init(bundle: Bundle = .main) throws {
        guard let page = bundle.url(forResource: "LaTeXRunner", withExtension: "html"),
              let script = bundle.url(forResource: "LaTeXRunner", withExtension: "js"),
              let runtime = bundle.url(forResource: "LaTeXRuntime", withExtension: nil) else {
            throw LaTeXPDFTool.Failure.unavailable
        }
        self.page = page
        self.script = script
        self.runtime = runtime
        super.init()
    }

    func execute(arguments: [String: Any]) async throws -> (data: Data, log: String) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                self.arguments = arguments
                if Task.isCancelled {
                    finish(.failure(CancellationError()))
                    return
                }
                deadline = Task {
                    do {
                        try await Task.sleep(for: .seconds(150))
                        finish(.failure(LaTeXPDFTool.Failure.timedOut))
                    } catch {}
                }
                listen(useAnyPort: false)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func listen(useAnyPort: Bool) {
        do {
            let server = try LaTeXRuntimeServer(page: page, script: script, runtime: runtime, useAnyPort: useAnyPort)
            self.server = server
            server.start { [weak self, weak server] url in
                Task { @MainActor in
                    guard let self, let server, self.server === server, self.pageURL == nil else { return }
                    if let url { self.openPage(url) }
                    else { self.listenerFailed(useAnyPort: useAnyPort) }
                }
            }
        } catch {
            listenerFailed(useAnyPort: useAnyPort)
        }
    }

    private func listenerFailed(useAnyPort: Bool) {
        server?.stop()
        server = nil
        if useAnyPort {
            finish(.failure(LaTeXPDFTool.Failure.unavailable))
        } else {
            listen(useAnyPort: true)
        }
    }

    private func openPage(_ url: URL) {
        pageURL = url
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: Self.dataStoreIdentifier)
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.userContentController.add(self, name: Self.name)
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.navigationDelegate = self
        webView = view
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow?.addSubview(view)
        startupDeadline = Task {
            do {
                try await Task.sleep(for: .seconds(15))
                Self.logger.error("LaTeX module did not send its ready message.")
                finish(.failure(LaTeXPDFTool.Failure.unavailable))
            } catch {}
        }
        view.load(URLRequest(url: url))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.name, message.frameInfo.isMainFrame, message.frameInfo.request.url == pageURL,
              let body = message.body as? [String: String] else { return }
        switch body["kind"] {
        case "ready":
            guard let arguments, let webView else { return }
            self.arguments = nil
            startupDeadline?.cancel()
            start = Task {
                do {
                    _ = try await webView.callAsyncJavaScript(
                        "startLaTeX(input);", arguments: ["input": arguments], in: nil, contentWorld: .page
                    )
                } catch {
                    failToStart("script invocation", error: error)
                }
            }
        case "pdf":
            guard let base64 = body["base64"], let data = Data(base64Encoded: base64),
                  data.count <= LaTeXPDFTool.maximumPDFBytes, data.starts(with: Data("%PDF-".utf8)) else {
                finish(.failure(LaTeXPDFTool.Failure.unavailable))
                return
            }
            finish(.success((data, body["log"] ?? "")))
        case "error", "runtimeError":
            finish(.failure(LaTeXPDFTool.CompilationError(
                detail: body["error"] ?? "Ошибка LaTeX.", log: body["log"] ?? "",
                canReviseSource: body["kind"] == "error"
            )))
        case "tooLarge":
            finish(.failure(LaTeXPDFTool.Failure.pdfTooLarge))
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.targetFrame?.isMainFrame == true && action.request.url == pageURL ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        failToStart("provisional navigation", error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failToStart("navigation", error: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Self.logger.error("LaTeX WebKit content process terminated.")
        finish(.failure(LaTeXPDFTool.Failure.unavailable))
    }

    private func failToStart(_ stage: String, error: any Error) {
        let error = error as NSError
        Self.logger.error("LaTeX \(stage, privacy: .public) failed with \(error.domain, privacy: .public) code \(error.code).")
        finish(.failure(LaTeXPDFTool.Failure.unavailable))
    }

    private func finish(_ output: Result<Output, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        arguments = nil
        deadline?.cancel()
        startupDeadline?.cancel()
        start?.cancel()
        if let webView {
            webView.evaluateJavaScript("window.stopLaTeX?.()")
            webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.name)
            webView.navigationDelegate = nil
            webView.stopLoading()
            webView.removeFromSuperview()
            self.webView = nil
        }
        server?.stop()
        server = nil
        continuation.resume(with: output)
    }
}
