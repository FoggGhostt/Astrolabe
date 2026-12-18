import Darwin
import Foundation
import os

struct DeviceMemoryProfile: Sendable {
    let name: String
    let physicalBytes: Int64
    let availableBytes: Int64?
    let processLimitBytes: Int64?
    let isSimulator: Bool

    static var current: Self {
        let process = ProcessInfo.processInfo
        let physicalBytes = Int64(clamping: process.physicalMemory)

        #if targetEnvironment(simulator)
        let identifier = process.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? machineIdentifier()
        return Self(
            name: deviceName(for: identifier), physicalBytes: physicalBytes,
            availableBytes: nil, processLimitBytes: nil, isSimulator: true
        )
        #elseif os(iOS)
        let footprint = processFootprint()
        let availableBytes = Int64(clamping: os_proc_available_memory())
        // iOS reports the remaining allocation budget. Add the current footprint
        // to estimate the full process limit with the app's signed capabilities.
        let processLimitBytes = footprint.flatMap { estimateProcessLimit(footprint: $0, available: availableBytes) }
        return Self(
            name: deviceName(for: machineIdentifier()), physicalBytes: physicalBytes,
            availableBytes: availableBytes, processLimitBytes: processLimitBytes, isSimulator: false
        )
        #else
        return Self(
            name: deviceName(for: machineIdentifier()), physicalBytes: physicalBytes,
            availableBytes: nil, processLimitBytes: nil, isSimulator: false
        )
        #endif
    }

    #if os(iOS) && !targetEnvironment(simulator)
    private static func processFootprint() -> Int64? {
        var information = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &information) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS, information.phys_footprint > 0 else { return nil }
        return Int64(exactly: information.phys_footprint)
    }

    private static func estimateProcessLimit(footprint: Int64, available: Int64) -> Int64? {
        guard available > 0 else { return nil }
        let (limit, overflow) = footprint.addingReportingOverflow(available)
        return overflow ? nil : limit
    }
    #endif

    static func deviceName(for identifier: String?) -> String {
        guard let identifier, !identifier.isEmpty else { return "iPhone" }
        return deviceNames[identifier] ?? identifier
    }

    private static func machineIdentifier() -> String? {
        var information = utsname()
        guard uname(&information) == 0 else { return nil }
        return withUnsafeBytes(of: information.machine) { bytes in
            let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
            return String(decoding: bytes[..<end], as: UTF8.self)
        }
    }

    // Product identifiers from the iPhone profiles shipped in Xcode.
    private static let deviceNames: [String: String] = [
        "iPhone12,8": "iPhone SE (2-го поколения)",
        "iPhone13,1": "iPhone 12 mini",
        "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro",
        "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone14,2": "iPhone 13 Pro",
        "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,4": "iPhone 13 mini",
        "iPhone14,5": "iPhone 13",
        "iPhone14,6": "iPhone SE (3-го поколения)",
        "iPhone14,7": "iPhone 14",
        "iPhone14,8": "iPhone 14 Plus",
        "iPhone15,2": "iPhone 14 Pro",
        "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone15,4": "iPhone 15",
        "iPhone15,5": "iPhone 15 Plus",
        "iPhone16,1": "iPhone 15 Pro",
        "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,1": "iPhone 16 Pro",
        "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,3": "iPhone 16",
        "iPhone17,4": "iPhone 16 Plus",
        "iPhone17,5": "iPhone 16e",
        "iPhone18,1": "iPhone 17 Pro",
        "iPhone18,2": "iPhone 17 Pro Max",
        "iPhone18,3": "iPhone 17",
        "iPhone18,4": "iPhone Air",
        "iPhone18,5": "iPhone 17e",
        "iPhone19,2": "iPhone 18 Pro",
        "iPhone19,3": "iPhone 18 Pro Max",
        "iPhone19,4": "iPhone Duo",
        "iPhone19,7": "iPhone 18 Pro Max"
    ]
}

struct ModelMemoryMetadata: Equatable, Sendable {
    struct SlidingWindowAttention: Equatable, Sendable {
        let windowSize: Int
        let sharedLayerCount: Int
        let slidingLayers: [Bool]
        let keyValueHeads: [Int]
        let keyDimension: Int
        let valueDimension: Int
        let slidingKeyDimension: Int
        let slidingValueDimension: Int
    }

    struct QwenHybridAttention: Equatable, Sendable {
        let draftLayerCount: Int
        let recurrentLayers: [Bool]
        let keyValueHeads: [Int]
        let convolutionKernel: Int
        let innerSize: Int
        let stateSize: Int
        let groupCount: Int
    }

    static let qwenHybridArchitectures: Set<String> = ["qwen35", "qwen35moe"]

    var architecture: String? = nil
    var contextLength: Int? = nil
    var blockCount: Int? = nil
    var attentionHeadCount: Int? = nil
    var keyValueHeadCount: Int? = nil
    var embeddingLength: Int? = nil
    var keyHeadDimension: Int? = nil
    var valueHeadDimension: Int? = nil
    var slidingWindowAttention: SlidingWindowAttention? = nil
    var qwenHybridAttention: QwenHybridAttention? = nil
    var supportsTextGeneration: Bool? = nil
    var toolSupport: HubToolSupport = .unknown
}

