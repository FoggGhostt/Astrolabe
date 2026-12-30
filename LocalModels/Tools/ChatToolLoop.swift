import Foundation

@MainActor
enum ChatToolLoop {
    // A template can be unsupported on the first turn. Once a tool has run,
    // restarting through the legacy router could repeat a side effect.
    static func run(
        modelURL: URL, messages: [LlamaMessage], plan: ChatToolRunner.NativePlan,
        update: (ChatToolActivity) -> Void, emit: (LlamaDelta) -> Void
    ) async throws -> Bool {
        var chat = LlamaChatRequest(toolsJSON: plan.toolsJSON, instructions: plan.instructions)
        var retriedRequiredTool = false
        var retriedEmptyAnswer = false
        var previousCalls: [String] = []
        var repeated = false
        while true {
            try Task.checkCancellation()
            var response: LlamaChatMessage?
            var reachedLimit = false
            for try await event in LlamaRuntime.shared.generateTurn(modelURL: modelURL, messages: messages, chat: chat) {
                try Task.checkCancellation()
                switch event {
                case .unsupported:
                    guard chat.history.isEmpty else { throw LlamaError.generationFailed }
                    return false
                case .delta(.contextLimit):
                    reachedLimit = true
                    emit(.contextLimit)
                case .delta(.answer) where !plan.pendingTools.isEmpty:
                    break
                case .delta(let delta):
                    emit(delta)
                case .message(let message):
                    response = message
                }
            }
            try Task.checkCancellation()
            if reachedLimit { return true }
            guard var assistant = response else { throw LlamaError.generationFailed }
            guard var calls = assistant.calls, !calls.isEmpty else {
                if plan.pendingTools.isEmpty {
                    if !assistant.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
                    guard !retriedEmptyAnswer else { throw LoopError.emptyAnswer }
                    retriedEmptyAnswer = true
                    // Some models stop immediately after their last thought. Keep the tool results
                    // and ask for the final answer without starting the task over.
                    chat.enableReasoning = false
                    chat.history.append(assistant)
                    chat.history.append(LlamaChatMessage(
                        role: "user", content: "Дай итоговый ответ на исходный запрос по уже полученным результатам."
                    ))
                    continue
                }
                if retriedRequiredTool {
                    for tool in plan.pendingTools {
                        update(ChatToolActivity(tool: tool, status: .failed,
                                                error: "Модель не вызвала требуемый инструмент."))
                    }
                    return true
                }
                retriedRequiredTool = true
                chat.history.append(assistant)
                let names = plan.pendingTools.map(\.rawValue).sorted().joined(separator: ", ")
                chat.history.append(LlamaChatMessage(role: "user", content: "Выполни запрос с помощью \(names)."))
                continue
            }
            let signatures = calls.map { $0.function.name + "\n" + $0.function.arguments }
            if signatures == previousCalls {
                guard !repeated else { throw LoopError.repeatedCalls }
                repeated = true
            } else {
                repeated = false
            }
            previousCalls = signatures
            for index in calls.indices where calls[index].id?.isEmpty != false {
                calls[index].id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(9))
            }
            assistant.calls = calls
            chat.history.append(assistant)
            for call in calls {
                try Task.checkCancellation()
                let result = try await plan.execute(
                    name: call.function.name, arguments: call.function.arguments, update: update
                )
                try Task.checkCancellation()
                chat.history.append(LlamaChatMessage(
                    role: "tool", content: result, name: call.function.name, callID: call.id
                ))
            }
            chat.hasTelegramHistory = plan.hasTelegramHistory
        }
    }

    private enum LoopError: LocalizedError {
        case repeatedCalls
        case emptyAnswer

        var errorDescription: String? {
            switch self {
            case .repeatedCalls: "Модель повторяет одни и те же вызовы инструментов."
            case .emptyAnswer: "Модель не сформировала итоговый ответ."
            }
        }
    }
}
