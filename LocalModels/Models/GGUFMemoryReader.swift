import Darwin
import Foundation

actor GGUFMemoryReader {
    static let shared = GGUFMemoryReader()
    static let maximumHeaderBytes = 32 * 1_048_576

    private struct Entry {
        let installedAt: Date
        let fileSize: Int64
        let metadata: ModelMemoryMetadata?
    }

    private var cache: [String: Entry] = [:]

    func metadata(for model: InstalledModel) -> ModelMemoryMetadata? {
        if let entry = cache[model.id],
           entry.installedAt == model.installedAt, entry.fileSize == model.size {
            return entry.metadata
        }

        guard !Task.isCancelled else { return nil }
        var result = Self.metadata(at: ModelLibrary.fileURL(for: model))
        if result?.toolSupport != .declared, result?.toolSupport != .unsupported,
           let persisted = model.toolSupport, persisted != .unknown {
            var metadata = result ?? ModelMemoryMetadata()
            metadata.toolSupport = persisted
            result = metadata
        }
        if cache.count >= 128 { cache.removeAll(keepingCapacity: true) }
        cache[model.id] = Entry(installedAt: model.installedAt, fileSize: model.size, metadata: result)
        return result
    }

    nonisolated static func metadata(at url: URL) -> ModelMemoryMetadata? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let length = try? file.seekToEnd(), length > 0 else { return nil }
        let count = Int(min(length, UInt64(maximumHeaderBytes)))
        guard let address = mmap(nil, count, PROT_READ, MAP_PRIVATE, file.fileDescriptor, 0),
              address != MAP_FAILED else { return nil }
        defer { munmap(address, count) }
        // The metadata cursor reads lengths and skips vocabulary data. It stops before the tensor table.
        return metadata(in: Data(bytesNoCopy: address, count: count, deallocator: .none))
    }

    nonisolated static func metadata(in header: Data) -> ModelMemoryMetadata? {
        headerMetadata(in: header).metadata
    }

    nonisolated static func headerMetadata(in header: Data) -> (metadata: ModelMemoryMetadata?, isComplete: Bool) {
        var reader = GGUFHeaderReader(data: header)
        return reader.metadata()
    }
}

private struct GGUFHeaderReader {
    private enum ValueType: UInt32 {
        case uint8, int8, uint16, int16, uint32, int32, float32, bool, string, array, uint64, int64, float64

        var byteWidth: Int? {
            switch self {
            case .uint8, .int8, .bool: 1
            case .uint16, .int16: 2
            case .uint32, .int32, .float32: 4
            case .uint64, .int64, .float64: 8
            case .string, .array: nil
            }
        }
    }

    private static let numericFields: Set<String> = [
        "context_length", "block_count", "embedding_length", "attention.head_count",
        "attention.head_count_kv", "attention.key_length", "attention.key_length_swa",
        "attention.value_length", "attention.value_length_swa", "attention.shared_kv_layers",
        "attention.sliding_window", "attention.sliding_window_pattern",
        "attention.recurrent_layers", "nextn_predict_layers", "full_attention_interval",
        "ssm.conv_kernel", "ssm.inner_size", "ssm.state_size", "ssm.group_count"
    ]
    private static let layerFields: Set<String> = [
        "gemma4.attention.head_count_kv", "gemma4.attention.sliding_window_pattern",
        "qwen35.attention.head_count", "qwen35.attention.head_count_kv", "qwen35.attention.recurrent_layers",
        "qwen35moe.attention.head_count", "qwen35moe.attention.head_count_kv", "qwen35moe.attention.recurrent_layers"
    ]
    private static let chatTemplateKey = "tokenizer.chat_template"

    let data: Data
    private var offset = 0
    private var bigEndian = false

    init(data: Data) {
        self.data = data
    }

