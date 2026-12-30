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
    var usedPhotoAnalysis: Bool?
    var toolActivity: ChatToolActivity?
    private var priorActivities: [ChatToolActivity]?
    private let storedAttachments: [ChatAttachment]?
    private let storedSkills: [ChatSkill]?

    var attachments: [ChatAttachment] { storedAttachments ?? [] }
    var skills: [ChatSkill] { storedSkills ?? [] }
    var toolActivities: [ChatToolActivity] {
        (priorActivities ?? []) + [toolActivity].compactMap { $0 }
    }
    var fileReferences: [ChatAttachment] { attachments + toolActivities.compactMap(\.artifact) }

    private enum CodingKeys: String, CodingKey {
        case id, role, text, reasoning, reachedContextLimit, toolActivity, priorActivities, usedPhotoAnalysis
        case storedAttachments = "attachments"
        case storedSkills = "skills"
    }

    init(_ role: Role, text: String, attachments: [ChatAttachment] = [], skills: [ChatSkill] = []) {
        self.id = UUID()
        self.role = role
        self.text = text
        storedAttachments = attachments.isEmpty ? nil : attachments
        storedSkills = skills.isEmpty ? nil : skills
    }

    mutating func record(_ activity: ChatToolActivity) {
        var current = activity
        if let previous = toolActivity, previous.status == .running, previous.tool == activity.tool {
            current.precedingReasoning = previous.precedingReasoning
        } else {
            if let previous = toolActivity {
                if priorActivities == nil { priorActivities = [] }
                priorActivities?.append(previous)
            }
            current.precedingReasoning = reasoning
            reasoning = nil
        }
        toolActivity = current
    }
}

struct ChatSession: Codable, Identifiable {
    let id: UUID
    var messages: [ChatMessage]
    var updatedAt: Date

