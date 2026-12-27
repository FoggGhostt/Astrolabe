import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

struct ChatAttachment: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case document
        case image
        case video
        case audio
    }

    let id: UUID
    let name: String
    let kind: Kind
    let byteCount: Int64
    let extractedText: String?
    let imageDescription: String?
    let wasTextTruncated: Bool?
    fileprivate let fileExtension: String
    fileprivate let storageFilename: String?

    var fileURL: URL { ChatAttachmentLibrary.fileURL(for: id, fileExtension: fileExtension, storageFilename: storageFilename) }

    var isPythonReadable: Bool {
        switch kind {
        case .document:
            ChatAttachmentLibrary.documentTextFormat(for: fileExtension) != nil || extractedText?.isEmpty == false
        case .image:
            extractedText?.isEmpty == false
        case .video, .audio:
            false
        }
    }
}

actor ChatAttachmentLibrary {
    private static let shared = ChatAttachmentLibrary()
    private static let root = URL.applicationSupportDirectory
        .appending(path: "KonturChatAttachments", directoryHint: .isDirectory)
    private static let maximumTextFileBytes = 64 * 1024
    private static let maximumPDFBytes: Int64 = 64 * 1024 * 1024
    private static let maximumPDFPages = 24
    private static let plainTextExtensions: Set<String> = [
        "bib", "bst", "cfg", "cls", "csv", "def", "json", "jsonl", "log", "ltx",
        "markdown", "md", "sty", "tex", "tsv", "txt", "xml", "yaml", "yml"
    ]

    static func importFile(at url: URL) async throws -> ChatAttachment {
        try await shared.copyFile(at: url)
    }

    static func importPhoto(jpegData: Data, name: String = "Фото.jpg") async throws -> ChatAttachment {
        try await shared.savePhoto(jpegData, name: name)
    }

    static func storeGeneratedPDF(_ data: Data, filename: String) async throws -> ChatAttachment {
        try await shared.saveGeneratedPDF(data, filename: filename)
    }

    static func pythonInput(for attachment: ChatAttachment) async throws -> String? {
        let input = try await shared.readPythonInput(for: attachment)
        try Task.checkCancellation()
        return input
    }

    static func visualDescription(for attachment: ChatAttachment) async throws -> String? {
        try Task.checkCancellation()
        guard attachment.kind == .image else { return nil }
        if let description = attachment.imageDescription, !description.isEmpty { return description }

        // Earlier chats contain the original image but no saved classification.
        let description = try await shared.classifyStoredImage(at: attachment.fileURL)
        try Task.checkCancellation()
        return description
    }

    static func remove(_ attachment: ChatAttachment) async {
        await remove([attachment])
    }

    static func remove(_ attachments: [ChatAttachment]) async {
        await shared.deleteFiles(for: attachments.map(\.id))
    }

    fileprivate static func fileURL(for id: UUID, fileExtension: String, storageFilename: String? = nil) -> URL {
        let safeExtension = Self.safeExtension(fileExtension)
        var filename = safeExtension.isEmpty ? "payload" : "payload.\(safeExtension)"
        if let storageFilename, !storageFilename.hasPrefix("."), storageFilename.utf8.count <= 240,
           storageFilename.rangeOfCharacter(from: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))) == nil,
           Self.safeExtension((storageFilename as NSString).pathExtension) == safeExtension {
            filename = storageFilename
        }
        return directory(for: id).appending(path: filename, directoryHint: .notDirectory)
    }

    private static func directory(for id: UUID) -> URL {
        root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func copyFile(at url: URL) throws -> ChatAttachment {
        guard url.isFileURL else { throw ImportError.unsupportedFile }
        return try save { id in
            try Self.withReadableFile(at: url) { source in
                let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentTypeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw ImportError.unsupportedFile
                }

                let fileExtension = Self.safeExtension(url.pathExtension)
                let filenameType = fileExtension.isEmpty ? nil : UTType(filenameExtension: fileExtension)
                let types = [values.contentType, filenameType].compactMap { $0 }
                let file = StoredFile(
                    name: Self.displayName(url.lastPathComponent, fallback: "Вложение"),
                    kind: types.lazy.compactMap(Self.mediaKind).first ?? .document,
                    types: types,
                    fileExtension: fileExtension.isEmpty ? (values.contentType?.preferredFilenameExtension ?? "") : fileExtension
                )
                try Task.checkCancellation()
                try FileManager.default.copyItem(at: source, to: Self.fileURL(for: id, fileExtension: file.fileExtension))
                return file
            }
        }
    }

    private func savePhoto(_ data: Data, name: String) throws -> ChatAttachment {
        guard data.starts(with: [0xFF, 0xD8, 0xFF]) else { throw ImportError.invalidPhoto }
        return try save { id in
            let file = StoredFile(name: Self.displayName(name, fallback: "Фото.jpg"), kind: .image, types: [.jpeg], fileExtension: "jpg")
            try data.write(to: Self.fileURL(for: id, fileExtension: file.fileExtension), options: .atomic)
            return file
        }
    }

    private func saveGeneratedPDF(_ data: Data, filename: String) throws -> ChatAttachment {
        try Task.checkCancellation()
        guard Int64(data.count) <= Self.maximumPDFBytes, data.starts(with: Data("%PDF-".utf8)),
              let document = PDFDocument(data: data), document.pageCount > 0 else {
            throw ImportError.invalidPDF
        }
        return try save { id in
            let name = Self.displayName(filename, fallback: "Документ.pdf")
            let file = StoredFile(
                name: name,
                kind: .document, types: [.pdf], fileExtension: "pdf", storageFilename: name
            )
            try data.write(to: Self.fileURL(for: id, fileExtension: "pdf", storageFilename: name), options: .atomic)
            return file
        }
    }

    private func save(_ writeFile: (UUID) throws -> StoredFile) throws -> ChatAttachment {
        try Task.checkCancellation()
        let id = UUID()
        let directory = Self.directory(for: id)
        try FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            let file = try writeFile(id)
            try Task.checkCancellation()
            let url = Self.fileURL(for: id, fileExtension: file.fileExtension, storageFilename: file.storageFilename)
            let byteCount = Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            let content = try autoreleasepool { try Self.extractContent(from: url, file: file, byteCount: byteCount) }
            try Task.checkCancellation()
            return ChatAttachment(
                id: id,
                name: file.name,
                kind: file.kind,
                byteCount: byteCount,
                extractedText: content.text?.content,
                imageDescription: content.description,
                wasTextTruncated: content.text?.wasTruncated == true ? true : nil,
                fileExtension: file.fileExtension,
                storageFilename: file.storageFilename
            )
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private func deleteFiles(for ids: [UUID]) {
        for id in ids {
            try? FileManager.default.removeItem(at: Self.directory(for: id))
        }
    }

    private static func withReadableFile<T>(at url: URL, access: (URL) throws -> T) throws -> T {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
            result = Result { try access(readableURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw ImportError.unsupportedFile }
        return try result.get()
    }

    private static func displayName(_ name: String, fallback: String) -> String {
        let singleLine = name.components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return singleLine.isEmpty ? fallback : singleLine
    }

    private static func safeExtension(_ value: String) -> String {
        let extensionBytes = value.utf8
        guard (1...24).contains(extensionBytes.count), extensionBytes.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }) else { return "" }
        return value.lowercased()
    }

    private static func mediaKind(_ type: UTType) -> ChatAttachment.Kind? {
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        return nil
    }

    fileprivate enum DocumentTextFormat {
        case pdf
        case plainText
    }

    fileprivate static func documentTextFormat(
        for fileExtension: String, types: [UTType] = []
    ) -> DocumentTextFormat? {
        let extensionType = fileExtension.isEmpty ? nil : UTType(filenameExtension: fileExtension)
        let knownTypes = types + [extensionType].compactMap { $0 }
        if knownTypes.contains(where: { $0.conforms(to: .pdf) }) {
            return .pdf
        }
        if plainTextExtensions.contains(fileExtension)
            || knownTypes.contains(where: { $0.conforms(to: .text) && !$0.conforms(to: .rtf) }) {
            return .plainText
        }
        return nil
    }

    private func readPythonInput(for attachment: ChatAttachment) throws -> String? {
        try Task.checkCancellation()
        if attachment.kind == .image, attachment.wasTextTruncated != true {
            return attachment.extractedText
        }
        let url = attachment.fileURL
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentTypeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }

        switch attachment.kind {
        case .document:
            let types = [values.contentType].compactMap { $0 }
            switch Self.documentTextFormat(for: attachment.fileExtension, types: types) {
            case .pdf:
                return try Self.readPDF(at: url, preview: false)?.content
            case nil where attachment.extractedText?.isEmpty != false:
                return nil
            case .plainText, nil:
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                return Self.decodeText(data, isPrefix: false)
            }
        case .image:
            guard let image = Self.imageThumbnail(at: url) else { return nil }
            return try Self.recognizeImageText(in: image, preview: false)?.content
        case .video, .audio:
            return nil
        }
    }

    private static func extractContent(
        from url: URL, file: StoredFile, byteCount: Int64
    ) throws -> (text: TextExcerpt?, description: String?) {
        switch file.kind {
        case .image:
            guard let image = imageThumbnail(at: url) else { return (nil, nil) }
            let text = try recognizeImageText(in: image)
            let description = try classifyImage(image)
            return (text, description)
        case .document:
            switch documentTextFormat(for: file.fileExtension, types: file.types) {
            case .pdf:
                guard byteCount <= maximumPDFBytes else { return (nil, nil) }
                return (try readPDF(at: url), nil)
            case .plainText:
                return (readTextFile(at: url, byteCount: byteCount), nil)
            case nil:
                return (nil, nil)
            }
        case .video, .audio:
            return (nil, nil)
        }
    }

    private static func readTextFile(at url: URL, byteCount: Int64) -> TextExcerpt? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maximumTextFileBytes) else { return nil }
        let isPrefix = byteCount > data.count
        guard let source = decodeText(data, isPrefix: isPrefix) else { return nil }
        var excerpt = TextExcerpt(wasTruncated: isPrefix)
        excerpt.append(source)
        return excerpt
    }

    private static func decodeText(_ data: Data, isPrefix: Bool) -> String? {
        let encoding: String.Encoding = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) ? .utf16 : .utf8
        var source = String(data: data, encoding: encoding)
        if source == nil, isPrefix {
            for trailingByteCount in 1...3 {
                source = String(data: data.dropLast(trailingByteCount), encoding: encoding)
                if source != nil { break }
            }
        }
        guard var source, !source.utf8.contains(0) else { return nil }
        if source.first == "\u{FEFF}" { source.removeFirst() }
        return source
    }

    private static func readPDF(at url: URL, preview: Bool = true) throws -> TextExcerpt? {
        guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
        let pageCount = document.pageCount
        let pagesToRead = preview ? min(pageCount, maximumPDFPages) : pageCount
        var excerpt = TextExcerpt(wasTruncated: pagesToRead < pageCount, preview: preview)
        for page in 0..<pagesToRead {
            try Task.checkCancellation()
            if let text = autoreleasepool(invoking: { document.page(at: page)?.string }) {
                excerpt.append(text, separatingWith: "\n\n")
            }
            if excerpt.isFull {
                if page + 1 < pageCount { excerpt.wasTruncated = true }
                break
            }
        }
        return excerpt
    }

    static func imageThumbnail(at url: URL, maxPixelSize: Int = 2_400) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions)
    }

    private func classifyStoredImage(at url: URL) throws -> String? {
        try Task.checkCancellation()
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return try autoreleasepool {
            guard let image = Self.imageThumbnail(at: url) else { return nil }
            return try Self.classifyImage(image)
        }
    }

    private static func classifyImage(_ image: CGImage) throws -> String? {
        try Task.checkCancellation()
        let request = VNClassifyImageRequest()
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            try Task.checkCancellation()
            return nil
        }
        try Task.checkCancellation()
        let identifiers = (request.results ?? [])
            .filter { $0.confidence >= 0.6 }
            .sorted { $0.confidence > $1.confidence }
            .prefix(5)
            .map(\.identifier)
        guard !identifiers.isEmpty else { return nil }
        return "Приблизительные категории изображения по данным Vision: \(identifiers.joined(separator: ", "))."
    }

    private static func recognizeImageText(in image: CGImage, preview: Bool = true) throws -> TextExcerpt? {
        try Task.checkCancellation()

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            return nil
        }

        var excerpt = TextExcerpt(preview: preview)
        let observations = request.results ?? []
        for (index, observation) in observations.enumerated() {
            try Task.checkCancellation()
            if let text = observation.topCandidates(1).first?.string {
                excerpt.append(text, separatingWith: "\n")
            }
            if excerpt.isFull {
                if index + 1 < observations.count { excerpt.wasTruncated = true }
                break
            }
        }
        return excerpt
    }

    private struct StoredFile {
        let name: String
        let kind: ChatAttachment.Kind
        let types: [UTType]
        let fileExtension: String
        var storageFilename: String? = nil
    }

    private struct TextExcerpt {
        private let maximumBytes: Int?
        private var text = ""
        var wasTruncated: Bool

        init(wasTruncated: Bool = false, preview: Bool = true) {
            self.wasTruncated = wasTruncated
            maximumBytes = preview ? 24 * 1024 : nil
        }

        var content: String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        var isFull: Bool { maximumBytes.map { $0 - text.utf8.count < 4 } ?? false }

        mutating func append(_ fragment: String, separatingWith separator: String = "") {
            guard !fragment.isEmpty else { return }
            let delimiter = text.isEmpty ? "" : separator
            guard let maximumBytes else {
                text.append(contentsOf: delimiter)
                text.append(contentsOf: fragment)
                return
            }
            let available = maximumBytes - text.utf8.count - delimiter.utf8.count
            guard available > 0 else {
                wasTruncated = true
                return
            }
            let bytes = fragment.utf8.prefix(available + 1)
            guard bytes.count > available else {
                text += delimiter + fragment
                return
            }

            wasTruncated = true
            var boundary = bytes.index(before: bytes.endIndex)
            while boundary > bytes.startIndex, bytes[boundary] & 0xC0 == 0x80 {
                boundary = bytes.index(before: boundary)
            }
            if boundary > bytes.startIndex {
                text += delimiter + String(decoding: bytes[..<boundary], as: UTF8.self)
            }
        }
    }

    private enum ImportError: LocalizedError {
        case unsupportedFile
        case invalidPhoto
        case invalidPDF

        var errorDescription: String? {
            switch self {
            case .unsupportedFile: "Не удалось открыть выбранный файл."
            case .invalidPhoto: "Не удалось сохранить снимок камеры."
            case .invalidPDF: "LaTeX-движок не вернул читаемый PDF с хотя бы одной страницей."
            }
        }
    }
}
