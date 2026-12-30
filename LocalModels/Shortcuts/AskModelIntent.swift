import AppIntents
import Foundation
import SwiftUI

struct InstalledModelEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Локальная модель")
    static let defaultQuery = InstalledModelQuery()

    let id: String
    let name: String
    let filename: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(filename)")
    }

    init(_ model: InstalledModel) {
        id = model.id
        name = model.name
        filename = model.filename
    }
}

struct InstalledModelQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [InstalledModelEntity] {
        let models = try ModelLibrary.installedModels()
        return identifiers.compactMap { id in
            models.first { $0.id == id }.map(InstalledModelEntity.init)
        }
    }

    func suggestedEntities() async throws -> [InstalledModelEntity] {
        try ModelLibrary.installedModels().map(InstalledModelEntity.init)
    }

    func entities(matching string: String) async throws -> [InstalledModelEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let models = try ModelLibrary.installedModels()
        return models.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.filename.localizedCaseInsensitiveContains(query)
                || $0.repositoryID.localizedCaseInsensitiveContains(query)
        }.map(InstalledModelEntity.init)
    }
}

struct AskModelIntent: AppIntent, ProgressReportingIntent {
    static let title: LocalizedStringResource = "Спросить локальную модель"
    static let description = IntentDescription(
        "Передаёт текст установленной модели и возвращает её ответ. По явному запросу читает или отправляет сообщения в разрешённых чатах Telegram."
    )
    static let openAppWhenRun = true

    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Запрос", requestValueDialog: "Что спросить у модели?")
    var prompt: String

    @Parameter(title: "Модель", requestValueDialog: "Какую модель использовать?")
    var model: InstalledModelEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Спросить \(\.$model): \(\.$prompt)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ShowsSnippetView {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AskModelError.emptyPrompt }
        guard let installed = try ModelLibrary.installedModels().first(where: { $0.id == model.id }) else {
            throw AskModelError.modelUnavailable
        }
        let url = ModelLibrary.fileURL(for: installed)

        let answer: String
        if #available(iOS 27.0, *) {
            answer = try await performBackgroundTask {
                try await response(for: text, at: url, useGPU: false)
            }
        } else if #available(iOS 26.0, *) {
            answer = try await response(for: text, at: url, useGPU: false)
        } else {
            answer = try await response(for: text, at: url, useGPU: true)
        }
        return .result(value: answer, view: await ShortcutAnswerView.prepared(text: answer))
    }

    private func response(for text: String, at url: URL, useGPU: Bool) async throws -> String {
        let reply = try await ChatToolRunner.telegramReply(modelURL: url, request: text, useGPU: useGPU) { draft in
            let recipient = "\(draft.chat.displayName) · ID \(draft.chat.id)"
            let body = ([draft.replyTo?.replyLabel].compactMap { $0 } + draft.parts.map(\.confirmationText))
                .joined(separator: "\n\n")
            try await requestConfirmation(actionName: .send, dialog: "Отправить в Telegram?\n\(recipient)\n\n\(body)")
            return true
        }
        let messages: [LlamaMessage]
        switch reply {
        case .sent(let status): return status
        case .generate(let input): messages = input
        }
        var answer = ""
        for try await delta in LlamaRuntime.shared.generate(
            modelURL: url,
            messages: messages,
            maxTokens: 192,
            useGPU: useGPU
        ) {
            try Task.checkCancellation()
            answer += delta
        }
        try Task.checkCancellation()
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AskModelError.emptyResponse
        }
        return answer
    }
}

@available(iOS 27.0, *)
extension AskModelIntent: LongRunningIntent {}

struct KonturShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskModelIntent(),
            phrases: ["Спроси в \(.applicationName)"],
            shortTitle: "Спросить модель",
            systemImageName: "bubble.left"
        )
    }

    static var shortcutTileColor: ShortcutTileColor { .purple }
}

private enum AskModelError: LocalizedError {
    case emptyPrompt
    case modelUnavailable
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .emptyPrompt: return "Введите текст запроса."
        case .modelUnavailable: return "Модель больше не установлена. Выберите другую модель в Командах."
        case .emptyResponse: return "Модель вернула пустой ответ."
        }
    }
}
