import SwiftMath
import UIKit

@MainActor
enum ChatMathRenderer {
    private final class CacheEntry {
        let image: UIImage?

        init(_ image: UIImage?) {
            self.image = image
        }
    }

    private static let rasterByteLimit = 8 * 1024 * 1024
    private static let registerMathSymbols: Void = {
        for (alias, symbol) in [("dots", "ldots"), ("implies", "Longrightarrow")] {
            if MTMathAtomFactory.atom(forLatexSymbol: alias) == nil,
               let atom = MTMathAtomFactory.atom(forLatexSymbol: symbol) {
                MTMathAtomFactory.add(latexSymbol: alias, value: atom)
            }
        }
    }()
    private static let cache: NSCache<NSString, CacheEntry> = {
        let cache = NSCache<NSString, CacheEntry>()
        cache.countLimit = 128
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    static func render(_ latex: String, pointSize: CGFloat, displayMode: Bool) -> UIImage? {
        guard pointSize.isFinite, (1...96).contains(pointSize),
              (1...4096).contains(latex.utf8.count) else { return nil }
        let scale = UIGraphicsImageRendererFormat.default().scale
        let key = "\(pointSize):\(displayMode):\(scale):\(latex)" as NSString
        if let entry = cache.object(forKey: key) {
            return entry.image
        }
        // SwiftMath 1.7.3 accepts Е and е as Cyrillic atoms but omits their dotted forms.
        let renderSource = latex
            .replacingOccurrences(of: "ё", with: #"\ddot{е}"#)
            .replacingOccurrences(of: "Ё", with: #"\ddot{Е}"#)
        let image = renderFormula(
            renderSource,
            pointSize: pointSize,
            mode: displayMode ? .display : .text,
            scale: scale
        )
        let imageCost = image?.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        cache.setObject(CacheEntry(image), forKey: key, cost: imageCost + key.length * 2)
        return image
    }

    private static func renderFormula(
        _ latex: String,
        pointSize: CGFloat,
        mode: MTMathUILabelMode,
        scale: CGFloat
    ) -> UIImage? {
        guard isWithinSyntaxLimits(latex) else { return nil }
        if let parts = ChatMathArrow.parse(latex) {
            return ChatMathArrow.render(parts, pointSize: pointSize, scale: scale, rasterByteLimit: rasterByteLimit) {
                renderFormula($0, pointSize: $1, mode: $2 ? .text : mode, scale: scale)
            }
        }
        return makeImage(latex, pointSize: pointSize, mode: mode, scale: scale)
    }

    private static func makeImage(
        _ latex: String,
        pointSize: CGFloat,
        mode: MTMathUILabelMode,
        scale: CGFloat
    ) -> UIImage? {
        _ = registerMathSymbols
        // SwiftMath's image API allocates immediately, so measure before rendering.
        let label = MTMathUILabel()
        label.displayErrorInline = false
        label.fontSize = pointSize
        label.labelMode = mode
        label.latex = latex
        guard label.error == nil else { return nil }
        let size = label.intrinsicContentSize
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0,
              size.width <= 2048, size.height <= 640 else { return nil }
        let margin: CGFloat = 1
        let bottomInset = margin + max(0, (pointSize / 2 - size.height) / 2)
        let pixelWidth = ceil(ceil(size.width + margin * 2) * scale)
        let pixelHeight = ceil(ceil(size.height + margin + bottomInset) * scale)
        guard pixelWidth * pixelHeight * 8 <= CGFloat(rasterByteLimit) else { return nil }

        var formula = MathImage(latex: latex, fontSize: pointSize, textColor: .white, labelMode: mode)
        formula.contentInsets = UIEdgeInsets(top: margin, left: margin, bottom: bottomInset, right: margin)
        let (error, image, layout) = formula.asImage()
        guard error == nil, let image, let layout else { return nil }

        // Match SwiftMath's vertical placement, including rounded image bounds.
        let glyphHeight = max(layout.ascent + layout.descent, pointSize / 2)
        let baselineDescent = layout.descent + bottomInset
            + (image.size.height - margin - bottomInset - glyphHeight) / 2
        return image.withRenderingMode(.alwaysTemplate).withBaselineOffset(fromBottom: baselineDescent)
    }

    private static func isWithinSyntaxLimits(_ latex: String) -> Bool {
        var groupDepth = 0
        var recursiveTokens = 0
        var escaped = false
        for byte in latex.utf8 {
            if escaped {
                escaped = false
                continue
            }
            switch byte {
            case 0x5C: // Backslash
                escaped = true
                recursiveTokens += 1
            case 0x7B: // {
                groupDepth += 1
            case 0x7D: // }
                groupDepth -= 1
            case 0x5E, 0x5F: // ^ and _
                recursiveTokens += 1
            default:
                continue
            }
            guard groupDepth >= 0, groupDepth <= 32, recursiveTokens <= 256 else { return false }
        }
        return groupDepth == 0 && !escaped
    }
}
