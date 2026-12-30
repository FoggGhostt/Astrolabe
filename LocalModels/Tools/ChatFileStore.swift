import Darwin
import Foundation

enum ChatFileStore {
    static let directory = URL.documentsDirectory.appending(path: "Файлы", directoryHint: .isDirectory)
    private static let maximumBytes = 1024 * 1024
    private static let writeLock = NSLock()

    static func save(name: String, content: String, append: Bool, in folder: URL = directory) throws -> URL {
        let url = try fileURL(name: name, in: folder)
        guard !content.isEmpty, !content.utf8.contains(0) else { throw FileError.invalidText }
        guard content.utf8.count <= maximumBytes else { throw FileError.tooLarge }

        return try writeLock.withLock {
            try Task.checkCancellation()
            if !append, mkdir(folder.path, 0o700) != 0, errno != EEXIST {
                throw FileError.unavailable
            }
            let parent = try openDirectory(folder)
            defer { close(parent) }
            var coordinationError: NSError?
            var result: Result<Void, Error>?
            NSFileCoordinator().coordinate(writingItemAt: url, options: append ? .forReplacing : [],
                                           error: &coordinationError) { coordinatedURL in
                result = Result {
                    guard coordinatedURL.standardizedFileURL == url.standardizedFileURL else {
                        throw FileError.unavailable
                    }
                    var data = append ? try readText(name, in: parent) : Data()
                    guard data.count + content.utf8.count <= maximumBytes else { throw FileError.tooLarge }
                    data.append(contentsOf: content.utf8)
                    try publish(data, name: name, in: parent, replacing: append)
                }
            }
            guard coordinationError == nil, let result else { throw FileError.unavailable }
            try result.get()
            return url
        }
    }

    static func existingURL(name: String, in folder: URL = directory) throws -> URL {
        let url = try fileURL(name: name, in: folder)
        let parent = try openDirectory(folder)
        defer { close(parent) }
        try openFile(name, in: parent).handle.close()
        return url
    }

    private static func fileURL(name: String, in folder: URL) throws -> URL {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        guard (1...240).contains(name.utf8.count), name.utf8.first != UInt8(ascii: "."),
              name.utf8.last != UInt8(ascii: "."),
              name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              name.rangeOfCharacter(from: forbidden) == nil else { throw FileError.invalidName }
        return folder.appending(path: name, directoryHint: .notDirectory)
    }

    // Resolve both the source and the destination relative to the same open directory.
    private static func openDirectory(_ folder: URL) throws -> Int32 {
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw FileError.unavailable }
        return descriptor
    }

    private static func openFile(_ name: String, in parent: Int32) throws -> (handle: FileHandle, size: Int) {
        let descriptor = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw FileError.unavailable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1 else { throw FileError.unavailable }
        guard info.st_size <= maximumBytes else { throw FileError.tooLarge }
        return (file, Int(info.st_size))
    }

    private static func readText(_ name: String, in parent: Int32) throws -> Data {
        let (file, size) = try openFile(name, in: parent)
        defer { try? file.close() }
        let data = try file.read(upToCount: size + 1) ?? Data()
        guard data.count == size else { throw FileError.unavailable }
        guard !data.contains(0), String(data: data, encoding: .utf8) != nil else {
            throw FileError.invalidText
        }
        return data
    }

    private static func publish(_ data: Data, name: String, in parent: Int32, replacing: Bool) throws {
        let temporary = "." + UUID().uuidString
        let descriptor = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw FileError.unavailable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            try file.close()
            try Task.checkCancellation()
            // The exclusive rename prevents a concurrent creation from being overwritten.
            let flags = replacing ? 0 : UInt32(RENAME_EXCL)
            guard renameatx_np(parent, temporary, parent, name, flags) == 0 else {
                throw errno == EEXIST ? FileError.alreadyExists : FileError.unavailable
            }
        } catch {
            unlinkat(parent, temporary, 0)
            throw error
        }
    }

    private enum FileError: LocalizedError {
        case invalidName, invalidText, tooLarge, unavailable, alreadyExists

        var errorDescription: String? {
            switch self {
            case .invalidName: "Укажите имя файла без пути, скрытых символов и точек по краям. Максимум 240 байт."
            case .invalidText: "Для записи нужен непустой текст в UTF-8 без нулевых символов."
            case .tooLarge: "Размер файла после записи должен быть не больше 1 МБ."
            case .unavailable: "Файл или папка недоступны. Проверьте имя и права доступа."
            case .alreadyExists: "Файл уже существует. Выберите другое имя или добавьте текст в конец файла."
            }
        }
    }
}