    mutating func metadata() -> (metadata: ModelMemoryMetadata?, isComplete: Bool) {
        guard data.starts(with: [0x47, 0x47, 0x55, 0x46]), advance(4),
              let version = read(UInt32.self) else { return (nil, false) }
        guard version == 2 || version == 3 || version == 0x03000000 else { return (nil, false) }
        bigEndian = version == 0x03000000
        guard read(UInt64.self) != nil, let count = read(UInt64.self) else { return (nil, false) }

        var architecture: String?
        var modelType: String?
        var templateDeclaresTools = false
        var remainingTemplateBytes = 256 * 1_024
        var values: [String: Int] = [:]
        var layerValues: [String: [Int]] = [:]
        var invalidNumericFields: Set<String> = []
        var parsed: UInt64 = 0
        for _ in 0..<min(count, 4096) {
            guard let key = string(limit: 512), let type = valueType() else { break }
            if type == .string, (key == "general.architecture" || key == "general.type") {
                guard let value = string(limit: 256) else { break }
                if key == "general.architecture" { architecture = value }
                else { modelType = value }
            } else if type == .string, !templateDeclaresTools, remainingTemplateBytes > 0,
                      (key == Self.chatTemplateKey || key.hasPrefix(Self.chatTemplateKey + ".")) {
                let start = offset
                if let template = string(limit: min(HubToolMetadata.maximumTemplateBytes, remainingTemplateBytes)) {
                    remainingTemplateBytes -= template.utf8.count
                    templateDeclaresTools = HubToolMetadata.hasToolCallingTemplate(template)
                } else {
                    offset = start
                    if !skip(type) { break }
                }
            } else if let dot = key.firstIndex(of: "."),
                      Self.numericFields.contains(String(key[key.index(after: dot)...])) {
                let start = offset
                if let numbers = numericValue(type, keepArray: Self.layerFields.contains(key)) {
                    values[key] = numbers.maximum
                    layerValues[key] = numbers.elements
                } else {
                    invalidNumericFields.insert(key)
                    offset = start
                    if !skip(type) { break }
                }
            } else if !skip(type) {
                break
            }
            parsed += 1
        }

        let isComplete = parsed == count
        guard architecture != nil || modelType != nil || templateDeclaresTools else { return (nil, isComplete) }
        func value(_ key: String) -> Int? {
            guard let architecture else { return nil }
            return values["\(architecture).\(key)"]
        }
        func maximum(_ regular: String, _ sliding: String) -> Int? {
            [value(regular), value(sliding)].compactMap { $0 }.max()
        }
        let metadata = ModelMemoryMetadata(
            architecture: architecture,
            contextLength: value("context_length"),
            blockCount: value("block_count"),
            attentionHeadCount: value("attention.head_count"),
            keyValueHeadCount: value("attention.head_count_kv"),
            embeddingLength: value("embedding_length"),
            keyHeadDimension: maximum("attention.key_length", "attention.key_length_swa"),
            valueHeadDimension: maximum("attention.value_length", "attention.value_length_swa"),
            slidingWindowAttention: architecture == "gemma4" ? Self.gemmaAttention(values: values, perLayer: layerValues) : nil,
            qwenHybridAttention: architecture.flatMap {
                Self.qwenAttention(architecture: $0, values: values, perLayer: layerValues,
                                   invalidFields: invalidNumericFields, isComplete: isComplete)
            },
            supportsTextGeneration: modelType == "adapter" ? false : nil,
            toolSupport: modelType == "adapter" ? .unsupported : (templateDeclaresTools ? .declared : .unknown)
        )
        return (metadata, isComplete)
    }

    private static func qwenAttention(
        architecture: String, values: [String: Int], perLayer: [String: [Int]],
        invalidFields: Set<String>, isComplete: Bool
    ) -> ModelMemoryMetadata.QwenHybridAttention? {
        guard ModelMemoryMetadata.qwenHybridArchitectures.contains(architecture) else { return nil }
        let prefix = architecture + "."
        guard !invalidFields.contains(where: { $0.hasPrefix(prefix) }) else { return nil }
        func value(_ key: String) -> Int? { values[prefix + key] }
        guard let blocks = value("block_count"), (1...512).contains(blocks),
              let draftLayers = value("nextn_predict_layers") ?? (isComplete ? 0 : nil),
              (0..<blocks).contains(draftLayers),
              let kernel = value("ssm.conv_kernel"), let inner = value("ssm.inner_size"),
              let state = value("ssm.state_size"), let groups = value("ssm.group_count") else { return nil }
        guard isComplete || (value("attention.key_length") != nil && value("attention.value_length") != nil) else { return nil }

        let recurrentLayers: [Bool]
        if let recurrent = value("attention.recurrent_layers") {
            let pattern = perLayer[prefix + "attention.recurrent_layers"] ?? Array(repeating: recurrent, count: blocks)
            guard pattern.count == blocks, pattern.allSatisfy({ $0 == 0 || $0 == 1 }) else { return nil }
            recurrentLayers = pattern.map { $0 == 1 }
        } else {
            // llama.cpp defaults to full attention on every fourth trunk layer.
            // A partial header could still contain an explicit recurrent layer map later on.
            guard isComplete else { return nil }
            let interval = value("full_attention_interval") ?? 4
            guard interval > 0 else { return nil }
            recurrentLayers = (0..<blocks).map { $0 < blocks - draftLayers && ($0 + 1) % interval != 0 }
        }

        let headsField = value("attention.head_count_kv") != nil ? "attention.head_count_kv" : "attention.head_count"
        guard isComplete || headsField == "attention.head_count_kv",
              let heads = value(headsField) else { return nil }
        let keyValueHeads = perLayer[prefix + headsField] ?? Array(repeating: heads, count: blocks)
        guard keyValueHeads.count == blocks else { return nil }
        return ModelMemoryMetadata.QwenHybridAttention(
            draftLayerCount: draftLayers, recurrentLayers: recurrentLayers, keyValueHeads: keyValueHeads,
            convolutionKernel: kernel, innerSize: inner, stateSize: state, groupCount: groups
        )
    }

