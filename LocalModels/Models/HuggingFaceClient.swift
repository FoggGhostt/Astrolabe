import Foundation

enum HubToolSupport: String, Codable, Hashable, Sendable {
    case declared
    case unsupported
    case unknown
}

struct HubRepository: Decodable, Hashable, Identifiable, Sendable {
    let id: String
    let likes: Int
    let downloads: Int
    let revision: String?
    let gguf: HubGGUFMetadata?
    let pipeline: String?
    private let hasToolCallingTag: Bool

    var author: String { id.split(separator: "/").first.map(String.init) ?? id }
    var name: String { id.split(separator: "/").last.map(String.init) ?? id }

    private enum CodingKeys: String, CodingKey {
        case id, likes, downloads, gguf, tags
        case revision = "sha"
        case pipeline = "pipeline_tag"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        likes = try values.decodeIfPresent(Int.self, forKey: .likes) ?? 0
        downloads = try values.decodeIfPresent(Int.self, forKey: .downloads) ?? 0
        revision = try values.decodeIfPresent(String.self, forKey: .revision)
        gguf = try? values.decode(HubGGUFMetadata.self, forKey: .gguf)
        pipeline = try values.decodeIfPresent(String.self, forKey: .pipeline)
        let tags = (try? values.decode([String].self, forKey: .tags)) ?? []
        hasToolCallingTag = tags.contains(where: HubToolMetadata.isToolCallingTag)
    }

    var toolSupport: HubToolSupport {
        explicitToolSupport ?? (gguf?.hasToolCallingTemplate == true ? .declared : .unknown)
    }

    // The catalog's representative GGUF template can differ from the selected file.
    var explicitToolSupport: HubToolSupport? {
        if supportsTextGeneration == false { return .unsupported }
        return hasToolCallingTag ? .declared : nil
    }

    var supportsTextGeneration: Bool? {
        guard let pipeline else { return nil }
        let nonGenerativePipelines: Set<String> = [
            "text-to-speech", "text-to-audio", "audio-to-audio", "audio-classification",
            "automatic-speech-recognition", "voice-activity-detection", "feature-extraction",
            "sentence-similarity", "text-classification", "token-classification"
        ]
        return nonGenerativePipelines.contains(pipeline) ? false : nil
    }
}

struct HubGGUFMetadata: Decodable, Hashable, Sendable {
    let architecture: String?
    let parameterCount: Int64?
    let contextLength: Int?
    fileprivate let hasToolCallingTemplate: Bool

    private enum CodingKeys: String, CodingKey {
        case architecture
        case parameterCount = "total"
        case contextLength = "context_length"
        case chatTemplate = "chat_template"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let architecture = try? values.decode(String.self, forKey: .architecture)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parameters = (try? values.decode(Int64.self, forKey: .parameterCount)) ?? 0
        let context = (try? values.decode(Int.self, forKey: .contextLength)) ?? 0
        self.architecture = architecture?.isEmpty == false ? architecture : nil
        parameterCount = parameters > 0 ? parameters : nil
        contextLength = context > 0 ? context : nil
        let template = try? values.decode(String.self, forKey: .chatTemplate)
        hasToolCallingTemplate = template.map(HubToolMetadata.hasToolCallingTemplate) ?? false
    }
}

enum HubToolMetadata {
    static let maximumTemplateBytes = 65_536
    private static let explicitTags: Set<String> = ["tool-calling", "tool-use", "function-calling"]
    private static let tagPadding = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-+"))

    static func isToolCallingTag(_ tag: String) -> Bool {
        let normalized = tag.lowercased().split { $0.isWhitespace || $0 == "-" || $0 == "_" }.joined(separator: "-")
        return explicitTags.contains(normalized)
    }

