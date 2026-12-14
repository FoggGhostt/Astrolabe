import Combine
import CryptoKit
import Foundation
import UIKit

struct InstalledModel: Hashable, Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let repositoryID: String
    let filename: String
    let size: Int64
    let installedAt: Date
    let toolSupport: HubToolSupport?

    init(id: String, name: String, repositoryID: String, filename: String, size: Int64,
         installedAt: Date, toolSupport: HubToolSupport? = nil) {
        self.id = id
        self.name = name
        self.repositoryID = repositoryID
        self.filename = filename
        self.size = size
        self.installedAt = installedAt
        self.toolSupport = toolSupport
    }
}

struct ModelDownload: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let filename: String
    let repositoryID: String
    let receivedBytes: Int64
    let totalBytes: Int64?

    var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(receivedBytes) / Double(totalBytes)))
    }
}

@MainActor
final class ModelLibrary: NSObject, ObservableObject, @preconcurrency URLSessionDownloadDelegate {
    static let shared = ModelLibrary()
    private static let catalogDisplayNames = [
        "bartowski/SmolLM2-135M-Instruct-GGUF/SmolLM2-135M-Instruct-Q4_K_M.gguf": "SmolLM2 135M",
        "Qwen/Qwen2.5-0.5B-Instruct-GGUF/qwen2.5-0.5b-instruct-q4_k_m.gguf": "Qwen 2.5 0.5B",
        "bartowski/Llama-3.2-1B-Instruct-GGUF/Llama-3.2-1B-Instruct-Q4_K_M.gguf": "Llama 3.2 1B"
    ]

    @Published private(set) var installed: [InstalledModel] = []
    @Published private(set) var downloads: [String: ModelDownload] = [:]
    @Published var errorMessage: String?

