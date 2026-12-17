import Foundation

enum MarkdownMath {
    static func format(_ latex: String) -> String {
        guard latex.utf8.count <= 16_384 else { return latex }
        var parser = Parser(latex)
        return parser.render(until: parser.characters.count, depth: 0)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct Parser {
        let characters: [Character]
        let groupEnds: [Int: Int]
        var position = 0

        init(_ value: String) {
            characters = Array(value)
            var braceStarts: [Int] = []
            var bracketStarts: [Int] = []
            var ends: [Int: Int] = [:]
            var escaped = false
            for (index, character) in characters.enumerated() {
                if escaped {
                    escaped = false
                    continue
                }
                switch character {
                case "\\": escaped = true
                case "{": braceStarts.append(index)
                case "[": bracketStarts.append(index)
                case "}":
                    if let start = braceStarts.popLast() { ends[start] = index }
                case "]":
                    if let start = bracketStarts.popLast() { ends[start] = index }
                default: break
                }
            }
            groupEnds = ends
        }

        mutating func render(until end: Int, depth: Int) -> String {
            guard depth < 24 else {
                defer { position = end }
                return String(characters[position..<end])
            }

            var result = ""
            while position < end {
                let character = characters[position]
                switch character {
                case "\\":
                    result += command(until: end, depth: depth)
                case "^", "_":
                    position += 1
                    if let value = argument(until: end, depth: depth) {
                        let symbols = character == "^" ? MarkdownMath.superscripts : MarkdownMath.subscripts
                        result += MarkdownMath.script(value, using: symbols) ?? (String(character) + MarkdownMath.operand(value))
                    } else {
                        result.append(character)
                    }
                case "{":
                    if let value = group("{", until: end, depth: depth) {
                        result += value
                    } else {
                        position += 1
                        result.append(character)
                    }
                default:
                    position += 1
                    result.append(character)
                }
            }
            return result
        }

        private mutating func command(until end: Int, depth: Int) -> String {
            let start = position
            position += 1
            guard position < end else { return "\\" }
            let first = characters[position]
            guard first.isASCII, first.isLetter else {
                position += 1
                if "{}%_&#$^".contains(first) { return String(first) }
                switch first {
                case "\\": return "\n"
                case " ", ";", ":": return " "
                case ",": return " "
                case "!": return ""
                case "|": return "‖"
                default: return String(characters[start..<position])
                }
            }

            let name = commandName(until: end)
            if let symbol = MarkdownMath.commands[name] { return symbol }
            let nameEnd = position

            if depth < 23 {
                switch name {
                case "left", "right", "middle", "big", "bigl", "bigr", "Big", "Bigl", "Bigr",
                     "bigg", "biggl", "biggr", "Bigg", "Biggl", "Biggr":
                    skipWhitespace(until: end)
                    if position < end, characters[position] == "." { position += 1 }
                    return ""
                case "text", "mbox":
                    skipWhitespace(until: end)
                    if let value = group("{", until: end, depth: depth, literal: true) { return value }
                case "mathrm", "mathbf", "mathit", "mathsf", "mathtt", "operatorname":
                    if let value = argument(until: end, depth: depth) { return value }
                case "frac", "dfrac", "tfrac":
                    if let numerator = argument(until: end, depth: depth),
                       let denominator = argument(until: end, depth: depth) {
                        return "\(MarkdownMath.operand(numerator))⁄\(MarkdownMath.operand(denominator))"
                    }
                case "sqrt":
                    skipWhitespace(until: end)
                    let degree = group("[", until: end, depth: depth)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if let value = argument(until: end, depth: depth) {
                        let root: String
                        switch degree {
                        case nil, "2": root = "√"
                        case "3": root = "∛"
                        case "4": root = "∜"
                        case let degree?:
                            root = MarkdownMath.script(degree, using: MarkdownMath.superscripts).map { $0 + "√" }
                                ?? "√[\(degree)]"
                        }
                        return root + MarkdownMath.operand(value)
                    }
                default: break
                }
            }

            // Keep an unsupported or incomplete command and its grouped arguments intact.
            position = nameEnd
            while position < end {
                let last = position
                skipWhitespace(until: end)
                guard position < end, let close = groupEnds[position], close < end else {
                    position = last
                    break
                }
                position = close + 1
            }
            return String(characters[start..<position])
        }

        private mutating func argument(until end: Int, depth: Int) -> String? {
            let start = position
            skipWhitespace(until: end)
            guard position < end else {
                position = start
                return nil
            }
            switch characters[position] {
            case "{":
                if let value = group("{", until: end, depth: depth) { return value }
            case "}", "]", "^", "_": break
            case "\\":
                position += 1
                let name = commandName(until: end)
                if let symbol = MarkdownMath.commands[name] { return symbol }
            default:
                defer { position += 1 }
                return String(characters[position])
            }
            position = start
            return nil
        }

        private mutating func group(_ opener: Character, until end: Int, depth: Int, literal: Bool = false) -> String? {
            guard position < end, characters[position] == opener,
                  let close = groupEnds[position], close < end else { return nil }
            position += 1
            defer { position = close + 1 }
            if literal {
                return String(characters[position..<close])
                    .replacingOccurrences(of: #"\\([%_{}&$#])"#, with: "$1", options: .regularExpression)
            }
            return render(until: close, depth: depth + 1)
        }

        private mutating func skipWhitespace(until end: Int) {
            while position < end, characters[position].isWhitespace { position += 1 }
        }

        private mutating func commandName(until end: Int) -> String {
            let start = position
            while position < end, characters[position].isASCII, characters[position].isLetter {
                position += 1
            }
            return String(characters[start..<position])
        }
    }

    private static func operand(_ source: String) -> String {
        let value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count <= 1 || value.allSatisfy({ $0.isLetter || $0.isNumber || ".′″".contains($0) }) { return value }
        return "(\(value))"
    }

    private static func script(_ source: String, using symbols: [Character: Character]) -> String? {
        let characters = source.filter { !$0.isWhitespace }
        let converted = characters.compactMap { symbols[$0] }
        return converted.count == characters.count ? String(converted) : nil
    }

    private static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "−": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "a": "ᵃ", "b": "ᵇ", "c": "ᶜ", "d": "ᵈ",
        "e": "ᵉ", "f": "ᶠ", "g": "ᵍ", "h": "ʰ", "i": "ⁱ", "j": "ʲ", "k": "ᵏ", "l": "ˡ", "m": "ᵐ", "n": "ⁿ",
        "o": "ᵒ", "p": "ᵖ", "r": "ʳ", "s": "ˢ", "t": "ᵗ", "u": "ᵘ", "v": "ᵛ", "w": "ʷ", "x": "ˣ", "y": "ʸ", "z": "ᶻ"
    ]

    private static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "−": "₋", "=": "₌", "(": "₍", ")": "₎", "a": "ₐ", "e": "ₑ", "h": "ₕ", "i": "ᵢ",
        "j": "ⱼ", "k": "ₖ", "l": "ₗ", "m": "ₘ", "n": "ₙ", "o": "ₒ", "p": "ₚ", "r": "ᵣ", "s": "ₛ", "t": "ₜ", "u": "ᵤ", "v": "ᵥ", "x": "ₓ"
    ]