    static func hasToolCallingTemplate(_ source: String) -> Bool {
        guard source.utf8.count <= maximumTemplateBytes, source.contains("tools"), source.contains("tool_calls") else { return false }
        var readsTools = false
        var rendersCalls = false
        var handlesToolResponses = false
        var insideRawBlock = false
        var remaining = source[...]

        // Inspect Jinja tags as text. Comments, raw blocks and ordinary prose do not count as evidence.
        while let brace = remaining.firstIndex(of: "{") {
            let afterBrace = remaining[remaining.index(after: brace)...]
            guard let marker = afterBrace.first else { break }
            remaining = afterBrace.dropFirst()
            let closer: String
            switch marker {
            case "#": closer = "#}"
            case "%": closer = "%}"
            case "{": closer = "}}"
            default: continue
            }
            if insideRawBlock, marker != "%" { continue }
            guard let end = remaining.range(of: closer) else { break }
            let code = remaining[..<end.lowerBound].trimmingCharacters(in: tagPadding)
            remaining = remaining[end.upperBound...]
            if marker == "#" { continue }
            if marker == "%", code == "raw" { insideRawBlock = true }
            if marker == "%", code == "endraw" { insideRawBlock = false }
            if insideRawBlock { continue }

            if marker == "{" {
                readsTools = readsTools || code.range(of: #"^tools\s*(?:$|\|\s*tojson\b)"#, options: .regularExpression) != nil
            } else {
                readsTools = readsTools || code.range(of: #"^for\s+\w+\s+in\s+tools\b"#, options: .regularExpression) != nil
                rendersCalls = rendersCalls || code.range(
                    of: #"^(?:for\s+\w+\s+in\s+|set\s+\w+\s*=\s*)[^\r\n]*(?:\.tool_calls\b|\[\s*['"]tool_calls['"]\s*\]|\.get\(\s*['"]tool_calls['"])"#,
                    options: .regularExpression
                ) != nil
                handlesToolResponses = handlesToolResponses || code.range(
                    of: #"^(?:if|elif)\s+[^\r\n]*\brole\b(?:['"]\s*\])?\s*==\s*['"]tool['"]"#,
                    options: .regularExpression
                ) != nil || code.range(
                    of: #"^for\s+\w+\s+in\s+[^\r\n]*(?:\.tool_responses\b|\[\s*['"]tool_responses['"]\s*\]|\.get\(\s*['"]tool_responses['"])"#,
                    options: .regularExpression
                ) != nil
            }
            if readsTools && rendersCalls && handlesToolResponses { return true }
        }
        return false
    }
}

struct PhotoModule: Hashable, Identifiable, Codable, Sendable {
    let name: String
    let size: Int64
    let format: String
    let revision: String
    let sha256: String

    var id: String { name }
}

struct HubFile: Hashable, Identifiable, Sendable {
    let name: String
    let size: Int64
    let sha256: String?
    var photoModules: [PhotoModule] = []

    init(name: String, size: Int64, sha256: String? = nil) {
        self.name = name
        self.size = size
        self.sha256 = sha256
    }

    var id: String { name }

    func installationID(in repository: HubRepository) -> String {
        "\(repository.id)/\(name)"
    }

    fileprivate var isStandaloneGGUF: Bool {
        let path = name.lowercased().split(separator: "/")
        guard let filename = path.last, filename.hasSuffix(".gguf"), !filename.contains("mmproj"),
              filename.range(of: #"-\d+-of-\d+\.gguf$"#, options: .regularExpression) == nil else { return false }

        let separators: (Character) -> Bool = { $0 == "-" || $0 == "_" || $0 == "." }
        let tokens = filename.split(whereSeparator: separators)
        let auxiliaryNames: Set<Substring> = ["mtp", "draft", "drafts", "dflash", "dspark", "eagle",
                                               "imatrix", "importance", "tokenizer", "vocab"]
        if let first = tokens.first, auxiliaryNames.contains(first) { return false }
        if tokens.contains("lora"), !tokens.contains("merged") { return false }

        let auxiliaryFolders: Set<Substring> = ["mtp", "draft", "drafts", "dflash", "dspark", "eagle",
                                                 "lora", "loras", "adapter", "adapters", "tokenizer", "vocab"]
        return !path.dropLast().contains { auxiliaryFolders.contains($0) }
    }
}

struct HuggingFaceClient: Sendable {
    private static let host = "huggingface.co"
    private static let listings = HubFileListings()
    private struct TreeEntry: Decodable {
        struct LFS: Decodable {
            let size: Int64
            let oid: String?
        }
        let type: String
        let path: String
        let size: Int64?
        let lfs: LFS?

        var file: HubFile? {
            guard type == "file", let size = lfs?.size ?? size, size > 0 else { return nil }
            return HubFile(name: path, size: size, sha256: lfs?.oid)
        }
    }

    func search(_ query: String) async throws -> [HubRepository] {
        var parameters = [
            URLQueryItem(name: "filter", value: "gguf"),
            URLQueryItem(name: "sort", value: "downloads"),
            URLQueryItem(name: "direction", value: "-1"),
            URLQueryItem(name: "limit", value: "40"),
            URLQueryItem(name: "expand", value: "likes"),
            URLQueryItem(name: "expand", value: "downloads"),
            URLQueryItem(name: "expand", value: "sha"),
            URLQueryItem(name: "expand", value: "gguf"),
            URLQueryItem(name: "expand", value: "tags"),
            URLQueryItem(name: "expand", value: "pipeline_tag")
        ]
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty { parameters.append(URLQueryItem(name: "search", value: query)) }
        let url = try Self.url(path: ["api", "models"], query: parameters)
        let (data, _) = try await request(url)
        return try JSONDecoder().decode([HubRepository].self, from: data)
    }

    func files(in repository: HubRepository) async throws -> [HubFile] {
        try await files(repositoryID: repository.id, revision: repository.revision ?? "main")
    }

    private func files(repositoryID: String, revision: String) async throws -> [HubFile] {
        let files = try await Self.listings.files(id: repositoryID, revision: revision) {
            let entries = try await tree(repositoryID: repositoryID, revision: revision)
            return Self.modelFiles(entries, revision: revision)
        }
        try Task.checkCancellation()
        return files
    }

    func photoModules(for model: InstalledModel) async throws -> [PhotoModule] {
        let repository = try Self.pathParts(model.repositoryID)
        guard repository.count == 2, HubFile(name: model.filename, size: model.size).isStandaloneGGUF else {
            throw ModelLibraryError.invalidModel
        }
        let revision: String
        if let installedRevision = model.revision, installedRevision != "main" {
            revision = installedRevision
        } else {
            let url = try Self.url(path: ["api", "models"] + repository, query: [URLQueryItem(name: "expand", value: "sha")])
            let (data, _) = try await request(url)
            struct Revision: Decodable { let sha: String }
            revision = try JSONDecoder().decode(Revision.self, from: data).sha
        }
        let files = try await files(repositoryID: model.repositoryID, revision: revision)
        guard let source = files.first(where: { $0.name == model.filename }), source.size == model.size else {
            throw ModelLibraryError.projectorUnavailable
        }
        guard !source.photoModules.isEmpty else { return [] }
        // Older installations lack the commit ID. A matching filename and size alone do not identify their weights.
        if model.revision == nil || model.revision == "main" {
            guard let hash = source.sha256 else { throw ModelLibraryError.projectorUnavailable }
            try await ModelLibrary.verifyHash(at: ModelLibrary.fileURL(for: model), expected: hash)
        }

        return source.photoModules
    }

    static func photoURL(for module: PhotoModule, model: InstalledModel) throws -> URL {
        guard model.photoModules?.contains(module) == true, module.revision != "main",
              model.revision == nil || model.revision == "main" || model.revision == module.revision else {
            throw ModelLibraryError.projectorUnavailable
        }
        let path = try pathParts(model.repositoryID) + ["resolve", module.revision] + pathParts(module.name)
        return try url(path: path, query: [URLQueryItem(name: "download", value: "true")])
    }

    private static func modelFiles(_ entries: [TreeEntry], revision: String) -> [HubFile] {
        let files = entries.compactMap(\.file).filter(\.isStandaloneGGUF)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard revision != "main" else { return files }
        let folders = Dictionary(grouping: files) { ($0.name as NSString).deletingLastPathComponent }
        let companions = Dictionary(grouping: entries.filter { entry in
            entry.path.lowercased().hasSuffix(".gguf") && (entry.path as NSString).lastPathComponent.lowercased().hasPrefix("mmproj")
        }) { ($0.path as NSString).deletingLastPathComponent }
        return files.map { file in
            let folder = (file.name as NSString).deletingLastPathComponent
            guard let candidates = companions[folder] else { return file }
            let stem = modelStem(file.name)
            let singleModel = Set((folders[folder] ?? []).map { modelStem($0.name) }).count == 1
            let order = stem.lowercased().hasPrefix("gemma") ? ["BF16", "Q8_0", "F16", "GGUF"] : ["Q8_0", "F16", "BF16", "GGUF"]
            var result = file
            result.photoModules = order.compactMap { format in
                let suffix = format == "GGUF" ? "" : "-\(format)"
                let named = "mmproj-\(stem)\(suffix).gguf"
                let generic = "mmproj\(suffix).gguf"
                let matches = candidates.filter { entry in
                    let name = (entry.path as NSString).lastPathComponent
                    return name.caseInsensitiveCompare(named) == .orderedSame
                        || (singleModel && name.caseInsensitiveCompare(generic) == .orderedSame)
                }
                guard matches.count == 1, let entry = matches.first, let file = entry.file,
                      let hash = entry.lfs?.oid, hash.count == 64, hash.allSatisfy(\.isHexDigit),
                      (try? pathParts(entry.path)) != nil else { return nil }
                return PhotoModule(name: file.name, size: file.size, format: format, revision: revision, sha256: hash)
            }
            return result
        }
    }

    private static func modelStem(_ name: String) -> String {
        let filename = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        return filename.replacingOccurrences(
            of: #"(?i)[-_.](?:[iu]?q\d[\w]*|bf16|f16|f32)$"#, with: "", options: .regularExpression
        )
    }

    private func tree(repositoryID: String, revision: String) async throws -> [TreeEntry] {
        let path = ["api", "models"] + (try Self.pathParts(repositoryID)) + ["tree", revision]
        var nextPage: URL? = try Self.url(path: path, query: [URLQueryItem(name: "recursive", value: "true")])
        var seen = Set<URL>()
        var entries: [TreeEntry] = []

        while let url = nextPage, seen.insert(url).inserted {
            try Task.checkCancellation()
            let (data, response) = try await request(url)
            entries.append(contentsOf: try JSONDecoder().decode([TreeEntry].self, from: data))
            nextPage = Self.nextPage(in: response)
        }
        return entries
    }

    static func downloadURL(for file: HubFile, in repository: HubRepository) throws -> URL {
        guard file.isStandaloneGGUF else { throw ModelLibraryError.invalidModel }
        let path = try pathParts(repository.id) + ["resolve", repository.revision ?? "main"] + pathParts(file.name)
        return try url(path: path, query: [URLQueryItem(name: "download", value: "true")])
    }

    static func repositoryURL(for repositoryID: String) -> URL? {
        try? url(path: pathParts(repositoryID), query: nil)
    }

    private func request(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 429 {
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            let reset = http.value(forHTTPHeaderField: "RateLimit")?.split(separator: ";")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { $0.hasPrefix("t=") }
                .flatMap { TimeInterval($0.dropFirst(2)) }
            let interval = min(3_600, max(1, retryAfter ?? reset ?? 60))
            throw ModelLibraryError.rateLimited(until: Date().addingTimeInterval(interval))
        }
        let http = try Self.validated(response)
        return (data, http)
    }

    @discardableResult
    static func validated(_ response: URLResponse?) throws -> HTTPURLResponse {
        guard let response = response as? HTTPURLResponse else { throw ModelLibraryError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else {
            throw ModelLibraryError.http(response.statusCode)
        }
        return response
    }

    private static func pathParts(_ value: String) throws -> [String] {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy(isPathComponent) else { throw ModelLibraryError.invalidResponse }
        return parts
    }

    private static func isPathComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && value.rangeOfCharacter(from: .controlCharacters) == nil
            && !value.contains("/") && !value.contains("\\")
    }

    private static func url(path: [String], query: [URLQueryItem]?) throws -> URL {
        guard path.allSatisfy(isPathComponent), let root = URL(string: "https://\(host)") else {
            throw ModelLibraryError.invalidResponse
        }
        let url = path.reduce(root) { $0.appendingPathComponent($1, isDirectory: false) }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.queryItems = query
        guard let url = components?.url else { throw ModelLibraryError.invalidResponse }
        return url
    }

    private static func nextPage(in response: HTTPURLResponse) -> URL? {
        let entries = response.value(forHTTPHeaderField: "Link")?.split(separator: ",") ?? []
        for entry in entries where entry.contains("rel=\"next\"") || entry.contains("rel=next") {
            guard let start = entry.firstIndex(of: "<"), let end = entry.firstIndex(of: ">"), start < end,
                  let url = URL(string: String(entry[entry.index(after: start)..<end]), relativeTo: response.url)?.absoluteURL,
                  url.scheme == "https", url.host == host, url.port == nil,
                  url.path.hasPrefix("/api/models/") else { continue }
            return url
        }
        return nil
    }
}

private actor HubFileListings {
    private struct Key: Hashable {
        let id: String
        let revision: String?
    }

    private struct Entry {
        let files: [HubFile]
        let expiresAt: Date
    }

    private var cache: [Key: Entry] = [:]
    private var inFlight: [Key: Task<[HubFile], Error>] = [:]
    private var retryAt = Date.distantPast

    func files(
        id: String, revision: String,
        load: @escaping @Sendable () async throws -> [HubFile]
    ) async throws -> [HubFile] {
        let key = Key(id: id, revision: revision)
        while true {
            try Task.checkCancellation()
            let now = Date()
            if let entry = cache[key], entry.expiresAt > now { return entry.files }
            if let task = inFlight[key] { return try await task.value }
            if retryAt > now { throw ModelLibraryError.rateLimited(until: retryAt) }
            if inFlight.count < 3 { break }
            // Rows that scroll away cancel their wait before starting a request.
            try await Task.sleep(for: .milliseconds(120))
        }

        let task = Task(operation: load)
        inFlight[key] = task
        defer { inFlight.removeValue(forKey: key) }
        do {
            let files = try await task.value
            if cache.count >= 80, let oldest = cache.min(by: { $0.value.expiresAt < $1.value.expiresAt }) {
                cache.removeValue(forKey: oldest.key)
            }
            cache[key] = Entry(files: files, expiresAt: Date().addingTimeInterval(600))
            return files
        } catch ModelLibraryError.rateLimited(let until) {
            retryAt = max(retryAt, until)
            throw ModelLibraryError.rateLimited(until: until)
        }
    }
}

// Model and network failures share messages across the catalog, downloads, and Shortcuts.
enum ModelLibraryError: LocalizedError {
    case invalidResponse
    case http(Int)
    case rateLimited(until: Date)
    case invalidModel
    case incompleteDownload
    case projectorUnavailable
    case checksumMismatch
    case insufficientSpace(required: Int64)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "Не удалось прочитать ответ Hugging Face."
        case .http(401), .http(403):
            "Hugging Face ограничил доступ. Выберите публичную модель без входа."
        case .http(404):
            "Модель или файл больше не доступны на Hugging Face."
        case .http(429), .rateLimited:
            "Hugging Face ограничил число запросов. Повторите попытку чуть позже."
        case .http(let code):
            "Hugging Face вернул ошибку HTTP \(code)."
        case .invalidModel:
            "Файл не является отдельной моделью GGUF."
        case .incompleteDownload:
            "Размер полученного файла отличается от размера на Hugging Face. Повторите загрузку."
        case .projectorUnavailable:
            "На Hugging Face не удалось найти подходящий файл для обработки изображений этой моделью."
        case .checksumMismatch:
            "Контрольная сумма файла отличается от указанной на Hugging Face."
        case .insufficientSpace(let required):
            "Для загрузки нужно свободное место: \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file))."
        }
    }
}