    var title: String {
        guard let message = messages.first(where: { $0.role == .user }) else { return "Новый чат" }
        let prompt = message.text.isEmpty ? message.attachments.first?.name ?? "" : message.text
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

    @discardableResult
    func send(_ text: String, attachments: [ChatAttachment] = [], using model: InstalledModel?) -> Bool {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedSkills = SkillMentions.resolve(in: prompt, skills: SkillLibrary.shared.skills)
        let directLaTeX = ChatToolRunner.canRunLaTeXWithoutModel(request: prompt, attachments: attachments, skills: selectedSkills)
        guard !isGenerating, !prompt.isEmpty || !attachments.isEmpty,
              prompt.isEmpty || model != nil || directLaTeX else { return false }

        let projectorURL = model?.projectorURL
        let hasPhotos = attachments.contains { $0.kind == .image }
        guard !hasPhotos || model?.photoModule == nil || projectorURL != nil else { return false }
        let analyzePhotos = hasPhotos && projectorURL != nil
        let hasReadableAttachment = analyzePhotos || attachments.contains { $0.extractedText?.isEmpty == false }
        let modelURL: URL?
        if let model, directLaTeX || !prompt.isEmpty || hasReadableAttachment {
            let url = ModelLibrary.fileURL(for: model)
            if FileManager.default.isReadableFile(atPath: url.path) {
                modelURL = url
            } else if directLaTeX {
                modelURL = nil
            } else {
                errorMessage = "Файл модели недоступен. Загрузите модель заново."
                return false
            }
        } else {
            modelURL = nil
        }

        errorMessage = nil
        var message = ChatMessage(.user, text: prompt, attachments: attachments, skills: selectedSkills)
        if analyzePhotos { message.usedPhotoAnalysis = true }
        messages.append(message)
        guard saveCurrent() else {
            messages.removeLast()
            return false
        }
        guard modelURL != nil || directLaTeX else { return true }

        let input = modelInput(
            summarizeAttachmentIn: prompt.isEmpty ? message.id : nil,
            projectorURL: projectorURL
        )
        let toolAttachments = messages.reversed().flatMap(\.attachments)
        let reply = ChatMessage(.assistant, text: "")
        messages.append(reply)

        isGenerating = true
        generationID = reply.id
        generation = Task {
            do {
                @MainActor func update(_ activity: ChatToolActivity) {
                    guard generationID == reply.id, let last = messages.indices.last,
                          messages[last].id == reply.id else { return }
                    publication?.cancel()
                    publishReply(for: reply.id)
                    messages[last].record(activity)
                    if activity.savedFileName != nil {
                        saveCurrent()
                    }
                    if activity.status == .completed, let skill = activity.createdSkill {
                        messages[last].text = "Готово. Скилл добавлен в «Скиллы». Теперь его можно вызвать через \(skill.mention)."
                    }
                }
                if let modelURL, let plan = ChatToolRunner.nativePlan(
                    modelURL: modelURL, messages: input, request: prompt, attachments: toolAttachments,
                    currentAttachments: attachments, selectedSkills: selectedSkills
                ), try await ChatToolLoop.run(
                    modelURL: modelURL, messages: input, plan: plan, update: update,
                    emit: { buffer($0, for: reply.id) }
                ) {
                    finish(reply.id, reachedEnd: true)
                    return
                }
                try Task.checkCancellation()
                let replyInput = try await ChatToolRunner.prepareReply(
                    modelURL: modelURL, messages: input, request: prompt, attachments: toolAttachments,
                    currentAttachments: attachments, selectedSkills: selectedSkills, update: update
                )
                try Task.checkCancellation()
                guard let replyInput, let modelURL else {
                    finish(reply.id)
                    return
                }
                for try await delta in LlamaRuntime.shared.generateDeltas(
                    modelURL: modelURL,
                    messages: replyInput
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
        return true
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
        if current.id == id { stop() }
        guard let removed = history.first(where: { $0.id == id }) else { return }
        let remaining = history.filter { $0.id != id }
        guard writeHistory(remaining) else { return }

        if current.id == id {
            newChat()
        }
        history = remaining

        let removedAttachments = removed.messages.flatMap(\.fileReferences)
        if !removedAttachments.isEmpty {
            let usedIDs = Set(remaining.flatMap { $0.messages.flatMap(\.fileReferences).map(\.id) })
            let orphaned = removedAttachments.filter { !usedIDs.contains($0.id) }
            Task { await ChatAttachmentLibrary.remove(orphaned) }
        }
    }

    private func modelInput(summarizeAttachmentIn attachmentMessageID: UUID?, projectorURL: URL?) -> [LlamaMessage] {
        let photoTurn = projectorURL == nil ? nil : photoTurnForRequest()
        var turns: [LlamaMessage] = []
        for message in messages {
            var text = message.text
            if attachmentMessageID == message.id {
                text = photoTurn == message.id
                    ? "Опиши, что изображено на фото."
                    : "Кратко опиши содержимое вложений, текст которых доступен."
            }
            if text.isEmpty, let activity = message.toolActivity, let error = activity.error {
                text = "Ошибка инструмента \(activity.tool.rawValue): \(error)"
            }
            if text.isEmpty, let url = message.toolActivity?.searchURL {
                text = "Подготовлена ссылка на поиск Google: \(url.absoluteString)"
            }
            if text.isEmpty, let artifact = message.toolActivity?.artifact {
                text = "Собран PDF-файл «\(artifact.name)»."
            }
            if text.isEmpty, let name = message.toolActivity?.savedFileName {
                text = "Сохранён файл «\(name)» в папке Astrolabe."
            }
            if text.isEmpty, let skill = message.toolActivity?.createdSkill {
                text = "Создан скилл «\(skill.title)» (\(skill.mention))."
            }
            let attachments = message.attachments.map { attachment in
                let includePhoto = message.id == photoTurn && attachment.kind == .image
                return LlamaMessage.Attachment(
                    name: attachment.name, text: attachment.extractedText,
                    wasTruncated: attachment.wasTextTruncated == true,
                    imageURL: includePhoto ? attachment.fileURL : nil,
                    projectorURL: includePhoto ? projectorURL : nil
                )
            }
            guard !attachments.isEmpty || text.contains(where: { !$0.isWhitespace }) else { continue }
            let role = message.role.rawValue
            if let previous = turns.last, previous.role == role {
                let content = [previous.content, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
                let skills = previous.skills.filter { earlier in
                    !message.skills.contains { $0.name == earlier.name }
                } + message.skills
                turns[turns.count - 1] = LlamaMessage(
                    role: role, content: content, attachments: previous.attachments + attachments, skills: skills
                )
            } else {
                turns.append(LlamaMessage(role: role, content: text, attachments: attachments, skills: message.skills))
            }
        }
        return turns
    }

    private func photoTurnForRequest() -> UUID? {
        // A follow-up can refer to the photo without naming it again.
        guard let current = messages.last, current.role == .user else { return nil }
        if current.attachments.contains(where: { $0.kind == .image }) { return current.id }
        guard current.attachments.isEmpty else { return nil }
        let previous = messages.dropLast().reversed().lazy.filter { $0.role == .user }
        if let latest = previous.first, latest.attachments.contains(where: { $0.kind == .image }) {
            return latest.id
        }
        let words = current.text.lowercased().split { !$0.isLetter }
        let referencesPhoto = words.contains { word in
            ["фото", "сним", "изображен", "картин", "photo", "image", "picture"].contains { word.hasPrefix($0) }
        }
        guard referencesPhoto else { return nil }
        return previous.first { $0.attachments.contains { $0.kind == .image } }?.id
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
        if let last = messages.indices.last, messages[last].id == id,
           messages[last].toolActivity?.status == .running {
            messages[last].toolActivity?.status = .cancelled
        }
        var emptyReply = false
        if let last = messages.last, last.id == id,
           last.reachedContextLimit != true,
           last.toolActivity == nil,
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

    @discardableResult
    private func saveCurrent() -> Bool {
        var updated = current
        updated.messages = messages
        updated.updatedAt = .now
        var sessions = history.filter { $0.id != updated.id }
        sessions.insert(updated, at: 0)
        guard writeHistory(sessions) else { return false }
        current = updated
        history = sessions
        return true
    }

    private func writeHistory(_ sessions: [ChatSession]) -> Bool {
        do {
            let data = try JSONEncoder().encode(sessions)
            try FileManager.default.createDirectory(
                at: historyURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: historyURL, options: .atomic)
            return true
        } catch {
            errorMessage = "Не удалось сохранить историю чатов."
            return false
        }
    }
}
