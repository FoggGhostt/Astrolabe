import Darwin
import Foundation

enum WebChatTools {
    private static let resourceTimeout = TimeInterval(20)

    static func googleSearchURL(query: String) throws -> URL {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.utf8.count <= 800 else { throw WebChatToolError.invalidQuery }

        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "www.google.com"
        endpoint.path = "/search"
        endpoint.queryItems = [URLQueryItem(name: "q", value: query)]
        // Google decodes '+' as a space in search query parameters.
        endpoint.percentEncodedQuery = endpoint.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = endpoint.url else { throw WebChatToolError.invalidQuery }
        return url
    }

    static func fetch(url: String) async throws -> String {
        try await fetchPage(url: url).fullText
    }

    static func fetchPage(url: String) async throws -> WebPage {
        let initialValue = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard initialValue.utf8.count <= 2_048, let initialURL = URL(string: initialValue) else {
            throw WebChatToolError.invalidURL
        }

        let session = makeSession(resourceTimeout: resourceTimeout)
        defer { session.invalidateAndCancel() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(resourceTimeout))
        var visited = Set<URL>()
        var destination = initialURL
        while true {
            try Task.checkCancellation()
            guard clock.now < deadline else { throw URLError(.timedOut) }
            guard let requestURL = redirectIdentity(of: destination), visited.insert(requestURL).inserted else {
                throw WebChatToolError.redirect
            }
            try await PublicWebAddress.validate(destination)
            var request = URLRequest(url: destination)
            request.setValue("text/html, application/xhtml+xml, text/plain;q=0.9, text/markdown;q=0.8, text/csv;q=0.7, application/json;q=0.7",
                             forHTTPHeaderField: "Accept")
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
            let http = try requireHTTP(response)
            if [301, 302, 303, 307, 308].contains(http.statusCode) {
                bytes.task.cancel()
                guard let location = http.value(forHTTPHeaderField: "Location"), location.utf8.count <= 2_048,
                      let next = URL(string: location, relativeTo: destination)?.absoluteURL else {
                    throw WebChatToolError.redirect
                }
                if next.fragment == nil, let fragment = destination.fragment,
                   var components = URLComponents(url: next, resolvingAgainstBaseURL: true) {
                    components.fragment = fragment
                    destination = components.url ?? next
                } else {
                    destination = next
                }
                continue
            }
            try requireSuccess(http)

            let mimeType = http.mimeType?.lowercased() ?? ""
            let isHTML = mimeType == "text/html" || mimeType == "application/xhtml+xml"
            let isJSON = mimeType == "application/json" || mimeType.hasSuffix("+json")
            guard isHTML || isJSON || ["text/plain", "text/markdown", "text/csv"].contains(mimeType) else {
                throw WebChatToolError.unsupportedContent
            }
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            try Task.checkCancellation()
            let source = WebPageText.decode(data, encodingName: http.textEncodingName)
            let page = isHTML
                ? WebPageText.html(source, url: destination)
                : WebPageText.plain(source, url: destination)
            guard page.hasContent else { throw WebChatToolError.emptyPage }
            return page
        }
    }

    private static func redirectIdentity(of url: URL) -> URL? {
        guard var components = URLComponents(url: url.standardized, resolvingAgainstBaseURL: true) else {
            return nil
        }
        components.host = components.host?.lowercased()
        components.scheme = components.scheme?.lowercased()
        components.fragment = nil
        if components.port == 443 { components.port = nil }
        if components.path.isEmpty { components.path = "/" }
        return components.url
    }

    static func makeSession(resourceTimeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = min(12, resourceTimeout)
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    static func redirectLocation(at url: URL, using session: URLSession) async -> URL? {
        guard let (bytes, response) = try? await session.bytes(from: url, delegate: NoRedirects()) else { return nil }
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse,
              [301, 302, 303, 307, 308].contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"), location.utf8.count <= 2_048 else { return nil }
        return URL(string: location, relativeTo: url)?.absoluteURL
    }

    private static func requireHTTP(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw WebChatToolError.invalidResponse }
        return http
    }

