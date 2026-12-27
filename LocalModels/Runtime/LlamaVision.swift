import CoreGraphics
import Foundation
import llama

// Each request owns its projector. The runtime keeps only the language model between requests.
final class VisionInput {
    static let marker = String(cString: mtmd_default_marker())

    static func escapingMarkers(in text: String) -> String {
        text.replacingOccurrences(of: "\0", with: "\u{fffd}")
            .replacingOccurrences(of: marker, with: "<\u{2060}" + marker.dropFirst())
    }

    private let context: OpaquePointer
    private var bitmaps: [OpaquePointer?] = []

    init(
        photos: [LlamaMessage.Attachment], model: OpaquePointer, useGPU: Bool, threads: Int,
        cancellation: GenerationCancellation
    ) throws {
        guard let projector = photos.first?.projectorURL,
              photos.allSatisfy({ $0.projectorURL == projector }),
              FileManager.default.isReadableFile(atPath: projector.path) else {
            throw LlamaError.projectorUnavailable
        }
        try cancellation.check()
        var params = mtmd_context_params_default()
        params.use_gpu = useGPU
        params.n_threads = Int32(threads)
        params.print_timings = false
        params.warmup = false
        params.progress_callback = { _, pointer in
            guard let pointer else { return true }
            return !Unmanaged<GenerationCancellation>.fromOpaque(pointer).takeUnretainedValue().isCancelled
        }
        params.progress_callback_user_data = Unmanaged.passUnretained(cancellation).toOpaque()
        guard let context = mtmd_init_from_file(projector.path, model, params) else {
            try cancellation.check()
            throw LlamaError.projectorUnavailable
        }
        self.context = context
        guard mtmd_support_vision(context) else { throw LlamaError.projectorUnavailable }

        // Bound the combined thumbnail area, including when several originals are attached.
        let edge = min(1536, Int(3072 / sqrt(Double(photos.count))))
        guard edge >= 128 else { throw LlamaError.imageProcessing }
        for photo in photos {
            try cancellation.check()
            guard let url = photo.imageURL else { throw LlamaError.imageUnavailable }
            bitmaps.append(try autoreleasepool { try Self.bitmap(at: url, maxPixelSize: edge) })
        }
    }

    deinit {
        bitmaps.forEach { mtmd_bitmap_free($0) }
        mtmd_free(context)
    }

    private static func bitmap(at url: URL, maxPixelSize: Int) throws -> OpaquePointer {
        guard let image = ChatAttachmentLibrary.imageThumbnail(at: url, maxPixelSize: maxPixelSize),
              image.width <= maxPixelSize, image.height <= maxPixelSize,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw LlamaError.imageUnavailable
        }
        let pixels = image.width * image.height
        var data = [UInt8](repeating: 0, count: pixels * 4)
        return try data.withUnsafeMutableBytes { raw in
            guard let buffer = raw.baseAddress else { throw LlamaError.imageProcessing }
            // Draw into a known layout regardless of the source's color space and alpha.
            do {
                let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
                guard let canvas = CGContext(
                    data: buffer, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: space, bitmapInfo: info
                ) else { throw LlamaError.imageProcessing }
                let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                canvas.setFillColor(gray: 1, alpha: 1)
                canvas.fill(bounds)
                canvas.draw(image, in: bounds)
            }
            let bytes = buffer.assumingMemoryBound(to: UInt8.self)
            for i in 0..<pixels {
                bytes[3 * i] = bytes[4 * i]
                bytes[3 * i + 1] = bytes[4 * i + 1]
                bytes[3 * i + 2] = bytes[4 * i + 2]
            }
            guard let bitmap = mtmd_bitmap_init(UInt32(image.width), UInt32(image.height), bytes) else {
                throw LlamaError.imageProcessing
            }
            return bitmap
        }
    }

    func tokenize(_ text: String, parseSpecial: Bool) throws -> ImagePrompt {
        guard let chunks = mtmd_input_chunks_init() else { throw LlamaError.imageProcessing }
        let status = text.withCString { string in
            var input = mtmd_input_text(
                text: string, text_len: text.utf8.count, add_special: true, parse_special: parseSpecial
            )
            return mtmd_tokenize(context, chunks, &input, bitmaps, bitmaps.count)
        }
        guard status == 0 else {
            mtmd_input_chunks_free(chunks)
            throw LlamaError.imageProcessing
        }
        return ImagePrompt(input: self, chunks: chunks)
    }

    fileprivate func evaluate(
        _ chunks: OpaquePointer, in decoder: OpaquePointer, batchSize: Int, cancellation: GenerationCancellation
    ) throws -> Int {
        let count = mtmd_input_chunks_size(chunks)
        var position: llama_pos = 0
        for index in 0..<count {
            try cancellation.check()
            let chunk = mtmd_input_chunks_get(chunks, index)
            let result = mtmd_helper_eval_chunk_single(
                context, decoder, chunk, position, 0, Int32(batchSize), index == count - 1, &position
            )
            try cancellation.check()
            guard result == 0 else { throw LlamaError.imageProcessing }
        }
        // M-RoPE uses a different number of positions than the number of KV entries.
        return Int(position)
    }
}

final class ImagePrompt {
    private let input: VisionInput
    private let chunks: OpaquePointer

    fileprivate init(input: VisionInput, chunks: OpaquePointer) {
        self.input = input
        self.chunks = chunks
    }

    deinit { mtmd_input_chunks_free(chunks) }

    var tokenCount: Int { mtmd_helper_get_n_tokens(chunks) }

    func evaluate(in decoder: OpaquePointer, batchSize: Int, cancellation: GenerationCancellation) throws -> Int {
        try input.evaluate(chunks, in: decoder, batchSize: batchSize, cancellation: cancellation)
    }
}
