import UIKit

@MainActor
enum ChatMathArrow {
    enum Direction: String {
        case right = "xrightarrow"
        case left = "xleftarrow"
    }

    enum Part {
        case math(Substring)
        case arrow(Direction, above: Substring, below: Substring?)
    }

    static func parse(_ source: String) -> [Part]? {
        guard source.contains(#"\x"#) else { return nil }
        var index = source.startIndex
        var startOfMath = index
        var groupDepth = 0
        var inComment = false
        var parts: [Part] = []
        while index < source.endIndex {
            let startOfToken = index
            let character = source[index]
            source.formIndex(after: &index)
            if inComment {
                if character.isNewline { inComment = false }
                continue
            }
            switch character {
            case "%":
                inComment = true
            case "{":
                groupDepth += 1
            case "}":
                groupDepth -= 1
            case "\\":
                guard index < source.endIndex else { return nil }
                let command = source[index...].prefix { $0.isLowercase || $0.isUppercase }
                if command.isEmpty {
                    source.formIndex(after: &index)
                    continue
                }
                index = command.endIndex
                guard groupDepth == 0, let direction = Direction(rawValue: String(command)) else { continue }
                skipWhitespace(in: source, at: &index)
                var below: Substring?
                if index < source.endIndex, source[index] == "[" {
                    below = argument(in: source, at: &index, opening: "[", closing: "]")
                    guard below != nil else { return nil }
                    skipWhitespace(in: source, at: &index)
                }
                guard let above = argument(in: source, at: &index, opening: "{", closing: "}") else { return nil }
                var next = index
                skipWhitespace(in: source, at: &next)
                if next < source.endIndex, ["^", "_", "'"].contains(source[next]) {
                    return nil
                }
                parts.append(.math(source[startOfMath..<startOfToken]))
                parts.append(.arrow(direction, above: above, below: below))
                startOfMath = index
            default:
                break
            }
        }
        guard !parts.isEmpty else { return nil }
        parts.append(.math(source[startOfMath...]))
        return parts
    }

    private static func argument(
        in source: String,
        at index: inout String.Index,
        opening: Character,
        closing: Character
    ) -> Substring? {
        guard index < source.endIndex, source[index] == opening else { return nil }
        source.formIndex(after: &index)
        let start = index
        var depth = 1
        var braceDepth = 0
        var inComment = false
        while index < source.endIndex {
            let current = index
            let character = source[index]
            source.formIndex(after: &index)
            if inComment {
                if character.isNewline { inComment = false }
                continue
            }
            if character == "\\", index < source.endIndex {
                source.formIndex(after: &index)
            } else if character == "%" {
                inComment = true
            } else if character == "{" && opening == "[" {
                braceDepth += 1
            } else if character == "}" && opening == "[" {
                braceDepth -= 1
            } else if braceDepth == 0 {
                if character == opening { depth += 1 }
                if character == closing { depth -= 1 }
                if depth == 0 { return source[start..<current] }
            }
        }
        return nil
    }

    private static func skipWhitespace(in source: String, at index: inout String.Index) {
        while index < source.endIndex, source[index].isWhitespace {
            source.formIndex(after: &index)
        }
    }

    private struct Piece {
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        let draw: (CGContext, CGFloat, CGFloat) -> Void
    }

    static func render(
        _ parts: [Part],
        pointSize: CGFloat,
        scale: CGFloat,
        rasterByteLimit: Int,
        renderPart: (String, CGFloat, Bool) -> UIImage?
    ) -> UIImage? {
        var pieces: [Piece] = []
        var intermediateBytes = 0
        func image(for source: Substring, isLabel: Bool) -> UIImage? {
            let fontSize = isLabel ? max(1, pointSize * 0.72) : pointSize
            guard let image = renderPart(String(source), fontSize, isLabel), let cgImage = image.cgImage else {
                return nil
            }
            intermediateBytes += cgImage.bytesPerRow * cgImage.height
            guard intermediateBytes <= rasterByteLimit else { return nil }
            return image.withRenderingMode(.alwaysOriginal)
        }

        for part in parts {
            switch part {
            case let .math(source):
                guard !source.allSatisfy(\.isWhitespace) else { continue }
                guard let image = image(for: source, isLabel: false) else { return nil }
                let descent = image.baselineOffsetFromBottom ?? 0
                let ascent = image.size.height - descent
                pieces.append(Piece(width: image.size.width, ascent: ascent, descent: descent) { _, x, baseline in
                    image.draw(at: CGPoint(x: x, y: baseline - ascent))
                })
            case let .arrow(direction, upperSource, lowerSource):
                let hasUpperLabel = !upperSource.allSatisfy(\.isWhitespace)
                let lowerText = lowerSource.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
                let upper = hasUpperLabel ? image(for: upperSource, isLabel: true) : nil
                let lower = lowerText.flatMap { image(for: $0, isLabel: true) }
                guard !hasUpperLabel || upper != nil,
                      lowerText == nil || lower != nil else { return nil }
                pieces.append(arrow(direction, above: upper, below: lower, pointSize: pointSize))
            }
        }

        let baseline = ceil((pieces.map(\.ascent).max() ?? 0) + 1)
        let size = CGSize(
            width: ceil(pieces.reduce(0) { $0 + $1.width }),
            height: ceil(baseline + (pieces.map(\.descent).max() ?? 0) + 1)
        )
        guard size.width > 0, size.width <= 2048, size.height <= 640,
              ceil(size.width * scale) * ceil(size.height * scale) * 4 <= CGFloat(rasterByteLimit)
        else { return nil }

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            var x: CGFloat = 0
            for piece in pieces {
                piece.draw(context.cgContext, x, baseline)
                x += piece.width
            }
        }
        return image.withRenderingMode(.alwaysTemplate).withBaselineOffset(fromBottom: size.height - baseline)
    }

