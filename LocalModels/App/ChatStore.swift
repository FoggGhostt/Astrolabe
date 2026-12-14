import Combine
import Foundation

struct ChatMessage: Codable, Equatable, Identifiable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    let id: UUID
    let role: Role
    var text: String
    var reasoning: String?
    var reachedContextLimit: Bool?

    init(_ role: Role, text: String) {
        self.id = UUID()
        self.role = role
        self.text = text
    }
}

struct ChatSession: Codable, Identifiable {
    let id: UUID
    var messages: [ChatMessage]
    var updatedAt: Date

    var title: String {
        let prompt = messages.first(where: { $0.role == .user })?.text ?? ""
        let singleLine = prompt.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return singleLine.isEmpty ? "Новый чат" : String(singleLine.prefix(80))
    }

    init() {
        id = UUID()
        messages = []
        updatedAt = .now
    }
}

@MainActor
final class ChatStore: ObservableObject {
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var history: [ChatSession] = []
    @Published private(set) var isGenerating = false
    @Published var errorMessage: String?

    var currentChatID: UUID { current.id }

    private let historyURL: URL
    private let streamingClock = ContinuousClock()
    private var current = ChatSession()
    private var generation: Task<Void, Never>?
    private var generationID: UUID?
    private var pendingAnswer = ""
    private var pendingReasoning = ""
    private var publication: Task<Void, Never>?
    private var nextPublication: ContinuousClock.Instant?

    init() {
        historyURL = URL.applicationSupportDirectory
            .appending(path: "KonturHistory", directoryHint: .isDirectory)
            .appending(path: "chats.json")
        do {
            let data = try Data(contentsOf: historyURL)
            history = try JSONDecoder().decode([ChatSession].self, from: data)
            if let latest = history.first {
                current = latest
                messages = latest.messages
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A fresh install has no chat history.
        } catch {
            errorMessage = "Не удалось открыть историю чатов."
        }
    }

    func send(_ text: String, using model: InstalledModel) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isGenerating else { return }
        let modelURL = ModelLibrary.fileURL(for: model)
        guard FileManager.default.isReadableFile(atPath: modelURL.path) else {
            errorMessage = "Файл модели недоступен. Загрузите модель заново."
            return
        }

        errorMessage = nil
        messages.append(ChatMessage(.user, text: prompt))
        saveCurrent()
        let input = modelInput()
        let reply = ChatMessage(.assistant, text: "")
        messages.append(reply)

        isGenerating = true
        generationID = reply.id
        generation = Task {
            do {
                for try await delta in LlamaRuntime.shared.generateDeltas(
                    modelURL: modelURL,
                    messages: input
                ) {
                    try Task.checkCancellation()
                    buffer(delta, for: reply.id)
                }
                try Task.checkCancellation()
                finish(reply.id, reachedEnd: true)
            } catch is CancellationError {
                finish(reply.id)
            } catch {
                finish(reply.id, errorMessage: error.localizedDescription)
            }
        }
    }

    func stop() {
        guard let id = generationID else { return }
        generation?.cancel()
        finish(id)
    }

    func newChat() {
        stop()
        current = ChatSession()
        messages = []
        errorMessage = nil
    }

    func openChat(_ id: UUID) {
        stop()
        guard let session = history.first(where: { $0.id == id }) else { return }
        current = session
        messages = session.messages
        errorMessage = nil
    }

    func deleteChat(_ id: UUID) {
        if current.id == id {
            newChat()
        }
        history.removeAll { $0.id == id }
        writeHistory()
    }

    private func modelInput() -> [LlamaMessage] {
        var turns: [ChatMessage] = []
        for message in messages where message.text.contains(where: { !$0.isWhitespace }) {
            if let last = turns.indices.last, turns[last].role == message.role {
                turns[last].text += "\n\n" + message.text
            } else {
                turns.append(message)
            }
        }
        return turns.map { LlamaMessage(role: $0.role.rawValue, content: $0.text) }
    }

    private func buffer(_ delta: LlamaDelta, for id: UUID) {
        guard generationID == id else { return }
        switch delta {
        case .answer(let text): pendingAnswer += text
        case .reasoning(let text): pendingReasoning += text
        case .contextLimit:
            if let last = messages.indices.last, messages[last].id == id {
                messages[last].reachedContextLimit = true
            }
            return
        }

        guard publication == nil else { return }
        guard let nextPublication, nextPublication > streamingClock.now else {
            publishReply(for: id)
            return
        }
        let clock = streamingClock
        publication = Task { [weak self] in
            do {
                try await clock.sleep(until: nextPublication)
                try Task.checkCancellation()
                self?.publishReply(for: id)
            } catch is CancellationError {
                // Finishing already publishes the remaining text.
            } catch {
                self?.publishReply(for: id)
            }
        }
    }

    private func publishReply(for id: UUID) {
        guard generationID == id, let last = messages.indices.last, messages[last].id == id else { return }
        publication = nil
        guard !pendingAnswer.isEmpty || !pendingReasoning.isEmpty else { return }

        var reply = messages[last]
        reply.text += pendingAnswer
        if !pendingReasoning.isEmpty {
            reply.reasoning = (reply.reasoning ?? "") + pendingReasoning
        }
        pendingAnswer.removeAll(keepingCapacity: true)
        pendingReasoning.removeAll(keepingCapacity: true)
        nextPublication = streamingClock.now.advanced(by: .milliseconds(36))
        messages[last] = reply
    }

    private func finish(_ id: UUID, errorMessage: String? = nil, reachedEnd: Bool = false) {
        guard generationID == id else { return }
        publication?.cancel()
        publishReply(for: id)
        nextPublication = nil
        generationID = nil
        generation = nil
        isGenerating = false
        var emptyReply = false
        if let last = messages.last, last.id == id,
           last.reachedContextLimit != true,
           !last.text.contains(where: { !$0.isWhitespace }),
           last.reasoning?.contains(where: { !$0.isWhitespace }) != true {
            messages.removeLast()
            emptyReply = true
        }
        saveCurrent()
        if let errorMessage {
            self.errorMessage = errorMessage
        } else if reachedEnd && emptyReply {
            self.errorMessage = "Модель вернула пустой ответ."
        }
    }

    private func saveCurrent() {
        current.messages = messages
        current.updatedAt = .now
        history.removeAll { $0.id == current.id }
        history.insert(current, at: 0)
        writeHistory()
    }

    private func writeHistory() {
        do {
            let data = try JSONEncoder().encode(history)
            try FileManager.default.createDirectory(
                at: historyURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: historyURL, options: .atomic)
        } catch {
            errorMessage = "Не удалось сохранить историю чатов."
        }
    }
}
