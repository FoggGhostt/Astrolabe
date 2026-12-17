import Foundation
import UIKit
import WebKit

@MainActor
enum GoogleWebSearch {
    struct Result: Sendable {
        let title: String
        let url: URL?
        let snippet: String
    }

    static func search(query: String) async throws -> [Result] {
        let url = try WebChatTools.googleSearchURL(query: query)
        let reader = GoogleSearchPage()
        let results = try await reader.read(url)
        return try await resolvingGoogleLinks(in: results)
    }

    private static func resolvingGoogleLinks(in results: [Result]) async throws -> [Result] {
        try Task.checkCancellation()
        let redirects = results.enumerated().compactMap { index, result -> (Int, URL)? in
            guard let url = result.url, ChatMarkdownLinks.isGoogleRedirect(url) else { return nil }
            return (index, url)
        }
        guard !redirects.isEmpty else { return results }

        let session = WebChatTools.makeSession(resourceTimeout: 5)
        defer { session.invalidateAndCancel() }
        var resolved = results
        await withTaskGroup(of: (Int, URL?).self) { group in
            for (index, url) in redirects {
                group.addTask { (index, await WebChatTools.redirectLocation(at: url, using: session)) }
            }
            for await (index, destination) in group {
                let original = results[index]
                let url = destination.flatMap { sourceURL($0) }
                resolved[index] = Result(title: original.title, url: url, snippet: original.snippet)
            }
        }
        try Task.checkCancellation()
        var seen = Set<URL>()
        return resolved.filter {
            guard let url = $0.url else { return true }
            var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
            components?.fragment = nil
            return seen.insert(components?.url ?? url).inserted
        }
    }

    private static func sourceURL(_ destination: URL) -> URL? {
        guard !ChatMarkdownLinks.isGoogleRedirect(destination),
              destination.absoluteString.utf8.count <= 2_048,
              let components = URLComponents(url: destination, resolvingAgainstBaseURL: true),
              GoogleSearchPage.isPublicHTTPS(components) else { return nil }
        let host = destination.host()?.lowercased()
        if host == "consent.google.com" || host == "sorry.google.com" { return nil }
        if host == "www.google.com" || host == "google.com",
           let first = destination.path.split(separator: "/").first,
           ["search", "sorry", "consent", "aclk", "imgres"].contains(first) { return nil }
        return destination
    }
}

@MainActor
private final class GoogleSearchPage: NSObject, WKNavigationDelegate {
    private typealias SearchResult = GoogleWebSearch.Result

    private static let timeout = Duration.seconds(35)
    private static let maximumResults = 5

    private var webView: WKWebView?
    private var sceneObserver: (any NSObjectProtocol)?
    private var continuation: CheckedContinuation<[SearchResult], any Error>?
    private var timeoutTask: Task<Void, Never>?
    private var extractionTask: Task<Void, Never>?
    private var responseStatus: Int?
    private var navigationFinished = false