    private static func arrow(
        _ direction: Direction,
        above: UIImage?,
        below: UIImage?,
        pointSize: CGFloat
    ) -> Piece {
        let axis = pointSize * 0.25
        let headHeight = max(2, pointSize * 0.14)
        let headLength = max(4, pointSize * 0.30)
        let labelGap = max(1, pointSize * 0.08)
        let sideSpacing = max(2, pointSize * 0.12)
        let labelWidth = max(above?.size.width ?? 0, below?.size.width ?? 0)
        let shaftLength = max(pointSize * 1.6, labelWidth + sideSpacing * 2)
        let width = shaftLength + sideSpacing * 2
        let ascent = axis + headHeight + (above.map { labelGap + $0.size.height } ?? 0)
        let descent = max(1, headHeight - axis + (below.map { labelGap + $0.size.height } ?? 0))

        return Piece(width: width, ascent: ascent, descent: descent) { context, x, baseline in
            let center = x + width / 2
            let y = baseline - axis
            if let above {
                above.draw(at: CGPoint(x: center - above.size.width / 2, y: y - headHeight - labelGap - above.size.height))
            }
            if let below {
                below.draw(at: CGPoint(x: center - below.size.width / 2, y: y + headHeight + labelGap))
            }
            let tail = x + (direction == .right ? sideSpacing : width - sideSpacing)
            let tip = x + (direction == .right ? width - sideSpacing : sideSpacing)
            let shoulder = tip + (direction == .right ? -headLength : headLength)
            context.setStrokeColor(UIColor.white.cgColor)
            context.setLineWidth(max(1, pointSize * 0.06))
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.move(to: CGPoint(x: tail, y: y))
            context.addLine(to: CGPoint(x: tip, y: y))
            context.move(to: CGPoint(x: shoulder, y: y - headHeight))
            context.addLine(to: CGPoint(x: tip, y: y))
            context.addLine(to: CGPoint(x: shoulder, y: y + headHeight))
            context.strokePath()
        }
    }
}
