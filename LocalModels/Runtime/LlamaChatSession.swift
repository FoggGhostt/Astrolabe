import Foundation
import llama

struct UnsupportedChatTemplate: Error {}

// Confined to LlamaRuntime's worker. The loaded model outlives the session.
final class LlamaChatSession {
    let pointer: OpaquePointer
    private let decoder = JSONDecoder()
    private var content = ""
    private var reasoning = ""

    init(model: OpaquePointer, messages: [LlamaChatMessage], tools: String, enableReasoning: Bool) throws {
        let json = String(decoding: try JSONEncoder().encode(messages), as: UTF8.self)
        guard let pointer = astrolabe_chat_create(model, json, tools, enableReasoning) else {
            throw UnsupportedChatTemplate()
        }
        self.pointer = pointer
    }

    deinit { astrolabe_chat_free(pointer) }

    func imagePrompt(_ vision: VisionInput) throws -> ImagePrompt {
        guard let prompt = astrolabe_chat_prompt(pointer) else { throw LlamaError.invalidPrompt }
        return try vision.tokenize(String(cString: prompt), parseSpecial: true)
    }

    func tokens() throws -> [llama_token] {
        var count = 0
        guard let tokens = astrolabe_chat_tokenize(pointer, &count), count > 0 else {
            throw LlamaError.invalidPrompt
        }
        return Array(UnsafeBufferPointer(start: tokens, count: count))
    }

    func feed(_ bytes: [UInt8], token: llama_token, emit: (LlamaChatEvent) -> Void) throws {
        let delta = bytes.withUnsafeBytes { buffer in
            astrolabe_chat_feed(pointer, buffer.bindMemory(to: CChar.self).baseAddress, buffer.count, token)
        }
        guard let delta else { return }
        let update = try decoder.decode(TextDelta.self, from: Data(bytes: delta, count: strlen(delta)))
        publish(content: update.content, reasoning: update.reasoning, emit: emit)
    }

    func finish(emit: (LlamaChatEvent) -> Void) throws -> LlamaChatMessage {
        guard let result = astrolabe_chat_finish(pointer) else { throw LlamaError.generationFailed }
        let message = try decoder.decode(LlamaChatMessage.self, from: Data(bytes: result, count: strlen(result)))
        // The last tokens may still be buffered by the parser.
        let thought = message.reasoning ?? ""
        guard message.content.hasPrefix(content), thought.hasPrefix(reasoning) else {
            throw LlamaError.generationFailed
        }
        publish(content: String(message.content.dropFirst(content.count)),
                reasoning: String(thought.dropFirst(reasoning.count)), emit: emit)
        return message
    }

    private struct TextDelta: Decodable {
        let content: String
        let reasoning: String

        private enum CodingKeys: String, CodingKey {
            case content
            case reasoning = "reasoning_content"
        }
    }

    private func publish(content: String, reasoning: String, emit: (LlamaChatEvent) -> Void) {
        if !reasoning.isEmpty {
            self.reasoning += reasoning
            emit(.delta(.reasoning(reasoning)))
        }
        if !content.isEmpty {
            self.content += content
            emit(.delta(.answer(content)))
        }
    }
}
