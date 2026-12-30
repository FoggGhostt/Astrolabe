import Foundation
import OSLog
import llama
import os

struct LlamaMessage: Sendable {
    struct Attachment: Sendable {
        let name: String
        let text: String?
        let isToolResult: Bool
        let wasTruncated: Bool
        let usesFullContext: Bool
        let requiresCompleteText: Bool
        let imageURL: URL?
        let projectorURL: URL?

        init(
            name: String, text: String?, isToolResult: Bool = false,
            wasTruncated: Bool = false, usesFullContext: Bool = false,
            requiresCompleteText: Bool = false, imageURL: URL? = nil, projectorURL: URL? = nil
        ) {
            self.name = name
            self.text = text
            self.isToolResult = isToolResult
            self.wasTruncated = wasTruncated
            self.usesFullContext = usesFullContext
            self.requiresCompleteText = requiresCompleteText
            self.imageURL = imageURL
            self.projectorURL = projectorURL
        }
    }

    let role: String
    let content: String
    let attachments: [Attachment]
    let skills: [ChatSkill]
    let skillPurpose: SkillPrompt.Purpose

    init(role: String, content: String, attachments: [Attachment] = [], skills: [ChatSkill] = [],
         skillPurpose: SkillPrompt.Purpose = .reply) {
        self.role = role
        self.content = content
        self.attachments = attachments
        self.skills = skills
        self.skillPurpose = skillPurpose
    }
}

enum LlamaError: LocalizedError {
    case missingModel
    case modelLoad
    case unsupportedModel
    case memoryExhausted
    case contextCreation
    case contextUnavailable(Int)
    case promptTooLong
    case toolContextLimit
    case telegramHistoryTooLong
    case invalidPrompt
    case generationFailed
    case imageUnavailable
    case projectorUnavailable
    case imageProcessing

    var errorDescription: String? {
        switch self {
        case .missingModel:
            "Файл модели отсутствует. Загрузите модель заново."
        case .modelLoad:
            "Не удалось открыть модель. Проверьте совместимость GGUF или попробуйте файл меньшего размера."
        case .unsupportedModel:
            "Эта модель не поддерживает локальную генерацию текста."
        case .memoryExhausted:
            "iOS не оставила приложению свободной памяти. Попробуйте модель меньшего размера."
        case .contextCreation:
            "Не удалось выделить память для модели. Попробуйте модель меньшего размера."
        case .contextUnavailable(let tokens):
            "Не удалось создать контекст модели на \(tokens) токенов. Попробуйте модель с меньшим контекстом."
        case .promptTooLong:
            "Запрос не помещается в контекст модели. Попробуйте сократить текст."
        case .toolContextLimit:
            "Модель исчерпала контекст при подготовке вызова инструмента. Сократите запрос или выберите модель с большим контекстом."
        case .telegramHistoryTooLong:
            "Вся переписка не помещается в контекст модели. Укажите более короткий период или выберите модель с большим контекстом."
        case .invalidPrompt:
            "Введите текст запроса."
        case .generationFailed:
            "Модель остановилась во время генерации. Попробуйте повторить запрос."
        case .imageUnavailable:
            "Не удалось открыть фото. Прикрепите его заново."
        case .projectorUnavailable:
            "Не удалось открыть модуль для фото. Проверьте, что он подходит этой модели."
        case .imageProcessing:
            "Не удалось обработать фото. Попробуйте другое изображение или уменьшите число вложений."
        }
    }
}

final class LlamaRuntime: @unchecked Sendable {
    static let shared = LlamaRuntime()
    private static let log = Logger(subsystem: "dev.kontur.localmodels", category: "llama.cpp")
    private static let backend: Void = {
        let logger: ggml_log_callback = { level, message, _ in
            guard let message else { return }
            if level == GGML_LOG_LEVEL_ERROR {
                log.error("\(String(cString: message), privacy: .private)")
            } else if level == GGML_LOG_LEVEL_WARN {
                log.warning("\(String(cString: message), privacy: .private)")
            }
        }
        llama_log_set(logger, nil)
        // mtmd's default debug logger writes full prompts to stderr.
        mtmd_helper_log_set(logger, nil)
        llama_backend_init()
    }()

    // llama.cpp contexts and cached models are accessed only on this queue.
    private let worker = DispatchQueue(label: "LocalModels.llama", qos: .userInitiated)
    private var cachedModel: LoadedModel?
    private var cacheGeneration = 0

    private init() {}

    func generate(
        modelURL: URL,
        messages: [LlamaMessage],
        maxTokens: Int? = 384,
        useGPU: Bool = true
    ) -> AsyncThrowingStream<String, Error> {
        stream(modelURL: modelURL, messages: messages, maxTokens: maxTokens, useGPU: useGPU, enableReasoning: false) {
            if case let .delta(.answer(text)) = $0 { return text }
            return nil
        }
    }