    func read(_ url: URL) async throws -> [GoogleWebSearch.Result] {
        try Task.checkCancellation()
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive && $0.keyWindow != nil }),
              let window = scene.keyWindow else {
            throw SearchError.inactive
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                guard !Task.isCancelled else {
                    finish(.failure(CancellationError()))
                    return
                }

                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .nonPersistent()
                configuration.preferences.inactiveSchedulingPolicy = .none
                let webView = WKWebView(frame: window.bounds, configuration: configuration)
                webView.alpha = 0.01
                webView.isUserInteractionEnabled = false
                webView.accessibilityElementsHidden = true
                webView.navigationDelegate = self
                window.insertSubview(webView, at: 0)
                self.webView = webView

                sceneObserver = NotificationCenter.default.addObserver(
                    forName: UIScene.willDeactivateNotification,
                    object: scene,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.finish(.failure(SearchError.inactive))
                    }
                }
                timeoutTask = Task { [weak self] in
                    do {
                        try await Task.sleep(for: Self.timeout)
                        self?.finish(.failure(SearchError.timeout))
                    } catch {}
                }
                webView.load(URLRequest(url: url))
            }
        } onCancel: {
            Task { @MainActor in
                self.finish(.failure(CancellationError()))
            }
        }
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let frame = navigationAction.targetFrame else { return .cancel }
        guard frame.isMainFrame else { return .allow }
        guard let url = navigationAction.request.url else { return .cancel }
        let host = url.host()?.lowercased()
        if host == "consent.google.com" || url.path == "/consent" {
            finish(.failure(SearchError.consent))
            return .cancel
        }
        if host == "sorry.google.com" || url.path == "/sorry" || url.path.hasPrefix("/sorry/") {
            finish(.failure(SearchError.captcha))
            return .cancel
        }
        guard url.scheme == "https", host == "www.google.com" || host == "google.com", url.path == "/search" else {
            finish(.failure(SearchError.interstitial))
            return .cancel
        }
        return .allow
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        guard navigationResponse.isForMainFrame,
              let response = navigationResponse.response as? HTTPURLResponse else { return .allow }
        let status = response.statusCode
        responseStatus = (200...299).contains(status) ? nil : status
        if responseStatus == nil || ([403, 429, 503].contains(status) && navigationResponse.canShowMIMEType) {
            return .allow
        }
        finish(.failure(SearchError.httpStatus(status)))
        return .cancel
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        navigationFinished = false
        extractionTask?.cancel()
        extractionTask = Task { [weak self, weak webView] in
            guard let self, let webView else { return }
            await readResults(in: webView)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationFinished = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish(.failure(SearchError.loadFailed(error.localizedDescription)))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finish(.failure(SearchError.loadFailed(error.localizedDescription)))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(SearchError.unreadable))
    }

    private func readResults(in webView: WKWebView) async {
        var attemptsAfterLoad = 0
        while !Task.isCancelled, self.webView === webView {
            let json = await Self.extractPage(in: webView)
            guard !Task.isCancelled, self.webView === webView else { return }
            if let json, let page = try? JSONDecoder().decode(Page.self, from: Data(json.utf8)) {
                switch page.status {
                case .captcha:
                    finish(.failure(SearchError.captcha))
                    return
                case .consent:
                    finish(.failure(SearchError.consent))
                    return
                case .empty:
                    if let responseStatus {
                        finish(.failure(SearchError.httpStatus(responseStatus)))
                    } else {
                        finish(.success([]))
                    }
                    return
                case .results:
                    let results = Self.parseResults(page.items)
                    if !results.isEmpty {
                        finish(.success(results))
                        return
                    }
                case .pending:
                    break
                }
            }
            if navigationFinished {
                attemptsAfterLoad += 1
                if attemptsAfterLoad == 8 {
                    finish(.failure(responseStatus.map(SearchError.httpStatus) ?? SearchError.unreadable))
                    return
                }
            }
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch { return }
        }
    }

    private static func extractPage(in webView: WKWebView) async -> String? {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(extractionScript, in: nil, in: .defaultClient) { response in
                continuation.resume(returning: (try? response.get()) as? String)
            }
        }
    }

    private func finish(_ result: Swift.Result<[SearchResult], any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        extractionTask?.cancel()
        extractionTask = nil
        if let sceneObserver {
            NotificationCenter.default.removeObserver(sceneObserver)
            self.sceneObserver = nil
        }
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
        continuation.resume(with: result)
    }

    private static func parseResults(_ items: [Page.Item]) -> [SearchResult] {
        var seen = Set<URL>()
        var results: [SearchResult] = []
        for item in items {
            let title = String(item.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180))
            guard !title.isEmpty, item.url.utf8.count <= 2_048,
                  var components = URLComponents(string: item.url), isPublicHTTPS(components) else { continue }
            guard let url = components.url else { continue }
            components.fragment = nil
            guard let pageURL = components.url, seen.insert(pageURL).inserted else { continue }
            let snippet = String(item.snippet.trimmingCharacters(in: .whitespacesAndNewlines).prefix(480))
            results.append(SearchResult(title: title, url: url, snippet: snippet))
            if results.count == maximumResults { break }
        }
        return results
    }

    fileprivate static func isPublicHTTPS(_ components: URLComponents) -> Bool {
        guard components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil, components.port == nil || components.port == 443,
              let host = components.encodedHost?.lowercased() else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, host.utf8.count <= 253,
              let suffix = labels.last, suffix.utf8.contains(where: { (97...122).contains($0) }),
              !["localhost", "local", "localdomain", "internal", "home", "lan", "test", "invalid", "onion"].contains(String(suffix)) else {
            return false
        }
        return labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
    }

    private struct Page: Decodable {
        enum Status: String, Decodable {
            case results, empty, captcha, consent, pending
        }

        struct Item: Decodable {
            let title: String
            let url: String
            let snippet: String
        }

        let status: Status
        let items: [Item]
    }

    private enum SearchError: LocalizedError {
        case inactive, timeout, captcha, consent, interstitial, unreadable
        case loadFailed(String)
        case httpStatus(Int)

        var errorDescription: String? {
            switch self {
            case .inactive: "Чтобы выполнить поиск, откройте Astrolabe на экране."
            case .timeout: "Google не загрузил результаты вовремя."
            case .captcha: "Google запросил подтверждение, что вы человек."
            case .consent: "Google показал окно согласия перед выдачей."
            case .interstitial: "Google перенаправил запрос на другую страницу."
            case .unreadable: "Не удалось извлечь результаты из страницы Google."
            case .loadFailed(let reason): "Не удалось открыть поиск Google. \(reason)"
            case .httpStatus(let code): "Поиск Google вернул ошибку HTTP \(code)."
            }
        }
    }

    private static let extractionScript = #"""
        (() => {
          const output = (status, items = []) => JSON.stringify({ status, items });
          const text = (value, limit) => Array.from((value ?? "").replace(/\s+/g, " ").trim())
            .slice(0, limit).join("");
          const googleHost = hostname => hostname === "www.google.com" || hostname === "google.com";

          if (document.querySelector('#captcha-form, form[action*="/sorry/"], .g-recaptcha, iframe[src*="/recaptcha/"]')) {
            return output("captcha");
          }
          if (document.querySelector('#L2AGLb, #W0wltc, form[action*="consent.google."]')) {
            return output("consent");
          }

          const resultArea = document.querySelector("#search #rso, #rso") ?? document.querySelector("#search")
            ?? (document.querySelector("#main .vvjwJb") ? document.querySelector("#main") : null);
          const items = [];
          const seen = new Set();
          for (const heading of resultArea?.querySelectorAll('h3, .vvjwJb, [role="heading"][aria-level="3"]') ?? []) {
            if (heading.closest('#tads, #tadsb, [data-text-ad], [data-ad-slot], [data-ad-client], [aria-label="Sponsored"], [aria-label="Реклама"]')) {
              continue;
            }
            const anchor = heading.closest("a[href]") ?? heading.querySelector("a[href]");
            const title = text(heading.innerText, 180);
            if (!anchor || !title) continue;

            let url;
            try {
              url = new URL(anchor.href);
              if (googleHost(url.hostname) && url.pathname === "/url") {
                url = new URL(url.searchParams.get("url") ?? url.searchParams.get("q") ?? "");
              }
            } catch {
              continue;
            }
            if (url.protocol !== "https:" || url.username || url.password || url.port || url.href.length > 2048) continue;
            if (googleHost(url.hostname) && /^\/(?:search|url|aclk|imgres|sorry)(?:\/|$)/.test(url.pathname)) continue;
            if (/(^|\.)(?:doubleclick\.net|googleadservices\.com|googlesyndication\.com)$/.test(url.hostname)) continue;
            if (!/^(?:[a-z0-9-]+\.)+[a-z0-9-]*[a-z][a-z0-9-]*$/.test(url.hostname)
                || /\.(?:localhost|local|localdomain|internal|home|lan|test|invalid|onion)$/.test(url.hostname)) continue;
            const destination = new URL(url.href);
            destination.hash = "";
            if (seen.has(destination.href)) continue;

            const block = heading.closest('.MjjYud, .Gx5Zad, .ezO2md, [data-snhf], div.g') ?? anchor.parentElement?.parentElement;
            const snippet = block?.querySelector('[data-sncf], .VwiC3b, .IsZvec, .st, .BNeawe.s3v9rd');
            items.push({ title, url: url.href, snippet: text(snippet?.innerText, 480) });
            seen.add(destination.href);
            if (items.length === 5) break;
          }
          if (items.length) return output("results", items);

          const notice = text(document.querySelector("#topstuff, #rso")?.innerText, 1500);
          if (/did not match any documents|no results found for|no results containing all your search terms were found|ничего не найдено|не найдено ни одного документа/i.test(notice)) {
            return output("empty");
          }
          if (!resultArea) {
            const interstitial = text(document.body?.innerText, 2500);
            if (/our systems have detected unusual traffic|подозрительн\S*\s+трафик|необычн\S*\s+трафик/i.test(interstitial)) {
              return output("captcha");
            }
            if (/before you continue to google|прежде чем (?:перейти к|продолжить работу с) google/i.test(interstitial)) {
              return output("consent");
            }
          }
          return output("pending");
        })()
        """#
}