    private static func requireSuccess(_ response: HTTPURLResponse) throws {
        guard (200...299).contains(response.statusCode) else {
            throw WebChatToolError.httpStatus(response.statusCode)
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

private enum PublicWebAddress {
    static func validate(_ url: URL) async throws {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(),
              url.user() == nil, url.password() == nil, url.port == nil || url.port == 443 else {
            throw WebChatToolError.invalidURL
        }

        let domain = host.hasSuffix(".") ? String(host.dropLast()) : host
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        // Require conventional DNS names; IP literals, LAN names and nonstandard ports are outside this tool's scope.
        guard labels.count >= 2, domain.utf8.count <= 253,
              let suffix = labels.last, suffix.utf8.contains(where: { (97...122).contains($0) }),
              !["local", "localhost", "localdomain", "internal", "lan", "home", "test", "invalid", "onion"].contains(String(suffix)),
              labels.allSatisfy({ label in
                  (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                      && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }) else { throw WebChatToolError.nonPublicURL }

        // Resolve off the UI actor. Require all advertised addresses to be public before URLSession connects.
        let isPublic = try await Task.detached(priority: .utility) { try hasPublicAddresses(domain) }.value
        try Task.checkCancellation()
        guard isPublic else { throw WebChatToolError.nonPublicURL }
    }

    private static func hasPublicAddresses(_ domain: String) throws -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var head: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(domain, nil, &hints, &head) == 0, let head else { throw WebChatToolError.hostLookup }
        defer { freeaddrinfo(head) }

        var current: UnsafeMutablePointer<addrinfo>? = head
        while let address = current {
            guard let socketAddress = address.pointee.ai_addr else { return false }
            switch address.pointee.ai_family {
            case AF_INET:
                let ipv4 = socketAddress.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                guard withUnsafeBytes(of: ipv4.s_addr, { isPublicIPv4($0[...]) }) else { return false }
            case AF_INET6:
                let ipv6 = socketAddress.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                guard withUnsafeBytes(of: ipv6, { isPublicIPv6($0) }) else { return false }
            default:
                return false
            }
            current = address.pointee.ai_next
        }
        return true
    }

    private static func isPublicIPv4(_ bytes: UnsafeRawBufferPointer.SubSequence) -> Bool {
        let first = bytes[bytes.startIndex]
        let second = bytes[bytes.startIndex + 1]
        let third = bytes[bytes.startIndex + 2]
        switch (first, second, third) {
        case (0, _, _), (10, _, _), (127, _, _), (224...255, _, _),
             (100, 64...127, _), (169, 254, _), (172, 16...31, _), (192, 168, _),
             (192, 0, _), (192, 88, 99), (198, 18...19, _), (198, 51, 100), (203, 0, 113):
            return false
        default:
            return true
        }
    }

    private static func isPublicIPv6(_ bytes: UnsafeRawBufferPointer) -> Bool {
        // The well-known NAT64 prefix can reach a public IPv4 destination on IPv6-only networks.
        if bytes.prefix(12).elementsEqual([0, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0]) {
            return isPublicIPv4(bytes.suffix(4))
        }
        guard (0x20...0x3f).contains(bytes[0]) else { return false }
        switch (bytes[0], bytes[1], bytes[2], bytes[3]) {
        case (0x20, 0x01, 0...1, _), (0x20, 0x01, 0x0d, 0xb8), (0x20, 0x02, _, _), (0x3f, 0xff, _, _):
            return false
        default:
            return true
        }
    }
}

private enum WebChatToolError: LocalizedError {
    case invalidQuery
    case invalidURL, nonPublicURL, hostLookup, invalidResponse, redirect, unsupportedContent, emptyPage
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidQuery: "Введите непустой и короткий запрос для поиска."
        case .invalidURL: "Укажите общедоступную ссылку HTTPS без имени пользователя, пароля и нестандартного порта."
        case .nonPublicURL: "Инструмент открывает ссылки только на общедоступные сайты."
        case .hostLookup: "Не удалось найти адрес сайта. Проверьте ссылку и подключение к интернету."
        case .invalidResponse: "Сайт вернул некорректный ответ."
        case .redirect: "Сайт повторил перенаправление или вернул некорректную ссылку."
        case .unsupportedContent: "По ссылке нет HTML-страницы или поддерживаемого текстового файла."
        case .emptyPage: "В ответе сайта не найден читаемый текст."
        case .httpStatus(let code): "Сайт ответил ошибкой HTTP \(code)."
        }
    }
}