    private static let sessionID = (Bundle.main.bundleIdentifier ?? "app.kontur") + ".model-downloads"
    private var pending: [Int: PendingDownload] = [:]
    private var activeTasks: [String: URLSessionDownloadTask] = [:]
    private var backgroundCompletions: [() -> Void] = []
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        // The delegate must move the temporary download before it returns.
        return URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
    }()

    private override init() {
        super.init()
        do {
            installed = try Self.installedModels()
            pending = try ModelDisk.pendingDownloads()
            for record in pending.values { downloads[record.id] = record.progress() }
        } catch {
            errorMessage = error.localizedDescription
        }
        let restoring = pending
        Task { [weak self, session] in
            let tasks = await session.allTasks
            self?.restore(tasks, pendingAtLaunch: restoring)
        }
    }

    nonisolated static func installedModels() throws -> [InstalledModel] {
        try ModelDisk.installedModels()
    }

    nonisolated static func fileURL(for model: InstalledModel) -> URL {
        ModelDisk.directory(for: model.id).appendingPathComponent("model.gguf")
    }

    func url(for model: InstalledModel) -> URL {
        Self.fileURL(for: model)
    }

    func download(_ file: HubFile, from repository: HubRepository) {
        let id = file.installationID(in: repository)
        guard downloads[id] == nil, !installed.contains(where: { $0.id == id }) else { return }
        do {
            let url = try HuggingFaceClient.downloadURL(for: file, in: repository)
            try ModelDisk.prepare()
            let available = (try? ModelDisk.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage
            if let available {
                let remaining = downloads.values.reduce(available) { capacity, transfer in
                    let reserved = max(0, (transfer.totalBytes ?? 0) - transfer.receivedBytes)
                    return max(0, capacity - reserved)
                }
                guard remaining >= file.size else { throw ModelLibraryError.insufficientSpace(required: file.size) }
            }
            let fallbackName = URL(fileURLWithPath: file.name).deletingPathExtension().lastPathComponent
            let record = PendingDownload(
                id: id,
                name: Self.catalogDisplayNames[id] ?? fallbackName,
                filename: file.name,
                repositoryID: repository.id,
                size: file.size,
                source: url,
                toolSupport: repository.explicitToolSupport
            )
            let task = session.downloadTask(with: url)
            do {
                try ModelDisk.save(record, for: task.taskIdentifier)
            } catch {
                task.cancel()
                throw error
            }
            if let previous = pending.updateValue(record, forKey: task.taskIdentifier) {
                downloads.removeValue(forKey: previous.id)
            }
            activeTasks[id] = task
            downloads[id] = record.progress()
            task.countOfBytesClientExpectsToReceive = file.size
            task.resume()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancelDownload(_ id: String) {
        guard let identifier = pending.first(where: { $0.value.id == id })?.key else { return }
        let task = activeTasks[id]
        pending.removeValue(forKey: identifier)
        downloads.removeValue(forKey: id)
        activeTasks.removeValue(forKey: id)
        task?.cancel()
        do { try ModelDisk.clear(identifier) }
        catch { errorMessage = error.localizedDescription }
        // If getAllTasks is still restoring this task, restore cancels it after seeing that its record was removed.
    }

    func delete(_ model: InstalledModel) {
        do {
            try FileManager.default.removeItem(at: ModelDisk.directory(for: model.id))
            installed.removeAll { $0.id == model.id }
        } catch {
            installed = (try? Self.installedModels()) ?? installed
            errorMessage = error.localizedDescription
        }
    }

    func handleBackgroundEvents(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Self.sessionID else {
            completionHandler()
            return
        }
        backgroundCompletions.append(completionHandler)
        _ = session
    }

    private func restore(_ sessionTasks: [URLSessionTask], pendingAtLaunch: [Int: PendingDownload]) {
        var restored = Set<Int>()
        for task in sessionTasks {
            guard let task = task as? URLSessionDownloadTask, let record = record(for: task) else {
                task.cancel()
                continue
            }
            restored.insert(task.taskIdentifier)
            activeTasks[record.id] = task
            downloads[record.id] = record.progress(received: task.countOfBytesReceived)
            if task.state == .suspended { task.resume() }
        }
        for (identifier, record) in pendingAtLaunch
            where !restored.contains(identifier) && pending[identifier]?.id == record.id {
            finish(identifier)
        }
    }

    private func record(for task: URLSessionTask) -> PendingDownload? {
        guard let record = pending[task.taskIdentifier] else { return nil }
        if let source = task.originalRequest?.url, source != record.source { return nil }
        return record
    }

    private func finish(_ taskIdentifier: Int) {
        guard let record = pending.removeValue(forKey: taskIdentifier) else { return }
        do { try ModelDisk.clear(taskIdentifier) }
        catch { errorMessage = error.localizedDescription }
        activeTasks.removeValue(forKey: record.id)
        downloads.removeValue(forKey: record.id)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let record = record(for: downloadTask) else { return }
        let progress = record.progress(received: totalBytesWritten, expected: totalBytesExpectedToWrite)
        if downloads[record.id] != progress { downloads[record.id] = progress }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let record = record(for: downloadTask) else { return }
        defer { finish(downloadTask.taskIdentifier) }
        guard !installed.contains(where: { $0.id == record.id }) else { return }
        do {
            try HuggingFaceClient.validated(downloadTask.response)
            let model = try ModelDisk.install(record, from: location)
            installed.insert(model, at: 0)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard record(for: task) != nil else { return }
        finish(task.taskIdentifier)
        if let error, (error as? URLError)?.code != .cancelled {
            errorMessage = error.localizedDescription
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let completions = backgroundCompletions
        backgroundCompletions.removeAll()
        for completion in completions { completion() }
    }
}

final class ModelDownloadAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        _ = ModelLibrary.shared
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        ModelLibrary.shared.handleBackgroundEvents(identifier: identifier, completionHandler: completionHandler)
    }
}

private struct PendingDownload: Codable, Sendable {
    let id: String
    let name: String
    let filename: String
    let repositoryID: String
    let size: Int64
    let source: URL
    let toolSupport: HubToolSupport?

    func progress(received: Int64 = 0, expected: Int64 = 0) -> ModelDownload {
        let total = expected > 0 ? expected : size
        return ModelDownload(
            id: id, name: name, filename: filename, repositoryID: repositoryID,
            receivedBytes: max(0, received), totalBytes: total > 0 ? total : nil
        )
    }
}

private enum ModelDisk {
    static let root = URL.applicationSupportDirectory.appendingPathComponent("KonturModelLibrary", isDirectory: true)
    private static let models = root.appendingPathComponent("Models", isDirectory: true)
    private static let transfers = root.appendingPathComponent("Transfers", isDirectory: true)
    private static var manager: FileManager { .default }

    static func directory(for id: String) -> URL {
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return models.appendingPathComponent(key, isDirectory: true)
    }

    static func prepare() throws {
        try manager.createDirectory(at: models, withIntermediateDirectories: true)
        try manager.createDirectory(at: transfers, withIntermediateDirectories: true)
        var root = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        // An installation interrupted between writing metadata and publishing can leave hidden staging files.
        for entry in try manager.contentsOfDirectory(at: models, includingPropertiesForKeys: nil)
            where entry.lastPathComponent.hasPrefix(".installing-") {
            try? manager.removeItem(at: entry)
        }
    }

    static func installedModels() throws -> [InstalledModel] {
        guard manager.fileExists(atPath: models.path) else { return [] }
        return try manager.contentsOfDirectory(at: models, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .compactMap { folder -> InstalledModel? in
                guard manager.fileExists(atPath: folder.appendingPathComponent("model.gguf").path),
                      let metadata = try? Data(contentsOf: metadataURL(in: folder)),
                      let model = try? JSONDecoder().decode(InstalledModel.self, from: metadata),
                      directory(for: model.id).lastPathComponent == folder.lastPathComponent else { return nil }
                return model
            }
            .sorted { $0.installedAt > $1.installedAt }
    }

    static func pendingDownloads() throws -> [Int: PendingDownload] {
        guard manager.fileExists(atPath: transfers.path) else { return [:] }
        let records = try manager.contentsOfDirectory(at: transfers, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        var result: [Int: PendingDownload] = [:]
        for record in records where record.pathExtension == "json" {
            if let id = Int(record.deletingPathExtension().lastPathComponent),
               let data = try? Data(contentsOf: record),
               let pending = try? JSONDecoder().decode(PendingDownload.self, from: data) {
                result[id] = pending
            }
        }
        return result
    }

    static func save(_ record: PendingDownload, for id: Int) throws {
        try JSONEncoder().encode(record).write(to: transferURL(for: id), options: [.atomic])
    }

    static func clear(_ id: Int) throws {
        let url = transferURL(for: id)
        if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
    }

    static func install(_ download: PendingDownload, from location: URL) throws -> InstalledModel {
        let file = try FileHandle(forReadingFrom: location)
        defer { try? file.close() }
        guard try file.read(upToCount: 4) == Data("GGUF".utf8) else { throw ModelLibraryError.invalidModel }
        let size = Int64(try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard size > 4, download.size <= 0 || download.size == size else { throw ModelLibraryError.incompleteDownload }

        let model = InstalledModel(
            id: download.id, name: download.name, repositoryID: download.repositoryID,
            filename: download.filename, size: size, installedAt: Date(), toolSupport: download.toolSupport
        )
        let staging = models.appendingPathComponent(".installing-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        try manager.moveItem(at: location, to: staging.appendingPathComponent("model.gguf"))
        try JSONEncoder().encode(model).write(to: metadataURL(in: staging), options: [.atomic])
        try manager.moveItem(at: staging, to: directory(for: model.id))
        return model
    }

    private static func metadataURL(in folder: URL) -> URL { folder.appendingPathComponent("metadata.json") }

    private static func transferURL(for id: Int) -> URL { transfers.appendingPathComponent("\(id).json") }
}