enum ModelCompatibilityStatus: Equatable, Sendable {
    case likelyFits
    case borderline
    case insufficient
    case unsupported
    case unknown
}

struct ModelCompatibility: Equatable, Sendable {
    let estimatedBytes: Int64?
    let status: ModelCompatibilityStatus

    private static let mebibyte: Int64 = 1_048_576
    private static let nonGeneratingArchitectures: Set<String> = [
        "bert", "nomic-bert", "jina-bert-v2", "jina-bert-v3", "modern-bert",
        "modernbert", "t5", "t5encoder", "clip"
    ]

    static func evaluate(
        fileBytes: Int64?,
        metadata: ModelMemoryMetadata? = nil,
        device: DeviceMemoryProfile = .current
    ) -> Self {
        let isNonGenerating = metadata?.architecture.map { nonGeneratingArchitectures.contains($0.lowercased()) } ?? false
        if metadata?.supportsTextGeneration == false || isNonGenerating {
            return Self(estimatedBytes: nil, status: .unsupported)
        }
        guard let fileBytes, fileBytes > 0 else { return Self(estimatedBytes: nil, status: .unknown) }

        guard let cacheBytes = metadata.flatMap(estimatedKVBytes) else {
            // File size alone cannot determine whether the full model context will fit.
            let status: ModelCompatibilityStatus = availability(for: fileBytes, device: device) == .insufficient
                ? .insufficient : .unknown
            return Self(estimatedBytes: nil, status: status)
        }
        // The GGUF size approximates resident weights. Keep room for scratch buffers,
        // backend setup and extra copies made during loading.
        let runtimeBytes = device.isSimulator
            ? max(256 * mebibyte, fileBytes / 10)
            : max(384 * mebibyte, fileBytes / 8)
        let weightsAndCache = saturatingAdd(fileBytes, cacheBytes)
        let estimate = saturatingAdd(weightsAndCache, runtimeBytes)
        return Self(estimatedBytes: estimate, status: availability(for: estimate, device: device))
    }

    static func formatBytes(_ bytes: Int64, locale: Locale = .current) -> String {
        let value = Double(max(0, bytes))
        let memory: Measurement<UnitInformationStorage>
        if value >= 1_000_000_000 {
            memory = Measurement(value: value / 1_000_000_000, unit: .gigabytes)
        } else {
            memory = Measurement(value: value / 1_000_000, unit: .megabytes)
        }
        return memory.formatted(
            .measurement(
                width: .abbreviated,
                usage: .asProvided,
                numberFormatStyle: .number.precision(.fractionLength(0...1))
            ).locale(locale)
        )
    }

    private static func availability(for estimate: Int64, device: DeviceMemoryProfile) -> ModelCompatibilityStatus {
        guard device.physicalBytes > 0 else { return .unknown }
        let minimumSystemReserve: Int64 = (device.isSimulator ? 2_048 : 1_024) * mebibyte
        let systemReserve = max(minimumSystemReserve, device.physicalBytes / 5)
        let hardwareBudget = max(0, device.physicalBytes - systemReserve)
        let modelBudget = min(hardwareBudget, device.processLimitBytes ?? hardwareBudget)
        if estimate > modelBudget { return .insufficient }

        // Base the green badge on the memory left right now. The system reserve
        // only caps physical memory because iOS has already limited live headroom.
        let liveBudget = min(modelBudget, device.availableBytes ?? modelBudget)
        let margin = max(384 * mebibyte, liveBudget / 5)
        return estimate <= max(0, liveBudget) - margin ? .likelyFits : .borderline
    }

    private static func estimatedKVBytes(_ metadata: ModelMemoryMetadata) -> Int64? {
        guard let context = metadata.contextLength, context > 0,
              let blocks = metadata.blockCount, (1...1_024).contains(blocks) else { return nil }
        let contextCells = paddedCacheCells(Int64(context))
        if metadata.architecture?.lowercased() == "gemma4" {
            guard let attention = metadata.slidingWindowAttention else { return nil }
            return slidingWindowKVBytes(attention, blocks: blocks, context: context, contextCells: contextCells)
        }

        let derivedDimension: Int?
        if let embedding = metadata.embeddingLength, embedding > 0,
           let attentionHeads = metadata.attentionHeadCount, attentionHeads > 0,
           embedding.isMultiple(of: attentionHeads) {
            derivedDimension = embedding / attentionHeads
        } else {
            derivedDimension = nil
        }
        guard let key = metadata.keyHeadDimension ?? derivedDimension,
              let value = metadata.valueHeadDimension ?? derivedDimension ?? metadata.keyHeadDimension,
              (1...4_096).contains(key), (1...4_096).contains(value) else { return nil }

        if ModelMemoryMetadata.qwenHybridArchitectures.contains(metadata.architecture?.lowercased() ?? "") {
            guard let attention = metadata.qwenHybridAttention else { return nil }
            return qwenHybridKVBytes(attention, blocks: blocks, contextCells: contextCells, key: key, value: value)
        }

        guard let heads = metadata.keyValueHeadCount ?? metadata.attentionHeadCount,
              (1...1_024).contains(heads) else { return nil }
        let cacheBytesPerCell = Int64(blocks) * Int64(heads) * Int64(key + value) * 2
        return saturatingMultiply(contextCells, cacheBytesPerCell)
    }

