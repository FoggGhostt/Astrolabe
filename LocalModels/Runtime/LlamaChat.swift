import Foundation

struct LlamaChatMessage: Codable, Sendable {
    struct Call: Codable, Sendable {
        struct Function: Codable, Sendable {
            let name: String
            let arguments: String
        }

        var id: String?
        let type: String
        let function: Function
    }

    let role: String
    let content: String
    var reasoning: String?
    var calls: [Call]?
    var name: String?
    var callID: String?

    private enum CodingKeys: String, CodingKey {
        case role, content, name
        case reasoning = "reasoning_content"
        case calls = "tool_calls"
        case callID = "tool_call_id"
    }
}

struct LlamaChatRequest: Sendable {
    let toolsJSON: String
    let instructions: String
    var history: [LlamaChatMessage] = []
    var hasTelegramHistory = false
    var enableReasoning = true
}

enum LlamaChatEvent: Sendable {
    case delta(LlamaDelta)
    case message(LlamaChatMessage)
    case unsupported
}