    func generateDeltas(
        modelURL: URL,
        messages: [LlamaMessage],
        useGPU: Bool = true,
        enableReasoning: Bool = true
    ) -> AsyncThrowingStream<LlamaDelta, Error> {
        stream(modelURL: modelURL, messages: messages, maxTokens: nil, useGPU: useGPU, enableReasoning: enableReasoning) {
            if case let .delta(delta) = $0 { return delta }
            return nil
        }
    }

    func generateTurn(
        modelURL: URL, messages: [LlamaMessage], chat: LlamaChatRequest
    ) -> AsyncThrowingStream<LlamaChatEvent, Error> {
        stream(modelURL: modelURL, messages: messages, maxTokens: nil, useGPU: true,
               enableReasoning: true, chat: chat) { $0 }
    }

    func generateToolRequest(
        modelURL: URL,
        message: LlamaMessage,
        grammar: String?,
        maxTokens: Int? = nil,
        useGPU: Bool = true
    ) async throws -> String {
        let output = stream(
            modelURL: modelURL, messages: [message], maxTokens: maxTokens, useGPU: useGPU,
            enableReasoning: false, grammar: grammar
        ) { event -> LlamaDelta? in
            if case let .delta(delta) = event { return delta }
            return nil
        }
        var result = ""
        for try await delta in output {
            try Task.checkCancellation()
            switch delta {
            case .answer(let text): result += text
            case .reasoning: break
            case .contextLimit: throw LlamaError.toolContextLimit
            }
        }
        try Task.checkCancellation()
        return result
    }