    private static func qwenHybridKVBytes(
        _ attention: ModelMemoryMetadata.QwenHybridAttention, blocks: Int, contextCells: Int64, key: Int, value: Int
    ) -> Int64? {
        guard (0..<blocks).contains(attention.draftLayerCount),
              attention.recurrentLayers.count == blocks, attention.keyValueHeads.count == blocks,
              attention.keyValueHeads.allSatisfy({ (0...1_024).contains($0) }),
              (1...4_096).contains(attention.convolutionKernel), (1...1_048_576).contains(attention.innerSize),
              (1...4_096).contains(attention.stateSize), (1...4_096).contains(attention.groupCount) else { return nil }

        // The default llama.cpp context excludes draft prediction layers and uses
        // the FP16 KV cache only for full-attention layers in Qwen3.5.
        let trunkLayers = blocks - attention.draftLayerCount
        let fullAttentionHeads = (0..<trunkLayers).filter { !attention.recurrentLayers[$0] }.map { attention.keyValueHeads[$0] }
        guard fullAttentionHeads.allSatisfy({ $0 > 0 }) else { return nil }
        let maxValueWidth = Int64((attention.keyValueHeads.max() ?? 0) * value)
        let cacheBytesPerCell = fullAttentionHeads.reduce(Int64(0)) {
            $0 + (Int64($1 * key) + maxValueWidth) * 2
        }
        let fullAttentionBytes = saturatingMultiply(contextCells, cacheBytesPerCell)

        // The gated delta net stores one FP32 convolution and SSM state per layer
        // for the active sequence, regardless of the context length.
        let recurrentLayers = Int64(trunkLayers - fullAttentionHeads.count)
        let inner = Int64(attention.innerSize)
        let state = Int64(attention.stateSize)
        let groups = Int64(attention.groupCount)
        let convolution = Int64(attention.convolutionKernel - 1) * (inner + 2 * groups * state)
        let stateBytes = recurrentLayers * (convolution + inner * state) * 4
        return saturatingAdd(fullAttentionBytes, stateBytes)
    }

    private static func slidingWindowKVBytes(
        _ attention: ModelMemoryMetadata.SlidingWindowAttention, blocks: Int, context: Int, contextCells: Int64
    ) -> Int64? {
        guard attention.windowSize > 0, attention.sharedLayerCount >= 0, attention.sharedLayerCount <= blocks - 2,
              attention.slidingLayers.count == blocks, attention.keyValueHeads.count == blocks,
              attention.slidingLayers.contains(true),
              attention.keyValueHeads.allSatisfy({ (1...1_024).contains($0) }),
              [attention.keyDimension, attention.valueDimension, attention.slidingKeyDimension, attention.slidingValueDimension]
                  .allSatisfy({ (1...4_096).contains($0) }) else { return nil }

        // The app uses one sequence, a microbatch of up to 128, and compact SWA.
        let batchSize = Int64(min(context, 128))
        let slidingWindowWithBatch = saturatingAdd(Int64(attention.windowSize), batchSize)
        let slidingCells = paddedCacheCells(min(contextCells, slidingWindowWithBatch))
        let layerValues = zip(attention.slidingLayers, attention.keyValueHeads).map { isSliding, heads in
            Int64((isSliding ? attention.slidingValueDimension : attention.valueDimension) * heads)
        }
        // Without flash attention, llama.cpp may allocate each layer's value buffer at the maximum width.
        let valueWidth = layerValues.max() ?? 0
        var estimate: Int64 = 0
        for layer in 0..<(blocks - attention.sharedLayerCount) {
            let isSliding = attention.slidingLayers[layer]
            let keyDimension = isSliding ? attention.slidingKeyDimension : attention.keyDimension
            let keyWidth = Int64(keyDimension * attention.keyValueHeads[layer])
            let cells = isSliding ? slidingCells : contextCells
            let bytes = saturatingMultiply(cells, (keyWidth + valueWidth) * 2)
            estimate = saturatingAdd(estimate, bytes)
        }
        return estimate
    }

    private static func paddedCacheCells(_ count: Int64) -> Int64 {
        let remainder = count % 256
        return remainder == 0 ? count : saturatingAdd(count, 256 - remainder)
    }

    private static func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : sum
    }

    private static func saturatingMultiply(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (product, overflow) = lhs.multipliedReportingOverflow(by: rhs)
        return overflow ? .max : product
    }
}
