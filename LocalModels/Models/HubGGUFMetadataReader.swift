import Foundation

actor HubGGUFMetadataReader {
    static let shared = HubGGUFMetadataReader()

    private struct Key: Hashable {
        let repository: String
        let revision: String?
        let file: HubFile
    }

    private struct Entry {
        let metadata: ModelMemoryMetadata?
        let expiresAt: Date
    }

    private struct Request {
        let id: UUID
        let task: Task<ModelMemoryMetadata?, Error>
        var waiters: Set<UUID>
    }

    private var cache: [Key: Entry] = [:]
    private var inFlight: [Key: Request] = [:]
    private var retryAt = Date.distantPast

    func metadata(for file: HubFile, in repository: HubRepository) async -> ModelMemoryMetadata? {
        let key = Key(repository: repository.id, revision: repository.revision, file: file)
        let waiter = UUID()
        let request: Request

        while true {
            guard !Task.isCancelled else { return nil }
            let now = Date()
            if let entry = cache[key], entry.expiresAt > now { return entry.metadata }
            if var current = inFlight[key], !current.waiters.isEmpty {
                current.waiters.insert(waiter)
                inFlight[key] = current
                request = current
                break
            }
            if retryAt > now { return nil }
            if inFlight[key] == nil, inFlight.count < 2 {
                let task = Task { try await Self.readMetadata(for: file, in: repository) }
                request = Request(id: UUID(), task: task, waiters: [waiter])
                inFlight[key] = request
                break
            }
            // Avoid starting more network transfers when visible rows are changing quickly.
            do { try await Task.sleep(for: .milliseconds(120)) }
            catch { return nil }
        }

        return await withTaskCancellationHandler {
            let result = await request.task.result
            finish(key, requestID: request.id, result: result)
            return Task.isCancelled ? nil : (try? result.get())
        } onCancel: {
            Task { await self.cancel(key, requestID: request.id, waiter: waiter) }
        }
    }

    private func cancel(_ key: Key, requestID: UUID, waiter: UUID) {
        guard var request = inFlight[key], request.id == requestID else { return }
        request.waiters.remove(waiter)
        inFlight[key] = request
        if request.waiters.isEmpty { request.task.cancel() }
    }

    private func finish(_ key: Key, requestID: UUID, result: Result<ModelMemoryMetadata?, Error>) {
        guard let request = inFlight[key], request.id == requestID else { return }
        inFlight.removeValue(forKey: key)
        if case .failure(ModelLibraryError.rateLimited(let until)) = result {
            retryAt = max(retryAt, until)
        }
        guard !request.waiters.isEmpty else { return }
        if cache.count >= 192, let oldest = cache.min(by: { $0.value.expiresAt < $1.value.expiresAt }) {
            cache.removeValue(forKey: oldest.key)
        }
        let metadata = try? result.get()
        // A failed request can be retried after a brief delay. Successful reads are revision-specific.
        cache[key] = Entry(metadata: metadata, expiresAt: Date().addingTimeInterval(metadata == nil ? 30 : 600))
    }

    private static func readMetadata(for file: HubFile, in repository: HubRepository) async throws -> ModelMemoryMetadata? {
        guard file.size > 0 else { throw ModelLibraryError.invalidModel }
        let url = try HuggingFaceClient.downloadURL(for: file, in: repository)
        let limit = Int(min(file.size, Int64(GGUFMemoryReader.maximumHeaderBytes)))
        var header = Data()
        var end = min(limit, 64 * 1_024)

        while header.count < limit {
            try Task.checkCancellation()
            let transfer = HubHeaderRange(start: header.count, count: end - header.count, fileSize: file.size)
            let segment = try await transfer.load(url)
            header.append(segment)
            try Task.checkCancellation()
            guard header.starts(with: [0x47, 0x47, 0x55, 0x46]) else { throw ModelLibraryError.invalidModel }
            let result = GGUFMemoryReader.headerMetadata(in: header)
            if result.isComplete || header.count == limit { return result.metadata }
            // Continue with the next part of the header; the earlier bytes are already available.
            end = min(limit, end * 4)
        }
        return nil
    }
}

// Inspect the headers before allowing the body and independently cap incoming bytes.
// If a server ignores Range, cancel at the response instead of buffering a model file.
private final class HubHeaderRange: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let start: Int
    private let count: Int
    private let fileSize: Int64
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false
    private var continuation: CheckedContinuation<Data, Error>?

    // The delegate callbacks use a serial queue.
    private var received = Data()
    private var responseError: Error?

    init(start: Int, count: Int, fileSize: Int64) {
        self.start = start
        self.count = count
        self.fileSize = fileSize
    }

    private var range: String { "bytes=\(start)-\(start + count - 1)" }

    func load(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue(range, forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    guard !cancelled else { continuation.resume(throwing: CancellationError()); return }
                    self.continuation = continuation
                    let configuration = URLSessionConfiguration.ephemeral
                    configuration.urlCache = nil
                    configuration.timeoutIntervalForResource = 60
                    let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
                    let task = session.dataTask(with: request)
                    self.task = task
                    task.resume()
                }
            }
        } onCancel: {
            self.lock.withLock {
                self.cancelled = true
                self.task?.cancel()
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard request.url?.scheme == "https" else { completionHandler(nil); return }
        var request = request
        request.setValue(range, forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            responseError = ModelLibraryError.invalidResponse
            completionHandler(.cancel)
            return
        }
        if http.statusCode == 429 {
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            let reset = http.value(forHTTPHeaderField: "RateLimit")?.split(separator: ";")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { $0.hasPrefix("t=") }
                .flatMap { TimeInterval($0.dropFirst(2)) }
            let interval = min(3_600, max(1, retryAfter ?? reset ?? 60))
            responseError = ModelLibraryError.rateLimited(until: Date().addingTimeInterval(interval))
            completionHandler(.cancel)
            return
        }
        let expectedRange = "bytes \(start)-\(start + count - 1)/\(fileSize)"
        guard http.statusCode == 206,
              http.value(forHTTPHeaderField: "Content-Range")?.lowercased() == expectedRange,
              http.expectedContentLength == -1 || http.expectedContentLength == Int64(count),
              http.value(forHTTPHeaderField: "Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true else {
            responseError = ModelLibraryError.invalidResponse
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= count - received.count else {
            responseError = ModelLibraryError.invalidResponse
            dataTask.cancel()
            return
        }
        received.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let continuation = lock.withLock {
            let continuation = self.continuation
            self.continuation = nil
            self.task = nil
            return continuation
        }
        session.finishTasksAndInvalidate()
        if let error = responseError ?? error {
            continuation?.resume(throwing: error)
        } else if received.count == count {
            continuation?.resume(returning: received)
        } else {
            continuation?.resume(throwing: ModelLibraryError.incompleteDownload)
        }
    }
}