    private func stream<Output: Sendable>(
        modelURL: URL,
        messages: [LlamaMessage],
        maxTokens: Int?,
        useGPU: Bool,
        enableReasoning: Bool,
        grammar: String? = nil,
        chat: LlamaChatRequest? = nil,
        map: @escaping @Sendable (LlamaChatEvent) -> Output?
    ) -> AsyncThrowingStream<Output, Error> {
        let cancellation = GenerationCancellation()
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { termination in
                if case .cancelled = termination { cancellation.cancel() }
            }
            worker.async {
                do {
                    try cancellation.check()
                    try self.run(
                        modelURL: modelURL,
                        messages: messages,
                        maxTokens: maxTokens,
                        useGPU: useGPU,
                        enableReasoning: enableReasoning,
                        grammar: grammar, chat: chat,
                        cancellation: cancellation
                    ) { event in
                        if let output = map(event), case .terminated = continuation.yield(output) {
                            cancellation.cancel()
                        }
                    }
                    continuation.finish()
                } catch is UnsupportedChatTemplate {
                    if let output = map(.unsupported) { continuation.yield(output) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    private func run(
        modelURL: URL,
        messages: [LlamaMessage],
        maxTokens: Int?,
        useGPU: Bool,
        enableReasoning: Bool,
        grammar: String?,
        chat: LlamaChatRequest?,
        cancellation: GenerationCancellation,
        emit: (LlamaChatEvent) -> Void
    ) throws {
        guard messages.contains(where: {
            $0.role == "user" && (!$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !$0.attachments.isEmpty)
        }) else { throw LlamaError.invalidPrompt }

        cacheGeneration &+= 1
        let generation = cacheGeneration
        defer {
            worker.asyncAfter(deadline: .now() + .seconds(30)) { [weak self] in
                guard let self, self.cacheGeneration == generation else { return }
                self.cachedModel = nil
            }
        }

        #if targetEnvironment(simulator)
        let wantsGPU = false
        #else
        let wantsGPU = useGPU
        #endif
        let loadedModel = try loadModel(at: modelURL, wantsGPU: wantsGPU, cancellation: cancellation)
        let model = loadedModel.pointer
        guard llama_model_has_decoder(model), !llama_model_has_encoder(model),
              let vocabulary = llama_model_get_vocab(model)
        else { throw LlamaError.unsupportedModel }

        guard let requestedContext = UInt32(exactly: llama_model_n_ctx_train(model)),
              let contextSize = Int(exactly: requestedContext), contextSize > 8,
              llama_pos(exactly: contextSize - 1) != nil
        else { throw LlamaError.unsupportedModel }
        let batchSize = min(128, contextSize)
        let threads = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 1))
        let cancellationPointer = Unmanaged.passUnretained(cancellation).toOpaque()

        var parameters = llama_context_default_params()
        parameters.n_ctx = requestedContext
        parameters.n_batch = UInt32(batchSize)
        parameters.n_ubatch = UInt32(batchSize)
        parameters.n_threads = Int32(threads)
        parameters.n_threads_batch = Int32(threads)
        parameters.offload_kqv = loadedModel.usesGPU
        parameters.op_offload = loadedModel.usesGPU
        // This is a forward-only single sequence. Keep only the trained sliding windows
        // in SWA layers while full-attention layers retain the entire context.
        parameters.swa_full = false
        parameters.abort_callback = { pointer in
            guard let pointer else { return false }
            return Unmanaged<GenerationCancellation>.fromOpaque(pointer).takeUnretainedValue().isCancelled
        }
        parameters.abort_callback_data = cancellationPointer
        try checkAvailableMemory()
        guard let context = llama_init_from_model(model, parameters) else {
            cachedModel = nil
            try cancellation.check()
            throw LlamaError.contextUnavailable(contextSize)
        }
        defer { withExtendedLifetime(loadedModel) { llama_free(context) } }

        // llama.cpp pads storage to 256-token boundaries. Only use trained positions.
        guard llama_n_ctx_seq(context) >= requestedContext else {
            cachedModel = nil
            throw LlamaError.contextUnavailable(contextSize)
        }
        try checkAvailableMemory()
        // Make room for a reply when pruning chat history. Chat can then use
        // all the context that remains after the actual prompt.
        let outputReserve = max(1, min(maxTokens ?? contextSize, contextSize / 4))
        let promptLimit = contextSize - outputReserve
        try cancellation.check()

        guard let batch = llama_batch_ext_init(context) else { throw LlamaError.contextCreation }
        defer { llama_batch_ext_free(batch) }
        let outputLimit: Int
        let promptPosition: Int
        let format: LlamaOutputFormat
        var output: LlamaOutput
        let session: LlamaChatSession?
        // Release the projector and the image buffers as soon as the prompt is in the KV cache.
        do {
            let prompt = try promptTokens(
                messages, model: loadedModel, vocabulary: vocabulary, threads: threads,
                limit: promptLimit, lastTurnLimit: maxTokens == nil ? contextSize - 1 : promptLimit,
                enableReasoning: enableReasoning, chat: chat, cancellation: cancellation
            )
            session = prompt.session
            outputLimit = maxTokens == nil ? contextSize - prompt.tokens.count : outputReserve
            format = grammar == nil ? prompt.format : .plain
            output = LlamaOutput(format: format, startsInReasoning: grammar == nil && prompt.startsInReasoning)
            switch prompt.tokens {
            case .text(let tokens):
                for start in stride(from: 0, to: tokens.count, by: batchSize) {
                    let end = min(start + batchSize, tokens.count)
                    try decode(
                        tokens[start..<end], batch: batch, context: context,
                        position: start, lastLogit: end == tokens.count, cancellation: cancellation
                    )
                }
                promptPosition = tokens.count
            case .images(let images):
                promptPosition = try images.evaluate(in: context, batchSize: batchSize, cancellation: cancellation)
            }
        }
        if let session {
            for index in 0..<outputLimit {
                try cancellation.check()
                let token = astrolabe_chat_sample(session.pointer, context)
                guard token >= 0 else { throw LlamaError.generationFailed }
                if llama_vocab_is_eog(vocabulary, token) { break }
                let bytes = try tokenBytes(token, vocabulary: vocabulary, includeSpecial: true)
                try session.feed(bytes, token: token, emit: emit)
                if astrolabe_chat_stopped(session.pointer) { break }
                if index + 1 == outputLimit {
                    emit(.delta(.contextLimit))
                    return
                }
                try decode([token][...], batch: batch, context: context, position: promptPosition + index,
                           lastLogit: true, cancellation: cancellation)
            }
            try cancellation.check()
            emit(.message(try session.finish(emit: emit)))
            return
        }

        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else {
            throw LlamaError.contextCreation
        }
        defer { llama_sampler_free(sampler) }
        if let grammar {
            guard let grammarSampler = llama_sampler_init_grammar(vocabulary, grammar, "root") else {
                throw LlamaError.generationFailed
            }
            llama_sampler_chain_add(sampler, grammarSampler)
        }
        llama_sampler_chain_add(sampler, llama_sampler_init_top_k(40))
        llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.9, 1))
        llama_sampler_chain_add(sampler, llama_sampler_init_temp(grammar == nil ? 0.7 : 0.15))
        llama_sampler_chain_add(sampler, llama_sampler_init_dist(LLAMA_DEFAULT_SEED))

        var utf8 = TokenText()
        func publish(_ delta: LlamaDelta) { emit(.delta(delta)) }
        let reasoningBudget = max(1, min(outputReserve, outputLimit) / (enableReasoning ? 2 : 4))
        var reasoningTokens = 0
        var generatedTokens = 0
        while generatedTokens < outputLimit {
            try cancellation.check()
            let token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocabulary, token) { break }
            let piece = try outputBytes(token, vocabulary: vocabulary, format: format)
            output.append(utf8.append(piece)).forEach(publish)
            let position = promptPosition + generatedTokens
            generatedTokens += 1
            if generatedTokens == outputLimit { break }

            var inputs = [token]
            if output.isReasoning {
                reasoningTokens += 1
                if reasoningTokens == reasoningBudget, let end = format.thinkingEnd {
                    // Send the closing delimiter through the model's context so the remaining
                    // token budget is available for the answer.
                    let closing = try tokenize(end, vocabulary: vocabulary, parseSpecial: true, addSpecial: false)
                    if generatedTokens + closing.count < outputLimit {
                        inputs.append(contentsOf: closing)
                        generatedTokens += closing.count
                        closing.forEach { llama_sampler_accept(sampler, $0) }
                        output.append(utf8.finish()).forEach(publish)
                        output.finish().forEach(publish)
                        output.append(end).forEach(publish)
                    }
                }
            }
            try decode(
                inputs[...], batch: batch, context: context,
                position: position, lastLogit: true, cancellation: cancellation
            )
        }
        try cancellation.check()
        output.append(utf8.finish()).forEach(publish)
        output.finish().forEach(publish)
        if maxTokens == nil, generatedTokens == outputLimit {
            emit(.delta(.contextLimit))
        }
    }

    private func loadModel(at url: URL, wantsGPU: Bool, cancellation: GenerationCancellation) throws -> LoadedModel {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            throw LlamaError.missingModel
        }
        let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        _ = Self.backend
        let usesGPU = wantsGPU && llama_supports_gpu_offload()
        if let fileNumber, let cachedModel, cachedModel.url == url,
           cachedModel.fileNumber == fileNumber, cachedModel.usesGPU == usesGPU {
            return cachedModel
        }
        cachedModel = nil
        try checkAvailableMemory()

        var parameters = llama_model_default_params()
        parameters.n_gpu_layers = usesGPU ? -1 : 0
        parameters.progress_callback = { _, pointer in
            guard let pointer else { return true }
            return !Unmanaged<GenerationCancellation>.fromOpaque(pointer).takeUnretainedValue().isCancelled
        }
        parameters.progress_callback_user_data = Unmanaged.passUnretained(cancellation).toOpaque()
        let pointer: OpaquePointer?
        if usesGPU {
            pointer = llama_model_load_from_file(url.path, parameters)
        } else {
            // An empty offload list keeps CPU inference independent of Metal in Shortcuts.
            var noGPU: ggml_backend_dev_t?
            pointer = withUnsafeMutablePointer(to: &noGPU) { devices in
                parameters.devices = devices
                return llama_model_load_from_file(url.path, parameters)
            }
        }
        guard let pointer else {
            try cancellation.check()
            throw LlamaError.modelLoad
        }
        let model = LoadedModel(pointer: pointer, url: url, fileNumber: fileNumber, usesGPU: usesGPU)
        cachedModel = model
        return model
    }

    private func checkAvailableMemory() throws {
        #if os(iOS) && !targetEnvironment(simulator)
        // File-size estimates can overstate physical allocations for mapped GGUF
        // weights. Only refuse here when iOS reports no allocation budget at all.
        guard os_proc_available_memory() > 0 else {
            cachedModel = nil
            throw LlamaError.memoryExhausted
        }
        #endif
    }

    private func decode(
        _ tokens: ArraySlice<llama_token>,
        batch: OpaquePointer,
        context: OpaquePointer,
        position: Int,
        lastLogit: Bool,
        cancellation: GenerationCancellation
    ) throws {
        try cancellation.check()
        llama_batch_ext_clear(batch)
        for (index, token) in tokens.enumerated() {
            let entry = llama_batch_ext_add_token(batch, 0, token)
            var tokenPosition = llama_pos(position + index)
            guard entry >= 0,
                  llama_batch_ext_set_pos(batch, entry, &tokenPosition),
                  llama_batch_ext_set_output_logits(batch, entry, lastLogit && index == tokens.count - 1)
            else { throw LlamaError.generationFailed }
        }
        let status = autoreleasepool { llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) }
        try cancellation.check()
        guard status == 0 else { throw LlamaError.generationFailed }
    }

    private enum PromptTokens {
        case text([llama_token])
        case images(ImagePrompt)

        var count: Int {
            switch self {
            case .text(let tokens): tokens.count
            case .images(let prompt): prompt.tokenCount
            }
        }
    }

    private typealias Prompt = (tokens: PromptTokens, format: LlamaOutputFormat, startsInReasoning: Bool,
                                session: LlamaChatSession?)

    private func promptTokens(
        _ inputMessages: [LlamaMessage],
        model: LoadedModel,
        vocabulary: OpaquePointer,
        threads: Int,
        limit: Int,
        lastTurnLimit: Int,
        enableReasoning: Bool,
        chat: LlamaChatRequest?,
        cancellation: GenerationCancellation
    ) throws -> Prompt {
        // Keep invoked skills with their user turn. They are required instructions,
        // so context fitting can drop old turns but cannot silently shorten them.
        let hasPhotos = inputMessages.contains { $0.attachments.contains { $0.imageURL != nil } }
        let messages = inputMessages.map { message in
            let text = hasPhotos ? VisionInput.escapingMarkers(in: message.content) : message.content
            guard message.role == "user", !message.skills.isEmpty else {
                return LlamaMessage(role: message.role, content: text, attachments: message.attachments)
            }
            let content = SkillPrompt.content(for: text, skills: message.skills, purpose: message.skillPurpose) {
                attachmentLiteral($0, vocabulary: vocabulary)
            }
            return LlamaMessage(role: message.role, content: content, attachments: message.attachments)
        }
        guard let lastUser = messages.lastIndex(where: { $0.role == "user" }) else {
            throw LlamaError.invalidPrompt
        }
        let template = llama_model_chat_template(model.pointer, nil)
        if chat != nil, template == nil, llama_model_chat_template(model.pointer, "tool_use") == nil {
            throw UnsupportedChatTemplate()
        }
        let source = template.map { String(cString: $0) } ?? ""
        let outputFormat = outputFormat(for: source, vocabulary: vocabulary)
        let system = messages.prefix(while: { $0.role == "system" })
        let conversation = messages[system.endIndex...lastUser]
        let attachmentByteBudget = min(8192, limit * 2)
        let photos = conversation.flatMap(\.attachments).filter { $0.imageURL != nil }
        let vision = photos.isEmpty ? nil : try VisionInput(
            photos: photos, model: model.pointer, useGPU: model.usesGPU, threads: threads, cancellation: cancellation
        )
        func encode(_ history: [LlamaMessage]) throws -> Prompt {
            try cancellation.check()
            if let chat {
                var turns = [LlamaChatMessage(role: "system", content: chat.instructions)]
                turns += history.map { LlamaChatMessage(role: $0.role, content: $0.content) }
                turns += chat.history.map { turn in
                    guard turn.role == "tool" else { return turn }
                    return LlamaChatMessage(role: "tool", content: attachmentLiteral(turn.content, vocabulary: vocabulary),
                                            name: turn.name, callID: turn.callID)
                }
                let session = try LlamaChatSession(model: model.pointer, messages: turns, tools: chat.toolsJSON,
                                                   enableReasoning: chat.enableReasoning)
                if let vision {
                    return (.images(try session.imagePrompt(vision)), .plain, false, session)
                }
                return (.text(try session.tokens()), .plain, false, session)
            }
            let formatted = try format(
                history, template: template, source: source,
                outputFormat: outputFormat, enableReasoning: enableReasoning
            )
            let tokens: PromptTokens
            if let vision {
                tokens = .images(try vision.tokenize(formatted.text, parseSpecial: formatted.usesTemplate))
            } else {
                tokens = .text(try tokenize(formatted.text, vocabulary: vocabulary, parseSpecial: formatted.usesTemplate))
            }
            let tail = formatted.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let startsInReasoning = outputFormat == .think && tail.hasSuffix("<think>")
                || outputFormat == .gemma4 && tail.hasSuffix("<|channel>thought")
            return (tokens, outputFormat, startsInReasoning, nil)
        }

        func fitFullContext(
            in history: [LlamaMessage], fullByteCount: Int, canShrink: Bool
        ) throws -> Prompt? {
            var regularBudget = attachmentByteBudget
            var lower = min(fullByteCount, limit * 2)

            func encodeAttachments(fullBudget: Int) throws -> Prompt {
                try encode(attachmentPrompt(
                    in: history, excerptByteBudget: regularBudget, fullContextByteBudget: fullBudget,
                    vocabulary: vocabulary
                ))
            }

            var best = try encodeAttachments(fullBudget: lower)
            var upper = fullByteCount
            if best.tokens.count > limit {
                guard canShrink else { return nil }
                while best.tokens.count > limit && (regularBudget > 0 || lower > 0) {
                    regularBudget /= 2
                    lower /= 2
                    best = try encodeAttachments(fullBudget: lower)
                }
                guard best.tokens.count <= limit else { return nil }
            }

            // Probe progressively so a small context never requires tokenizing an entire large page.
            while lower < upper {
                let probe = lower + min(max(1, lower), upper - lower)
                let candidate = try encodeAttachments(fullBudget: probe)
                guard candidate.tokens.count <= limit else {
                    upper = probe - 1
                    break
                }
                lower = probe
                best = candidate
            }
            while lower < upper {
                let probe = lower + (upper - lower + 1) / 2
                let candidate = try encodeAttachments(fullBudget: probe)
                if candidate.tokens.count <= limit {
                    lower = probe
                    best = candidate
                } else {
                    upper = probe - 1
                }
            }
            return best
        }

        var firstTurn = conversation.startIndex
        while true {
            var history = Array(system) + conversation[firstTurn...]
            // A follow-up must keep the actual photos even when their original turn is pruned.
            if !photos.isEmpty && !history.contains(where: { $0.attachments.contains { $0.imageURL != nil } }) {
                let turn = history[system.count]
                history[system.count] = LlamaMessage(
                    role: turn.role, content: turn.content, attachments: photos + turn.attachments
                )
            }
            let isLastTurn = firstTurn == lastUser
            let completeHistory = chat?.hasTelegramHistory == true
            let hasAttachments = history.contains { $0.role == "user" && !$0.attachments.isEmpty }
            let fullByteCount = history.filter { $0.role == "user" }.flatMap(\.attachments)
                .filter(\.usesFullContext).reduce(0) { $0 + ($1.text?.utf8.count ?? 0) }
            if completeHistory || history.last?.attachments.contains(where: \.requiresCompleteText) == true {
                let prompt = try encode(attachmentPrompt(in: history, excerptByteBudget: attachmentByteBudget,
                                                         fullContextByteBudget: fullByteCount, vocabulary: vocabulary))
                if prompt.tokens.count <= limit { return prompt }
                if isLastTurn { throw LlamaError.telegramHistoryTooLong }
            } else if fullByteCount > 0,
               let prompt = try fitFullContext(in: history, fullByteCount: fullByteCount, canShrink: isLastTurn) {
                return prompt
            }
            if hasAttachments && isLastTurn {
                if fullByteCount == 0 {
                    var excerptBytes = attachmentByteBudget
                    while true {
                        let prompt = try encode(attachmentPrompt(in: history, excerptByteBudget: excerptBytes, vocabulary: vocabulary))
                        if prompt.tokens.count <= limit { return prompt }
                        guard excerptBytes > 0 else { break }
                        excerptBytes /= 2
                    }
                }

                if vision != nil { throw LlamaError.promptTooLong }
                // Keep the original request when even the attachment descriptions take too much room.
                let original = conversation[lastUser]
                let content = original.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "Содержимое вложений не помещается в контекст."
                    : original.content
                let prompt = try encode(Array(system) + [LlamaMessage(role: "user", content: content)])
                if prompt.tokens.count <= lastTurnLimit { return prompt }
                throw LlamaError.promptTooLong
            }

            if fullByteCount == 0 {
                let prompt = try encode(hasAttachments
                    ? attachmentPrompt(in: history, excerptByteBudget: attachmentByteBudget, vocabulary: vocabulary)
                    : history)
                if prompt.tokens.count <= (isLastTurn ? lastTurnLimit : limit) { return prompt }
            }
            let nextUser = conversation[(firstTurn + 1)...].firstIndex(where: { $0.role == "user" })
            guard let nextUser else { throw LlamaError.promptTooLong }
            firstTurn = nextUser
        }
    }

    private func attachmentPrompt(
        in messages: [LlamaMessage],
        excerptByteBudget: Int,
        fullContextByteBudget: Int = 0,
        vocabulary: OpaquePointer
    ) -> [LlamaMessage] {
        let attachments = messages.filter { $0.role == "user" }.flatMap(\.attachments)
        let readable = attachments.filter { $0.imageURL == nil && !$0.usesFullContext && $0.text?.isEmpty == false }
        let fullSizes = attachments.filter(\.usesFullContext).compactMap { $0.text?.utf8.count }.sorted()
        var remaining = fullContextByteBudget
        var fullBytes = fullContextByteBudget
        for (index, size) in fullSizes.enumerated() {
            let share = remaining / (fullSizes.count - index)
            if size > share {
                fullBytes = share
                break
            }
            remaining -= size
        }
        let toolCount = readable.filter(\.isToolResult).count
        let attachmentCount = readable.count - toolCount
        let toolBudget = if toolCount == 0 { 0 }
            else if attachmentCount == 0 { excerptByteBudget }
            else { excerptByteBudget / 2 }
        let excerptBytes = (excerptByteBudget - toolBudget) / max(1, attachmentCount)
        let toolBytes = toolBudget / max(1, toolCount)
        return messages.map { message in
            guard message.role == "user", !message.attachments.isEmpty else { return message }
            let details = message.attachments.filter { $0.imageURL == nil }.map { attachment in
                let filename = utf8Prefix(attachment.name, byteLimit: 160)
                    .components(separatedBy: .newlines).joined(separator: " ")
                let name = attachmentLiteral(filename, vocabulary: vocabulary)
                let text = attachment.text ?? ""
                guard !text.isEmpty else {
                    return "Вложение «\(name)»: содержимое не предоставлено."
                }
                let byteLimit = if attachment.usesFullContext { fullBytes }
                    else if attachment.isToolResult { toolBytes }
                    else { excerptBytes }
                let prefix = utf8Prefix(text, byteLimit: byteLimit)
                let excerpt = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
                if attachment.isToolResult {
                    let literal = attachmentLiteral(excerpt, vocabulary: vocabulary)
                    let notice = attachment.usesFullContext && prefix.utf8.count < text.utf8.count
                        ? "\n[Only part of the full text fits in the model context.]" : ""
                    return literal.isEmpty ? "Tool output (\(name)) is unavailable in this context."
                        : "Tool output (\(name)):\n\(literal)\(notice)"
                }
                guard !excerpt.isEmpty else {
                    return "Вложение «\(name)»: текст не помещается в отведённый контекст."
                }
                let header = attachment.wasTruncated || prefix.utf8.count < text.utf8.count
                    ? "Сокращённый фрагмент из вложения" : "Фрагмент из вложения"
                let literal = attachmentLiteral(excerpt, vocabulary: vocabulary)
                return "\(header) «\(name)»:\n\(literal)\nКонец фрагмента."
            }
            let content = message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Обработай вложения."
                : message.content
            let markers = message.attachments.filter { $0.imageURL != nil }.map { _ in VisionInput.marker }
            let sections = message.attachments.contains(where: \.isToolResult)
                ? details + [content] : [content] + details
            return LlamaMessage(role: message.role, content: (markers + sections).joined(separator: "\n\n"))
        }
    }

    private func attachmentLiteral(_ text: String, vocabulary: OpaquePointer) -> String {
        var literal = VisionInput.escapingMarkers(in: text)
        guard literal.contains("<") || literal.contains("["),
              let tokens = try? tokenize(literal, vocabulary: vocabulary, parseSpecial: true, addSpecial: false)
        else { return literal }
        let special = LLAMA_TOKEN_ATTR_CONTROL.rawValue | LLAMA_TOKEN_ATTR_USER_DEFINED.rawValue
        for token in Set(tokens) where (llama_vocab_get_attr(vocabulary, token).rawValue & special) != 0 {
            guard let bytes = llama_vocab_get_text(vocabulary, token) else { continue }
            let marker = String(cString: bytes)
            guard marker.hasPrefix("<") && marker.hasSuffix(">") || marker.hasPrefix("[") && marker.hasSuffix("]")
            else { continue }
            // Break the exact special-token spelling while keeping the excerpt legible.
            let escaped = String(marker.prefix(1)) + "\u{2060}" + marker.dropFirst()
            literal = literal.replacingOccurrences(of: marker, with: escaped)
        }
        return literal
    }

    private func utf8Prefix(_ text: String, byteLimit: Int) -> String {
        let bytes = text.utf8
        if bytes.count <= byteLimit { return text }
        var end = bytes.index(bytes.startIndex, offsetBy: byteLimit, limitedBy: bytes.endIndex) ?? bytes.endIndex
        while end < bytes.endIndex, bytes[end] & 0xC0 == 0x80 {
            bytes.formIndex(before: &end)
        }
        return String(decoding: bytes[..<end], as: UTF8.self)
    }

    private func format(
        _ messages: [LlamaMessage],
        template: UnsafePointer<CChar>?,
        source: String,
        outputFormat: LlamaOutputFormat,
        enableReasoning: Bool
    ) throws -> (text: String, usesTemplate: Bool) {
        if outputFormat == .gemma4 {
            let system = messages.prefix(while: { $0.role == "system" })
            var prompt = ""
            if enableReasoning || !system.isEmpty {
                prompt = "<|turn>system\n"
                if enableReasoning { prompt += "<|think|>\n" }
                prompt += system.map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .joined(separator: "\n\n")
                prompt += "<turn|>\n"
            }
            for message in messages.dropFirst(system.count) {
                let role = message.role == "assistant" ? "model" : message.role
                let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
                prompt += "<|turn>\(role)\n\(text)<turn|>\n"
            }
            return (prompt + "<|turn>model\n", true)
        }

        if let template {
            var chat: [llama_chat_message] = []
            defer {
                for message in chat {
                    free(UnsafeMutablePointer(mutating: message.role))
                    free(UnsafeMutablePointer(mutating: message.content))
                }
            }
            for message in messages {
                guard let role = strdup(message.role) else { throw LlamaError.contextCreation }
                guard let text = strdup(message.content.replacingOccurrences(of: "\0", with: "\u{fffd}")) else {
                    free(role)
                    throw LlamaError.contextCreation
                }
                chat.append(llama_chat_message(role: UnsafePointer(role), content: UnsafePointer(text)))
            }
            let length = llama_chat_apply_template(template, chat, chat.count, true, nil, 0)
            if length > 0 && length < Int32.max {
                var text = [CChar](repeating: 0, count: Int(length) + 1)
                if llama_chat_apply_template(template, chat, chat.count, true, &text, Int32(text.count)) == length {
                    let decoded = String(decoding: text.prefix(Int(length)).map(UInt8.init(bitPattern:)), as: UTF8.self)
                    return (seedReasoning(decoded, source: source, outputFormat: outputFormat, enabled: enableReasoning), true)
                }
            }
        }
        let plainText = messages.map { "\($0.role.capitalized): \($0.content)" }.joined(separator: "\n\n")
        return (plainText + "\n\nAssistant:", false)
    }

    private func seedReasoning(
        _ prompt: String, source: String, outputFormat: LlamaOutputFormat, enabled: Bool
    ) -> String {
        guard outputFormat == .think else { return prompt }
        if prompt.hasSuffix("<|im_start|>assistant\n"), source.contains("enable_thinking") {
            return prompt + (enabled ? "<think>\n" : "<think>\n\n</think>\n\n")
        }
        if prompt.hasSuffix("<｜Assistant｜>") {
            if enabled && (source.contains("enable_thinking") || source.contains("<｜Assistant｜><think>")) {
                return prompt + "<think>\n"
            }
            if !enabled && source.contains("enable_thinking") {
                return prompt + "<think></think>"
            }
        }
        return prompt
    }

    private func outputFormat(for source: String, vocabulary: OpaquePointer) -> LlamaOutputFormat {
        if source.contains("<|turn>"), source.contains("<turn|>") {
            return .gemma4
        }
        if source.contains("<think>"), source.contains("</think>") {
            return .think
        }
        let tagAttributes = LLAMA_TOKEN_ATTR_CONTROL.rawValue | LLAMA_TOKEN_ATTR_USER_DEFINED.rawValue
        let hasTags = ["<think>", "</think>"].allSatisfy { tag in
            var token: llama_token = 0
            let count = llama_tokenize(vocabulary, tag, Int32(tag.utf8.count), &token, 1, false, true)
            return count == 1 && (llama_vocab_get_attr(vocabulary, token).rawValue & tagAttributes) != 0
        }
        return hasTags ? .think : .plain
    }

    private func tokenize(
        _ text: String, vocabulary: OpaquePointer, parseSpecial: Bool, addSpecial: Bool = true
    ) throws -> [llama_token] {
        guard let length = Int32(exactly: text.utf8.count) else { throw LlamaError.promptTooLong }
        return try text.withCString { string in
            let size = llama_tokenize(vocabulary, string, length, nil, 0, addSpecial, parseSpecial)
            guard size < 0 && size != Int32.min else { throw LlamaError.invalidPrompt }
            var tokens = [llama_token](repeating: 0, count: Int(-size))
            let count = llama_tokenize(vocabulary, string, length, &tokens, -size, addSpecial, parseSpecial)
            guard count > 0 else { throw LlamaError.invalidPrompt }
            tokens.removeLast(tokens.count - Int(count))
            return tokens
        }
    }

    private func outputBytes(
        _ token: llama_token, vocabulary: OpaquePointer, format: LlamaOutputFormat
    ) throws -> [UInt8] {
        let visible = try tokenBytes(token, vocabulary: vocabulary, includeSpecial: false)
        guard visible.isEmpty, format != .plain else { return visible }
        let special = try tokenBytes(token, vocabulary: vocabulary, includeSpecial: true)
        return format.includesControlToken(String(decoding: special, as: UTF8.self)) ? special : []
    }

    private func tokenBytes(
        _ token: llama_token, vocabulary: OpaquePointer, includeSpecial: Bool
    ) throws -> [UInt8] {
        var bytes = [CChar](repeating: 0, count: 32)
        var count = llama_token_to_piece(vocabulary, token, &bytes, Int32(bytes.count), 0, includeSpecial)
        if count < 0 && count != Int32.min {
            bytes = [CChar](repeating: 0, count: Int(-count))
            count = llama_token_to_piece(vocabulary, token, &bytes, Int32(bytes.count), 0, includeSpecial)
        }
        guard count >= 0 else { throw LlamaError.generationFailed }
        return bytes.prefix(Int(count)).map(UInt8.init(bitPattern:))
    }
}

