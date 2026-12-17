import Foundation
import Network

// WebKit needs a same-origin HTTP URL for the Worker and WASM. This listener serves
// only immutable app resources on loopback. Documents go directly through WebKit.
final class LaTeXRuntimeServer: Sendable {
    static let release = "tl2026-0cc2592f50103429"
    private static let packageOrigin = "https://packages.siglum.org"
    private static let queue = DispatchQueue(label: "dev.kontur.latex.runtime", qos: .userInitiated)
    private static let port = NWEndpoint.Port(rawValue: 41820)!
    private let listener: NWListener

    init(page: URL, script: URL, runtime: URL, useAnyPort: Bool = false) throws {
        let parameters = NWParameters.tcp
        let port = useAnyPort ? NWEndpoint.Port.any : Self.port
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: Self.queue)
            Self.queue.asyncAfter(deadline: .now() + 30) { [weak connection] in connection?.cancel() }
            Self.receive(connection, page: page, script: script, runtime: runtime)
        }
    }

    func start(onReady: @escaping @Sendable (URL?) -> Void) {
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready:
                guard let port = listener?.port else { onReady(nil); return }
                onReady(URL(string: "http://127.0.0.1:\(port.rawValue)/releases/\(Self.release)/LaTeXRunner.html"))
            case .failed, .waiting:
                onReady(nil)
            default:
                break
            }
        }
        listener.start(queue: Self.queue)
    }

    func stop() { listener.cancel() }

    private static func receive(
        _ connection: NWConnection, page: URL, script: URL, runtime: URL, received: Data = Data()
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { data, _, complete, error in
            guard error == nil, let data else { connection.cancel(); return }
            var request = received
            request.append(data)
            guard request.count <= 8_192 else {
                respond(connection, status: "431 Request Header Fields Too Large")
                return
            }
            if request.range(of: Data([13, 10, 13, 10])) != nil {
                serve(connection, request: String(decoding: request, as: UTF8.self), page: page, script: script, runtime: runtime)
            } else if complete {
                connection.cancel()
            } else {
                receive(connection, page: page, script: script, runtime: runtime, received: request)
            }
        }
    }

    private static func serve(_ connection: NWConnection, request: String, page: URL, script: URL, runtime: URL) {
        let lines = request.components(separatedBy: "\r\n")
        let fields = lines.first?.split(separator: " ") ?? []
        let prefix = "/releases/\(release)/"
        guard fields.count == 3, fields[0] == "GET", fields[1].hasPrefix(prefix) else {
            respond(connection, status: "404 Not Found")
            return
        }
        let target = fields[1].dropFirst(prefix.count).split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = target[0]
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty, segments.allSatisfy({ part in
            !part.isEmpty && part != "." && part != ".." && part.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
            }
        }) else {
            respond(connection, status: "404 Not Found")
            return
        }
        let isPackageRequest = segments.count == 3 && segments[0] == "api" &&
            ["texlive", "ctan-pkg", "fetch"].contains(String(segments[1]))
        let query = target.count == 2 ? String(target[1]) : nil
        if let query {
            guard isPackageRequest, query.range(of: #"^tlYear=20[0-9]{2}$"#, options: .regularExpression) != nil else {
                respond(connection, status: "404 Not Found")
                return
            }
        }

        let url: URL
        switch path {
        case "LaTeXRunner.html": url = page
        case "LaTeXRunner.js": url = script
        default: url = runtime.appending(path: String(path))
        }
        guard query == nil, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            if path.hasPrefix("bundles/") || isPackageRequest {
                let suffix = query.map { "?\($0)" } ?? ""
                respond(connection, status: "307 Temporary Redirect", headers: ["Location: \(packageOrigin)\(prefix)\(path)\(suffix)"])
            } else {
                respond(connection, status: "404 Not Found")
            }
            return
        }

        let mimeType: String
        switch url.pathExtension {
        case "html": mimeType = "text/html; charset=utf-8"
        case "js", "mjs": mimeType = "text/javascript; charset=utf-8"
        case "json": mimeType = "application/json"
        case "wasm": mimeType = "application/wasm"
        default: mimeType = "application/octet-stream"
        }
        var headers = ["Content-Type: \(mimeType)", "Accept-Ranges: bytes"]
        if path == "LaTeXRunner.html" || path == "worker.js" {
            // xzwasm loads its embedded decompression module from a data URL.
            headers.append("Content-Security-Policy: default-src 'none'; script-src 'self' 'wasm-unsafe-eval' blob:; worker-src 'self' blob:; connect-src 'self' \(packageOrigin) blob: data:; base-uri 'none'; form-action 'none'")
        }
        if let header = lines.first(where: { $0.prefix(13).lowercased() == "range: bytes=" }) {
            let bounds = header.dropFirst(13).split(separator: "-", omittingEmptySubsequences: false)
            guard bounds.count == 2, let start = Int(bounds[0]), let end = Int(bounds[1]),
                  start >= 0, end >= start, end < data.count else {
                respond(connection, status: "416 Range Not Satisfiable", headers: ["Content-Range: bytes */\(data.count)"])
                return
            }
            headers.append("Content-Range: bytes \(start)-\(end)/\(data.count)")
            respond(connection, status: "206 Partial Content", headers: headers, body: data.subdata(in: start..<(end + 1)))
        } else {
            respond(connection, status: "200 OK", headers: headers, body: data)
        }
    }

    private static func respond(
        _ connection: NWConnection, status: String, headers: [String] = [], body: Data = Data()
    ) {
        let response = (["HTTP/1.1 \(status)", "Connection: close", "Content-Length: \(body.count)",
                         "Cache-Control: no-store", "X-Content-Type-Options: nosniff"] + headers + ["", ""]).joined(separator: "\r\n")
        connection.send(content: Data(response.utf8), isComplete: body.isEmpty, completion: .contentProcessed { error in
            guard error == nil, !body.isEmpty else { connection.cancel(); return }
            connection.send(content: body, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        })
    }
}
