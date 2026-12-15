import Foundation
import UIKit
import WebKit

@MainActor
enum PythonTool {
    static let maximumInputBytes = 16_384
    private static let maximumOutputBytes = 8_192
    private static let executionTimeout: Duration = .seconds(15)

    static func run(code: String, input: String?) async throws -> String {
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              code.utf8.count <= maximumInputBytes,
              (input?.utf8.count ?? 0) <= maximumInputBytes else {
            throw Failure.invalidInput
        }

        try Task.checkCancellation()
        let first = try PythonRun(
            maximumOutputBytes: maximumOutputBytes, startupTimeout: .seconds(10), executionTimeout: executionTimeout
        )
        do {
            return try await first.execute(code: code, input: input)
        } catch Failure.startupTimeout {
            try Task.checkCancellation()
            // A stalled WebKit bootstrap can be restarted before guest code begins.
            let retry = try PythonRun(
                maximumOutputBytes: maximumOutputBytes, startupTimeout: .seconds(20), executionTimeout: executionTimeout
            )
            return try await retry.execute(code: code, input: input)
        }
    }

    fileprivate enum Failure: LocalizedError {
        case invalidInput
        case unavailable
        case startupTimeout
        case timeout
        case script(String, output: String)

        var errorDescription: String? {
            switch self {
            case .invalidInput:
                "Нужен непустой код Python. Лимит кода и входных данных — по 16 КБ."
            case .unavailable, .startupTimeout:
                "Не удалось запустить локальную среду Python."
            case .timeout:
                "Выполнение Python остановлено по истечении 15 секунд."
            case .script(let detail, let output):
                output.isEmpty ? "Ошибка Python: \(detail)" : "Ошибка Python: \(detail)\n\n\(output)"
            }
        }
    }
}

@MainActor
private final class PythonRun: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private static let messageName = "pythonResult"

    private let pageURL: URL
    private let runtimeURL: URL
    private let maximumOutputBytes: Int
    private let startupTimeout: Duration
    private let executionTimeout: Duration
    private var webView: WKWebView?
    private var startup: Task<Void, Never>?
    private var startupDeadline: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var continuation: CheckedContinuation<String, Error>?
    private var request: (code: String, input: String?)?

    init(maximumOutputBytes: Int, startupTimeout: Duration, executionTimeout: Duration) throws {
        guard let pageURL = Bundle.main.url(forResource: "PythonRunner", withExtension: "html"),
              let runtimeURL = Bundle.main.url(forResource: "PyodideRuntime", withExtension: nil) else {
            throw PythonTool.Failure.unavailable
        }
        self.pageURL = pageURL
        self.runtimeURL = runtimeURL
        self.maximumOutputBytes = maximumOutputBytes
        self.startupTimeout = startupTimeout
        self.executionTimeout = executionTimeout
    }

    func execute(code: String, input: String?) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                if Task.isCancelled {
                    finish(.failure(CancellationError()))
                    return
                }

                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .nonPersistent()
                configuration.preferences.inactiveSchedulingPolicy = .none
                configuration.userContentController.add(self, name: Self.messageName)
                let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
                webView.isOpaque = false
                webView.backgroundColor = .clear
                webView.alpha = 0.01
                webView.isUserInteractionEnabled = false
                webView.accessibilityElementsHidden = true
                let window = UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .first(where: { $0.activationState == .foregroundActive })?.keyWindow
                window?.addSubview(webView)
                webView.navigationDelegate = self
                self.webView = webView
                // The worker receives only these fixed runtime assets through the trusted page.
                // Give WebKit read access to that page alone, outside the app's data container.
                request = (code, input)
                webView.loadFileURL(pageURL, allowingReadAccessTo: pageURL)

                startupDeadline = Task { [startupTimeout] in
                    do {
                        try await Task.sleep(for: startupTimeout)
                        self.finish(.failure(PythonTool.Failure.startupTimeout))
                    } catch {}
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.finish(.failure(CancellationError()))
            }
        }
    }

    private func sendRequest() async {
        guard let request, let webView else { return }
        self.request = nil
        do {
            for name in ["pyodide.mjs", "pyodide.asm.mjs", "pyodide.asm.wasm", "python_stdlib.zip", "pyodide-lock.json"] {
                try Task.checkCancellation()
                guard self.webView === webView else { return }
                let assetURL = runtimeURL.appendingPathComponent(name)
                let data = try await Self.encodeAsset(at: assetURL)
                _ = try await webView.callAsyncJavaScript(
                    "installAsset(name, base64);", arguments: ["name": name, "base64": data], in: nil, contentWorld: .page
                )
            }
            try Task.checkCancellation()
            guard self.webView === webView else { return }
            _ = try await webView.callAsyncJavaScript(
                "startPython(code, input, maxOutputBytes);",
                arguments: ["code": request.code, "input": request.input as Any? ?? NSNull(), "maxOutputBytes": maximumOutputBytes],
                in: nil,
                contentWorld: .page
            )
        } catch is CancellationError {
            finish(.failure(CancellationError()))
        } catch {
            finish(.failure(PythonTool.Failure.unavailable))
        }
    }

    nonisolated private static func encodeAsset(at url: URL) async throws -> String {
        try Data(contentsOf: url, options: .mappedIfSafe).base64EncodedString()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.messageName, message.frameInfo.isMainFrame,
              let body = message.body as? [String: String], let kind = body["kind"] else { return }
        switch kind {
        case "ready":
            guard startup == nil else { return }
            startup = Task { await self.sendRequest() }
        case "prepared":
            guard deadline == nil, let webView else { return }
            startupDeadline?.cancel()
            startupDeadline = nil
            deadline = Task { [executionTimeout] in
                do {
                    try await Task.sleep(for: executionTimeout)
                    self.finish(.failure(PythonTool.Failure.timeout))
                } catch {}
            }
            webView.evaluateJavaScript("runPreparedPython()") { _, error in
                if error != nil {
                    self.finish(.failure(PythonTool.Failure.unavailable))
                }
            }
        case "result":
            finish(.success(bounded(body["output"] ?? "")))
        case "error":
            finish(.failure(PythonTool.Failure.script(
                bounded(body["error"] ?? "Неизвестная ошибка."), output: bounded(body["output"] ?? "")
            )))
        case "unavailable":
            finish(.failure(PythonTool.Failure.unavailable))
        default:
            break
        }
    }

    private func bounded(_ value: String) -> String {
        var bytes = value.utf8.prefix(maximumOutputBytes)
        if bytes.count < value.utf8.count {
            let end = bytes.lastIndex(where: { $0 & 0xC0 != 0x80 }) ?? bytes.startIndex
            bytes = bytes[..<end]
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        navigationAction.targetFrame?.isMainFrame == true && navigationAction.request.url == pageURL ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish(.failure(PythonTool.Failure.unavailable))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finish(.failure(PythonTool.Failure.unavailable))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(PythonTool.Failure.unavailable))
    }

    private func finish(_ result: Result<String, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        startup?.cancel()
        startup = nil
        startupDeadline?.cancel()
        startupDeadline = nil
        deadline?.cancel()
        deadline = nil
        request = nil
        if let webView {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageName)
            webView.navigationDelegate = nil
            webView.stopLoading()
            // Destroy the page's worker even when guest code is stuck in a synchronous loop.
            webView.evaluateJavaScript("stopPython()")
            webView.removeFromSuperview()
            self.webView = nil
        }
        continuation.resume(with: result)
    }
}