    private static func gemmaAttention(
        values: [String: Int], perLayer: [String: [Int]]
    ) -> ModelMemoryMetadata.SlidingWindowAttention? {
        guard let window = values["gemma4.attention.sliding_window"],
              let blocks = values["gemma4.block_count"], (1...512).contains(blocks),
              let pattern = perLayer["gemma4.attention.sliding_window_pattern"], pattern.count == blocks,
              pattern.allSatisfy({ $0 == 0 || $0 == 1 }),
              let headCount = values["gemma4.attention.head_count_kv"],
              let key = values["gemma4.attention.key_length"], let value = values["gemma4.attention.value_length"],
              let slidingKey = values["gemma4.attention.key_length_swa"], let slidingValue = values["gemma4.attention.value_length_swa"]
        else { return nil }
        return ModelMemoryMetadata.SlidingWindowAttention(
            windowSize: window,
            sharedLayerCount: values["gemma4.attention.shared_kv_layers"] ?? 0,
            slidingLayers: pattern.map { $0 == 1 },
            keyValueHeads: perLayer["gemma4.attention.head_count_kv"] ?? Array(repeating: headCount, count: blocks),
            keyDimension: key,
            valueDimension: value,
            slidingKeyDimension: slidingKey,
            slidingValueDimension: slidingValue
        )
    }

    private mutating func numericValue(_ type: ValueType, keepArray: Bool) -> (maximum: Int, elements: [Int]?)? {
        if type != .array {
            return nonnegativeInteger(type).map { ($0, nil) }
        }
        guard let elementType = valueType(),
              let count = read(UInt64.self), (1...512).contains(count) else { return nil }
        var maximum = 0
        var elements: [Int] = []
        for _ in 0..<count {
            guard let value = nonnegativeInteger(elementType) else { return nil }
            maximum = max(maximum, value)
            if keepArray { elements.append(value) }
        }
        return (maximum, keepArray ? elements : nil)
    }

    private mutating func nonnegativeInteger(_ type: ValueType) -> Int? {
        let value: Int? = switch type {
        case .uint8: read(UInt8.self).flatMap(Int.init(exactly:))
        case .uint16: read(UInt16.self).flatMap(Int.init(exactly:))
        case .uint32: read(UInt32.self).flatMap(Int.init(exactly:))
        case .uint64: read(UInt64.self).flatMap(Int.init(exactly:))
        case .int8: read(Int8.self).flatMap(Int.init(exactly:))
        case .int16: read(Int16.self).flatMap(Int.init(exactly:))
        case .int32: read(Int32.self).flatMap(Int.init(exactly:))
        case .int64: read(Int64.self).flatMap(Int.init(exactly:))
        case .bool: read(UInt8.self).flatMap { $0 <= 1 ? Int($0) : nil }
        default: nil
        }
        guard let value, value >= 0 else { return nil }
        return value
    }

    private mutating func skip(_ type: ValueType, depth: Int = 0) -> Bool {
        if let size = type.byteWidth { return advance(size) }
        if type == .string {
            guard let length = read(UInt64.self).flatMap(Int.init(exactly:)) else { return false }
            return advance(length)
        }
        guard depth < 4, let elementType = valueType(), let count = read(UInt64.self) else { return false }
        if let size = elementType.byteWidth {
            guard count <= UInt64((data.count - offset) / size) else { return false }
            return advance(Int(count) * size)
        }
        guard count <= UInt64((data.count - offset) / 8) else { return false }
        for _ in 0..<count {
            if !skip(elementType, depth: depth + 1) { return false }
        }
        return true
    }

    private mutating func valueType() -> ValueType? {
        read(UInt32.self).flatMap(ValueType.init(rawValue:))
    }

    private mutating func string(limit: Int) -> String? {
        guard let length = read(UInt64.self).flatMap(Int.init(exactly:)), length <= limit else { return nil }
        let start = offset
        guard advance(length) else { return nil }
        let range = (data.startIndex + start)..<(data.startIndex + offset)
        return String(bytes: data[range], encoding: .utf8)
    }

    private mutating func read<T: FixedWidthInteger>(_ type: T.Type) -> T? {
        let start = offset
        guard advance(MemoryLayout<T>.size) else { return nil }
        let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: start, as: type) }
        return bigEndian ? T(bigEndian: value) : T(littleEndian: value)
    }

    @discardableResult
    private mutating func advance(_ length: Int) -> Bool {
        guard length >= 0, length <= data.count - offset else { return false }
        offset += length
        return true
    }
}