    private static let commands: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π",
        "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ", "upsilon": "υ", "phi": "ϕ",
        "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ",
        "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "cdot": "·", "times": "×", "div": "÷", "pm": "±", "mp": "∓", "circ": "∘", "ast": "∗", "bullet": "•",
        "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥", "ne": "≠", "neq": "≠", "approx": "≈", "sim": "∼", "simeq": "≃",
        "cong": "≅", "equiv": "≡", "propto": "∝", "ll": "≪", "gg": "≫", "infty": "∞", "partial": "∂", "nabla": "∇",
        "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮", "sum": "∑", "prod": "∏", "cup": "∪", "cap": "∩",
        "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇", "emptyset": "∅",
        "forall": "∀", "exists": "∃", "neg": "¬", "land": "∧", "lor": "∨", "to": "→", "mapsto": "↦", "leftarrow": "←",
        "rightarrow": "→", "leftrightarrow": "↔", "Rightarrow": "⇒", "Leftarrow": "⇐", "Leftrightarrow": "⇔",
        "implies": "⟹", "Longrightarrow": "⟹",
        "langle": "⟨", "rangle": "⟩", "lbrace": "{", "rbrace": "}", "vert": "|", "Vert": "‖", "prime": "′", "ldots": "…",
        "dots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱", "sin": "sin", "cos": "cos", "tan": "tan", "arcsin": "arcsin",
        "arccos": "arccos", "arctan": "arctan", "log": "log", "ln": "ln", "exp": "exp", "lim": "lim", "min": "min", "max": "max",
        "quad": "  ", "qquad": "    ", "enspace": " "
    ]
}