private final class LoadedModel {
    let pointer: OpaquePointer
    let url: URL
    let fileNumber: UInt64?
    let usesGPU: Bool

    init(pointer: OpaquePointer, url: URL, fileNumber: UInt64?, usesGPU: Bool) {
        self.pointer = pointer
        self.url = url
        self.fileNumber = fileNumber
        self.usesGPU = usesGPU
    }

    deinit { llama_model_free(pointer) }
}

final class GenerationCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() { lock.withLock { cancelled = true } }

    func check() throws {
        if isCancelled { throw CancellationError() }
    }
}

private struct TokenText {
    private var pending: [UInt8] = []

    mutating func append(_ bytes: [UInt8]) -> String {
        pending.append(contentsOf: bytes)
        guard let lastLead = pending.lastIndex(where: { $0 & 0xC0 != 0x80 }) else {
            return finish()
        }
        let expectedLength: Int
        switch pending[lastLead] {
        case 0xC2...0xDF: expectedLength = 2
        case 0xE0...0xEF: expectedLength = 3
        case 0xF0...0xF4: expectedLength = 4
        default: expectedLength = 1
        }
        guard pending.count - lastLead < expectedLength else { return finish() }
        let text = String(decoding: pending[..<lastLead], as: UTF8.self)
        pending.removeFirst(lastLead)
        return text
    }

    mutating func finish() -> String {
        defer { pending.removeAll(keepingCapacity: true) }
        return String(decoding: pending, as: UTF8.self)
    }
}
