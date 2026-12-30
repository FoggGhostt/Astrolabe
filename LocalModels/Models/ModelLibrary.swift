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
    let revision: String?
    let installedAt: Date
    let toolSupport: HubToolSupport?
    var photoModules: [PhotoModule]?
    var photoModule: PhotoModule?
    fileprivate var photoDisabled: Bool?

    var photosEnabled: Bool { photoModule != nil && photoDisabled != true }
    var projectorURL: URL? {
        guard photosEnabled else { return nil }
        let url = ModelDisk.projectorURL(for: id)
        return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
    }

    init(id: String, name: String, repositoryID: String, filename: String, size: Int64,
         revision: String? = nil, installedAt: Date, toolSupport: HubToolSupport? = nil) {
        self.id = id
        self.name = name
        self.repositoryID = repositoryID
        self.filename = filename
        self.size = size
        self.revision = revision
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
    @Published private(set) var photoDownloads: [String: ModelDownload] = [:]
    @Published private(set) var photoErrors: [String: String] = [:]
    @Published private(set) var photoChecks: Set<String> = []
    private var photoRetries: [String: PhotoModule] = [:]
    private var verifications: [Int: Task<Void, Never>] = [:]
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
            for record in pending.values {
                publish(record, progress: record.progress())
                if let module = record.photoModule { photoRetries[record.id] = module }
            }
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

    nonisolated static func verifyHash(at url: URL, expected: String) async throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            // FileHandle can retain autoreleased buffers until the entire task ends.
            // Drain each chunk before reading the next one, even for multi-GB models.
            let hasData = try autoreleasepool {
                guard let data = try file.read(upToCount: 1 << 20), !data.isEmpty else { return false }
                hash.update(data: data)
                return true
            }
            if !hasData { break }
        }
        let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expected.lowercased() else { throw ModelLibraryError.checksumMismatch }
    }

    func url(for model: InstalledModel) -> URL {
        Self.fileURL(for: model)
    }

    func loadPhotoModules(for model: InstalledModel) async {
        guard model.photoModules == nil, installed.contains(model), photoChecks.insert(model.id).inserted else { return }
        defer { photoChecks.remove(model.id) }
        photoErrors[model.id] = nil
        do {
            let modules = try await HuggingFaceClient().photoModules(for: model)
            try Task.checkCancellation()
            guard let index = installed.firstIndex(of: model) else { return }
            var updated = model
            updated.photoModules = modules
            try ModelDisk.save(updated)
            installed[index] = updated
        } catch {
            if !Task.isCancelled, installed.contains(model) { photoErrors[model.id] = error.localizedDescription }
        }
    }

    func downloadPhotoModule(_ module: PhotoModule, for model: InstalledModel) {
        guard installed.contains(model), model.photoModule == nil, photoDownloads[model.id] == nil else { return }
        photoErrors[model.id] = nil
        photoRetries[model.id] = module
        do {
            let url = try HuggingFaceClient.photoURL(for: module, model: model)
            let record = PendingDownload(
                id: model.id, name: model.name, filename: module.name, repositoryID: model.repositoryID,
                size: module.size, revision: module.revision, source: url, toolSupport: model.toolSupport,
                photoModule: module, installedAt: model.installedAt
            )
            try start(record)
        } catch {
            photoErrors[model.id] = error.localizedDescription
        }
    }

    func retryPhotoModule(for model: InstalledModel) {
        guard let module = photoRetries[model.id] else { return }
        downloadPhotoModule(module, for: model)
    }

    func clearPhotoError(for model: InstalledModel) {
        photoErrors[model.id] = nil
        photoRetries[model.id] = nil
    }

    func cancelPhotoDownload(for model: InstalledModel) {
        guard let download = photoDownloads[model.id] else { return }
        cancelDownload(download.id)
    }

    func setPhotosEnabled(_ enabled: Bool, for model: InstalledModel) {
        guard let index = installed.firstIndex(of: model), model.photoModule != nil else { return }
        var updated = model
        updated.photoDisabled = !enabled
        do {
            try ModelDisk.save(updated)
            installed[index] = updated
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func download(_ file: HubFile, from repository: HubRepository) {
        let id = file.installationID(in: repository)
        guard downloads[id] == nil, !installed.contains(where: { $0.id == id }) else { return }
        do {
            let url = try HuggingFaceClient.downloadURL(for: file, in: repository)
            let fallbackName = URL(fileURLWithPath: file.name).deletingPathExtension().lastPathComponent
            let record = PendingDownload(
                id: id,
                name: Self.catalogDisplayNames[id] ?? fallbackName,
                filename: file.name,
                repositoryID: repository.id,
                size: file.size,
                revision: repository.revision,
                source: url,
                toolSupport: repository.explicitToolSupport,
                photoModules: repository.revision == nil || repository.revision == "main" ? nil : file.photoModules
            )
            try start(record)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func start(_ record: PendingDownload) throws {
        try ModelDisk.prepare()
        if let available = (try? ModelDisk.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage {
            let remaining = (Array(downloads.values) + Array(photoDownloads.values)).reduce(available) { capacity, transfer in
                let reserved = max(0, (transfer.totalBytes ?? 0) - transfer.receivedBytes)
                return max(0, capacity - reserved)
            }
            guard remaining >= record.size else { throw ModelLibraryError.insufficientSpace(required: record.size) }
        }
        let task = session.downloadTask(with: record.source)
        do {
            try ModelDisk.save(record, for: task.taskIdentifier)
        } catch {
            task.cancel()
            throw error
        }
        if let previous = pending.updateValue(record, forKey: task.taskIdentifier) {
            publish(previous, progress: nil)
        }
        activeTasks[record.transferID] = task
        publish(record, progress: record.progress())
        task.countOfBytesClientExpectsToReceive = record.size
        task.resume()
    }

    private func publish(_ record: PendingDownload, progress: ModelDownload?) {
        if record.photoModule != nil {
            photoDownloads[record.id] = progress
        } else {
            downloads[record.id] = progress
        }
    }

    func cancelDownload(_ id: String) {
        guard let identifier = pending.first(where: { $0.value.transferID == id })?.key else { return }
        activeTasks[id]?.cancel()
        verifications[identifier]?.cancel()
        finish(identifier)
        // If getAllTasks is still restoring this task, restore cancels it after seeing that its record was removed.
    }

    func delete(_ model: InstalledModel) {
        guard installed.contains(where: { $0.id == model.id && $0.installedAt == model.installedAt }) else { return }
        cancelPhotoDownload(for: model)
        photoErrors[model.id] = nil
        photoRetries[model.id] = nil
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
            activeTasks[record.transferID] = task
            publish(record, progress: record.progress(received: task.countOfBytesReceived))
            if task.state == .suspended { task.resume() }
        }
        for (identifier, record) in pendingAtLaunch
            where !restored.contains(identifier) && pending[identifier]?.transferID == record.transferID {
            guard verifications[identifier] == nil else { continue }
            if record.photoModule != nil, installed.first(where: { $0.id == record.id })?.photoModule == nil {
                photoErrors[record.id] = ModelLibraryError.incompleteDownload.localizedDescription
            }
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
        verifications.removeValue(forKey: taskIdentifier)
        do { try ModelDisk.clear(taskIdentifier) }
        catch { errorMessage = error.localizedDescription }
        activeTasks.removeValue(forKey: record.transferID)
        publish(record, progress: nil)
        completeBackgroundEventsIfReady()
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
        let current = record.photoModule != nil ? photoDownloads[record.id] : downloads[record.id]
        if current != progress {
            publish(record, progress: progress)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let record = record(for: downloadTask) else { return }
        let identifier = downloadTask.taskIdentifier
        do {
            try HuggingFaceClient.validated(downloadTask.response)
            if let module = record.photoModule {
                let staging = try ModelDisk.stagePhoto(location, identifier: identifier, size: module.size)
                verifyPhoto(module, record: record, identifier: identifier, staging: staging)
                return
            }
            guard !installed.contains(where: { $0.id == record.id }) else {
                finish(identifier)
                return
            }
            let model = try ModelDisk.install(record, from: location)
            installed.insert(model, at: 0)
        } catch {
            report(error, for: record)
        }
        finish(identifier)
    }

    private func verifyPhoto(_ module: PhotoModule, record: PendingDownload, identifier: Int, staging: URL) {
        verifications[identifier] = Task {
            do {
                try await Self.verifyHash(at: staging, expected: module.sha256)
                try Task.checkCancellation()
                guard pending[identifier]?.transferID == record.transferID,
                      let index = installed.firstIndex(where: { $0.id == record.id && $0.installedAt == record.installedAt }),
                      installed[index].photoModules?.contains(module) == true else {
                    throw ModelLibraryError.projectorUnavailable
                }
                var model = installed[index]
                model.photoModule = module
                model.photoDisabled = false
                try ModelDisk.publishPhoto(staging, model: model)
                installed[index] = model
                photoRetries[model.id] = nil
            } catch {
                if !Task.isCancelled { report(error, for: record) }
            }
            if !Task.isCancelled { finish(identifier) }
        }
    }

    private func report(_ error: Error, for record: PendingDownload) {
        if record.photoModule != nil {
            photoErrors[record.id] = error.localizedDescription
        } else {
            errorMessage = error.localizedDescription
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let record = record(for: task), verifications[task.taskIdentifier] == nil else { return }
        finish(task.taskIdentifier)
        if let error, (error as? URLError)?.code != .cancelled {
            report(error, for: record)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        backgroundEventsFinished = true
        completeBackgroundEventsIfReady()
    }

    private var backgroundEventsFinished = false

    private func completeBackgroundEventsIfReady() {
        guard backgroundEventsFinished, verifications.isEmpty else { return }
        backgroundEventsFinished = false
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
    let revision: String?
    let source: URL
    let toolSupport: HubToolSupport?
    var photoModules: [PhotoModule]?
    var photoModule: PhotoModule?
    var installedAt: Date?

    var transferID: String { photoModule == nil ? id : id + "/mmproj" }

    func progress(received: Int64 = 0, expected: Int64 = 0) -> ModelDownload {
        let total = expected > 0 ? expected : size
        return ModelDownload(
            id: transferID, name: name, filename: filename, repositoryID: repositoryID,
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

    static func projectorURL(for id: String) -> URL {
        directory(for: id).appendingPathComponent("mmproj.gguf")
    }

    static func save(_ model: InstalledModel) throws {
        try JSONEncoder().encode(model).write(to: metadataURL(in: directory(for: model.id)), options: .atomic)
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
                      var model = try? JSONDecoder().decode(InstalledModel.self, from: metadata),
                      directory(for: model.id).lastPathComponent == folder.lastPathComponent else { return nil }
                if let module = model.photoModule {
                    let url = projectorURL(for: model.id)
                    let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    if size.flatMap(Int64.init) != module.size {
                        model.photoModule = nil
                        model.photoDisabled = nil
                    }
                }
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
        for url in [transferURL(for: id), stagedPhotoURL(for: id)] where manager.fileExists(atPath: url.path) {
            try manager.removeItem(at: url)
        }
    }

    private static func checkGGUF(_ location: URL, expectedSize: Int64) throws -> Int64 {
        let file = try FileHandle(forReadingFrom: location)
        defer { try? file.close() }
        guard try file.read(upToCount: 4) == Data("GGUF".utf8) else { throw ModelLibraryError.invalidModel }
        let size = Int64(try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard size > 4, expectedSize <= 0 || expectedSize == size else { throw ModelLibraryError.incompleteDownload }
        return size
    }

    static func stagePhoto(_ location: URL, identifier: Int, size: Int64) throws -> URL {
        _ = try checkGGUF(location, expectedSize: size)
        let staging = stagedPhotoURL(for: identifier)
        try manager.moveItem(at: location, to: staging)
        return staging
    }

    static func publishPhoto(_ staging: URL, model: InstalledModel) throws {
        let target = projectorURL(for: model.id)
        if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
        try manager.moveItem(at: staging, to: target)
        do {
            try save(model)
        } catch {
            try? manager.removeItem(at: target)
            throw error
        }
    }

    static func install(_ download: PendingDownload, from location: URL) throws -> InstalledModel {
        let size = try checkGGUF(location, expectedSize: download.size)

        var model = InstalledModel(
            id: download.id, name: download.name, repositoryID: download.repositoryID,
            filename: download.filename, size: size, revision: download.revision,
            installedAt: Date(), toolSupport: download.toolSupport
        )
        model.photoModules = download.photoModules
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

    private static func stagedPhotoURL(for id: Int) -> URL { transfers.appendingPathComponent("\(id).gguf") }
}
