import { SiglumCompiler } from "./engine.js";

const release = new URL(".", location.href).href;
const native = window.webkit.messageHandlers.latexResult;
const maximumListingsRepairs = 6;
let compiler;

function compilerLog(log) {
    const text = String(log ?? "");
    const limit = 256_000;
    if (text.length <= limit) return text;
    // Keep the beginning and the final diagnostic even when an unusually large
    // compiler log cannot fit into the WebKit-to-Swift message.
    const head = text.slice(0, 64_000);
    const tail = text.slice(-176_000);
    const errorIndex = text.search(/^(?:!\s+|[^\r\n]+?:\d+:[ \t]*(?:LaTeX|Package|Undefined|Missing|Extra|Runaway|Emergency|Font))/m);
    const errorContext = errorIndex >= head.length && errorIndex < text.length - tail.length
        ? "\nПервая ошибка TeX:\n" + text.slice(Math.max(0, errorIndex - 500), errorIndex + 7000) : "";
    return head + "\n\n[Часть слишком большого журнала опущена.]\n" + errorContext + "\n\n" + tail;
}

function encode(bytes) {
    let binary = "";
    for (let offset = 0; offset < bytes.length; offset += 16384) {
        binary += String.fromCharCode(...bytes.subarray(offset, offset + 16384));
    }
    return btoa(binary);
}

// Package and class declarations are scanned by Siglum. Some options select
// additional TeX Live packages that have no matching \usepackage declaration.
function projectDependencies(source, files) {
    const packages = new Set();
    const inspect = text => {
        const preamble = text.split(/\\begin\s*\{document\}/, 1)[0].replace(/(^|[^\\])%.*$/gm, "$1");
        if (/\\(?:usepackage|RequirePackage)\s*\[[^\]]*\b(?:T2A|T2B|T2C|X2)\b[^\]]*\]\s*\{\s*fontenc\s*\}/.test(preamble) ||
            /\\PassOptionsToPackage\s*\{[^}]*\bT2A\b[^}]*\}\s*\{fontenc\}/.test(preamble)) {
            packages.add("cyrillic");
            packages.add("lh");
            packages.add("lhcyr");
        }
        for (const language of ["russian", "ukrainian", "bulgarian", "serbian", "greek"]) {
            if (new RegExp(`\\b${language}\\b`, "i").test(preamble)) packages.add(`babel-${language}`);
        }
        if (/\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*\])?\s*\{[^}]*\bgraphicx?\b/.test(preamble)) {
            packages.add("epstopdf-pkg");
        }
        if (/\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*\])?\s*\{[^}]*\b(?:tempora|textgreek)\b/.test(preamble) ||
            /\\(?:usepackage|RequirePackage)\s*\[[^\]]*\bLGR\b[^\]]*\]\s*\{\s*fontenc\s*\}/.test(preamble)) {
            packages.add("greek-fontenc");
            packages.add("cbfonts-fd");
        }
    };
    inspect(source);
    const decoder = new TextDecoder();
    for (const [name, content] of Object.entries(files)) {
        if (/\.(tex|sty|cls|ltx)$/i.test(name)) inspect(decoder.decode(content.subarray(0, 65536)));
    }
    return { packages: [...packages], needsCyrillicFonts: packages.has("cyrillic") };
}

function texWithoutComments(source) {
    // Keep source offsets and line numbers when ignoring comments.
    return source.replace(/\\[%\\]|%[^\r\n]*/g, match => match[0] === "%" ? " ".repeat(match.length) : match);
}

const cyrillic = /[\u0400-\u052f]/u;

function literalRanges(source) {
    const ranges = [];
    const blocks = /(?<!\\)\\begin\s*\{(verbatim\*?|Verbatim\*?|lstlisting|minted)\}[\s\S]*?(?<!\\)\\end\s*\{\1\}/g;
    const inline = /(?<!\\)\\(?:verb\*?|lstinline)(?:\s*\[[^\]\r\n]*\])?([^A-Za-z\s{])[^\r\n]*?\1/g;
    for (const expression of [blocks, inline]) {
        for (const match of source.matchAll(expression)) ranges.push([match.index, match.index + match[0].length]);
    }
    return ranges.sort((left, right) => left[0] - right[0]);
}

function transformOutsideLiterals(source, transform) {
    let result = "";
    let offset = 0;
    for (const [start, end] of literalRanges(source)) {
        if (start < offset) continue;
        result += transform(source.slice(offset, start)) + source.slice(start, end);
        offset = end;
    }
    return result + transform(source.slice(offset));
}

function normalizeCyrillic(source) {
    return transformOutsideLiterals(source, text => text
        .replace(/[\u0400-\u052f][\u0300-\u036f]+/gu, sequence => sequence.normalize("NFC"))
        .replace(/([\u0400-\u052f])\u0301/gu, String.raw`\'{$1}`));
}

function projectTextFiles(files) {
    const decoder = new TextDecoder("utf-8", { fatal: true });
    const entries = [];
    for (const [name, content] of Object.entries(files)) {
        if (!/\.(?:tex|sty|cls|ltx|bib|bbl|txt|csv|tsv|dat|tikz)$/i.test(name)) continue;
        try { entries.push([name, decoder.decode(content)]); }
        catch { /* Leave binary or explicitly encoded project files untouched. */ }
    }
    return entries;
}

function preamble(source) {
    const uncommented = texWithoutComments(source);
    const documentStart = uncommented.search(/(?<!\\)\\begin\s*\{\s*document\s*\}/);
    return documentStart < 0 ? null : { text: uncommented.slice(0, documentStart), end: documentStart };
}

function packageDeclarations(text) {
    return [...text.matchAll(/(?<!\\)\\(usepackage|RequirePackage)\s*(?:\[([^\]]*)\])?\s*\{([^}]*)\}/g)]
        .map(match => ({
            start: match.index,
            end: match.index + match[0].length,
            command: match[1],
            options: (match[2] ?? "").split(",").map(option => option.trim()).filter(Boolean),
            names: match[3].split(",").map(name => name.trim()),
        }));
}

function packageCommand(command, names, options = []) {
    return names.length ? `\\${command}${options.length ? `[${options.join(",")}]` : ""}{${names.join(",")}}` : "";
}

function applySourceEdits(source, edits) {
    for (const { start, end, text } of edits.sort((a, b) => b.start - a.start)) {
        source = source.slice(0, start) + text + source.slice(end);
    }
    return source;
}

// Adapt common generated Unicode-engine preambles. Unknown font features and
// engine-specific commands are rejected rather than silently deleting them.
function adaptUnicodePreamble(source) {
    const info = preamble(source);
    if (!info) return { source, notice: null, languages: [], fonts: [] };
    const declarations = packageDeclarations(info.text);
    const unicodePackages = new Set(["fontspec", "polyglossia", "unicode-math"]);
    const selected = declarations.filter(declaration => declaration.names.some(name => unicodePackages.has(name)));
    if (!selected.length) return { source, notice: null, languages: [], fonts: [] };

    const edits = [];
    const languages = new Set();
    let mainLanguage;
    const fonts = new Map();
    let mainFontRole = "rm";
    const unsupported = detail => ({ error: `Для этого параметра нужен XeLaTeX или LuaLaTeX: ${detail}. Используйте стандартный pdfLaTeX с T2A и babel.` });
    for (const declaration of selected) {
        if (declaration.options.length) return unsupported(declaration.names.join(", "));
        edits.push({ ...declaration, text: packageCommand(declaration.command, declaration.names.filter(name => !unicodePackages.has(name))) });
    }

    for (const match of info.text.matchAll(/(?<!\\)\\(setdefaultlanguage|setmainlanguage|setotherlanguages?)\s*(?:\[([^\]]*)\])?\s*\{([^{}]*)\}/g)) {
        const names = match[3].split(",").map(name => name.trim());
        if (match[2] || names.some(name => !["russian", "english"].includes(name))) return unsupported(match[0]);
        for (const name of names) languages.add(name);
        if (match[1] === "setdefaultlanguage" || match[1] === "setmainlanguage") mainLanguage = names[0];
        edits.push({ start: match.index, end: match.index + match[0].length, text: "" });
    }

    const families = {
        rm: {
            cm: /^(?:cmu serif|computer modern(?: unicode| roman)?|latin modern roman|cmr)$/i,
            libertinus: /^(?:times(?: new roman)?|liberation serif|tex gyre termes|libertinus serif|linux libertine o)$/i,
            dejavu: /^dejavu serif$/i, paratype: /^pt serif$/i,
        },
        sf: {
            cm: /^(?:cmu sans(?: serif)?|computer modern sans(?: serif)?|latin modern sans|cmss)$/i,
            libertinus: /^(?:arial|liberation sans|tex gyre heros|libertinus sans|linux biolinum o)$/i,
            dejavu: /^dejavu sans$/i, paratype: /^pt sans$/i,
        },
        tt: {
            cm: /^(?:courier(?: new)?|liberation mono|cmu typewriter(?: text)?|computer modern typewriter|latin modern mono|libertinus mono|cmtt)$/i,
            dejavu: /^dejavu sans mono$/i, paratype: /^pt mono$/i,
        },
        math: { cm: /^(?:latin modern math|cambria math|libertinus math|computer modern math)$/i },
    };
    const supportedFontOptions = options => !options.split(",").map(option => option.trim()).filter(Boolean)
        .some(option => !/^(?:Ligatures\s*=\s*TeX|Script\s*=\s*Cyrillic|Scale\s*=\s*MatchLowercase)$/i.test(option));
    const rememberFont = (role, name, options) => {
        if (!supportedFontOptions(options)) return false;
        const findFamily = fontRole => Object.entries(families[fontRole]).find(([, pattern]) => pattern.test(name.trim()))?.[0];
        let family = findFamily(role);
        if (role === "rm" && !family) {
            // A document can intentionally use a sans-serif or mono face as its
            // main family (e.g. DejaVu Sans), independently of TeX's rm role.
            const alternative = ["sf", "tt"].find(fontRole => findFamily(fontRole));
            if (!alternative || (mainFontRole !== "rm" && mainFontRole !== alternative) || fonts.has("rm")) return false;
            mainFontRole = alternative;
            role = alternative;
            family = findFamily(role);
        } else if (role === "rm" && mainFontRole !== "rm") return false;
        if (!family || (fonts.has(role) && fonts.get(role) !== family)) return false;
        fonts.set(role, family);
        return true;
    };
    for (const match of info.text.matchAll(/(?<!\\)\\defaultfontfeatures\s*\{([^{}]*)\}/g)) {
        if (!supportedFontOptions(match[1])) return unsupported(match[0]);
        edits.push({ start: match.index, end: match.index + match[0].length, text: "" });
    }
    for (const match of info.text.matchAll(/(?<!\\)\\(setmainfont|setsansfont|setmonofont|setmathfont)\s*(?:\[([^\]]*)\])?\s*\{([^{}]*)\}(?:\s*\[([^\]]*)\])?/g)) {
        const role = { setmainfont: "rm", setsansfont: "sf", setmonofont: "tt", setmathfont: "math" }[match[1]];
        if (!rememberFont(role, match[3], match[2] ?? match[4] ?? "")) return unsupported(match[0]);
        edits.push({ start: match.index, end: match.index + match[0].length, text: "" });
    }
    for (const match of info.text.matchAll(/(?<!\\)\\newfontfamily\s*\\(russianfont(?:sf|tt)?)\s*(?:\[([^\]]*)\])?\s*\{([^{}]*)\}(?:\s*\[([^\]]*)\])?/g)) {
        const role = { russianfont: "rm", russianfontsf: "sf", russianfonttt: "tt" }[match[1]];
        if (!rememberFont(role, match[3], match[2] ?? match[4] ?? "")) return unsupported(match[0]);
        edits.push({ start: match.index, end: match.index + match[0].length, text: `\\providecommand{\\${match[1]}}{\\${role}family}` });
    }

    source = applySourceEdits(source, edits);
    const remaining = preamble(source).text.match(/(?<!\\)\\(?:fontspec|addfontfeatures|newfontfamily|newfontface|set(?:main|sans|mono|math)font|setmathfontface|set(?:default|main|other)languages?|directlua|luadirect|sym(?:up|it|bf|bfit|sf|tt|cal|frak|bb)|setdefaultfontfeatures|defaultfontfeatures)\b/);
    if (remaining) return unsupported(remaining[0]);

    const fontSetup = [];
    if ([...fonts.values()].includes("libertinus")) {
        fontSetup.push(String.raw`\usepackage[mono=false]{libertinus-type1}`);
        if (fonts.get("rm") !== "libertinus") fontSetup.push(String.raw`\renewcommand{\rmdefault}{cmr}`);
        if (fonts.get("sf") !== "libertinus") fontSetup.push(String.raw`\renewcommand{\sfdefault}{cmss}`);
    }
    const fontPackages = { dejavu: { rm: "DejaVuSerif", sf: "DejaVuSans", tt: "DejaVuSansMono" }, paratype: { rm: "PTSerif", sf: "PTSans", tt: "PTMono" } };
    for (const [role, family] of fonts) {
        const name = fontPackages[family]?.[role];
        if (name) fontSetup.push(packageCommand("RequirePackage", [name]));
    }
    if (mainFontRole !== "rm") fontSetup.push(`\\renewcommand{\\rmdefault}{\\${mainFontRole}default}`);
    if (selected.some(item => item.names.includes("polyglossia"))) {
        languages.add("english"); languages.add("russian");
        for (const language of ["english", "russian"]) {
            fontSetup.push(`\\providecommand{\\text${language}}[1]{\\foreignlanguage{${language}}{#1}}`);
            fontSetup.push(`\\ProvideDocumentEnvironment{${language}}{}{\\begin{otherlanguage}{${language}}}{\\end{otherlanguage}}`);
        }
    }
    return {
        source, fonts: fontSetup,
        languages: [...languages].filter(name => name !== (mainLanguage ?? "russian")).concat(languages.size ? [mainLanguage ?? "russian"] : []),
        notice: "Преамбула fontspec/polyglossia адаптирована к pdfLaTeX; использованы доступные кириллические шрифты.",
    };
}

function configureRussianPackages(source, textFiles, languageOptions) {
    const info = preamble(source);
    if (!info) return source;
    const classDeclaration = /(?<!\\)\\documentclass\s*(?:\[[^\]]*\])?\s*\{[^{}]*\}/.exec(info.text);
    if (!classDeclaration) return source;
    const declarations = packageDeclarations(info.text);
    const attachedDeclarations = textFiles.filter(([name]) => /\.(?:tex|sty|cls|ltx)$/i.test(name))
        .flatMap(([, text]) => packageDeclarations(preamble(text)?.text ?? texWithoutComments(text)));
    const beforeClass = [];
    const afterClass = [];
    const beforeBody = [];
    const updates = new Map();
    const edits = [];

    function configure(name, options, placement) {
        const declaration = declarations.find(item => item.names.includes(name));
        if (declaration) {
            const updated = options(declaration.options);
            if (updated.join(",") !== declaration.options.join(",")) {
                if (!updates.has(declaration)) updates.set(declaration, new Map());
                updates.get(declaration).set(name, updated);
            }
            return;
        }
        const attached = attachedDeclarations.find(item => item.names.includes(name));
        if (attached) {
            const missing = options(attached.options).filter(option => !attached.options.includes(option));
            if (missing.length) beforeClass.push(`\\PassOptionsToPackage{${missing.join(",")}}{${name}}`);
            if (name === "fontenc" && missing.includes("T2A")) {
                beforeBody.push(String.raw`\renewcommand{\encodingdefault}{T2A}\AtBeginDocument{\fontencoding{T2A}\selectfont}`);
            }
        } else {
            placement.push(packageCommand("RequirePackage", [name], options([])));
        }
    }

    if (!declarations.some(item => item.names.includes("cmap")) && !attachedDeclarations.some(item => item.names.includes("cmap"))) {
        beforeClass.push(String.raw`\RequirePackage{cmap}`);
    }
    // CM-Super scales genuine bundled design-size metrics to arbitrary sizes.
    // If the author selected a particular mode, keep that package option.
    const type1ecOptions = [...new Set([...declarations, ...attachedDeclarations]
        .filter(item => item.names.includes("type1ec")).flatMap(item => item.options))];
    beforeClass.push(packageCommand("RequirePackage", ["type1ec"], type1ecOptions));
    configure("fontenc", options => [...options.filter(option => option !== "T2A"), "T2A"], afterClass);
    configure("inputenc", () => ["utf8"], afterClass);
    configure("babel", options => {
        if (languageOptions.length) return [...options.filter(option => !languageOptions.includes(option)), ...languageOptions];
        if (options.some(option => /^(?:main\s*=\s*)?russian$/.test(option))) return options;
        return options.length ? ["russian", ...options] : ["english", "russian"];
    }, beforeBody);

    for (const [declaration, options] of updates) {
        edits.push({ ...declaration, text: declaration.names.map(name => packageCommand(declaration.command, [name], options.get(name) ?? declaration.options)).join("\n") });
    }
    source = applySourceEdits(source, edits);
    const updated = preamble(source);
    const updatedClass = /(?<!\\)\\documentclass\s*(?:\[[^\]]*\])?\s*\{[^{}]*\}/.exec(updated.text);
    const inserts = new Map();
    for (const [offset, text] of [
        [updatedClass.index, beforeClass.length ? beforeClass.join("\n") + "\n" : ""],
        [updatedClass.index + updatedClass[0].length, afterClass.length ? "\n" + afterClass.join("\n") + "\n" : ""],
        [updated.end, beforeBody.length ? beforeBody.join("\n") + "\n" : ""],
    ]) inserts.set(offset, (inserts.get(offset) ?? "") + text);
    return applySourceEdits(source, [...inserts].map(([offset, text]) => ({ start: offset, end: offset, text })));
}

const mathUnicode = {
    "−": "-", "≤": "\\leq", "≥": "\\geq", "≠": "\\neq", "≈": "\\approx", "≃": "\\simeq", "≡": "\\equiv",
    "∞": "\\infty", "∝": "\\propto", "∈": "\\in", "∉": "\\notin", "∪": "\\cup", "∩": "\\cap",
    "⊂": "\\subset", "⊃": "\\supset", "⊆": "\\subseteq", "⊇": "\\supseteq", "∅": "\\emptyset",
    "∑": "\\sum", "∏": "\\prod", "∫": "\\int", "∂": "\\partial", "∇": "\\nabla", "√": "\\surd", "ℓ": "\\ell",
    "←": "\\leftarrow", "→": "\\rightarrow", "↔": "\\leftrightarrow", "⇒": "\\Rightarrow", "⇔": "\\Leftrightarrow",
    "α": "\\alpha", "β": "\\beta", "γ": "\\gamma", "δ": "\\delta", "ε": "\\varepsilon", "ζ": "\\zeta", "η": "\\eta",
    "θ": "\\theta", "ι": "\\iota", "κ": "\\kappa", "λ": "\\lambda", "μ": "\\mu", "ν": "\\nu", "ξ": "\\xi",
    "π": "\\pi", "ρ": "\\rho", "σ": "\\sigma", "τ": "\\tau", "υ": "\\upsilon", "φ": "\\varphi", "χ": "\\chi", "ψ": "\\psi", "ω": "\\omega",
    "Γ": "\\Gamma", "Δ": "\\Delta", "Θ": "\\Theta", "Λ": "\\Lambda", "Ξ": "\\Xi", "Π": "\\Pi", "Σ": "\\Sigma", "Υ": "\\Upsilon", "Φ": "\\Phi", "Ψ": "\\Psi", "Ω": "\\Omega",
};

function unicodeDeclarations(text, project) {
    const commands = [];
    const declare = (character, value) => {
        const code = character.codePointAt(0).toString(16).toUpperCase().padStart(4, "0");
        if (project.includes(character) && !new RegExp(`\\\\DeclareUnicodeCharacter\\s*\\{${code}\\}`, "i").test(text)) {
            commands.push(`\\DeclareUnicodeCharacter{${code}}{${value}}`);
        }
    };
    for (const [character, value] of Object.entries(mathUnicode)) declare(character, `\\ensuremath{${value}}`);
    for (const character of ["\u2009", "\u202f"]) declare(character, String.raw`\,`);
    // pdfTeX's T2A encoding predates the ruble sign. Render the sign with the
    // current font and retain the original Unicode character when copying PDF text.
    if (project.includes("₽") && !/\\DeclareUnicodeCharacter\s*\{20BD\}/i.test(text)) {
        commands.push(String.raw`\DeclareRobustCommand{\AstrolabeRuble}{\leavevmode\pdfliteral direct {/Span << /ActualText <FEFF20BD> >> BDC}\rlap{\raisebox{.32ex}{\rule{.58em}{.09ex}}}P\pdfliteral direct {EMC}}`);
        declare("₽", String.raw`\AstrolabeRuble`);
    }
    return commands;
}

function russianListingsSetup(project) {
    const letters = "АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ";
    const macros = "A B V G D E YO ZH Z I ISHRT K L M N O P R S T U F H C CH SH SHCH HRDSN ERY SFTSN EREV YU YA".split(" ");
    const mappings = [...letters].flatMap((letter, index) => [
        `{${letter}}{{\\CYR${macros[index]}}}1`,
        `{${letter.toLowerCase()}}{{\\cyr${macros[index].toLowerCase()}}}1`,
    ]);
    const symbols = { "№": "\\textnumero", "«": "\\guillemetleft", "»": "\\guillemetright", "—": "\\textemdash", "–": "\\textendash", "…": "\\textellipsis", "“": "\\textquotedblleft", "”": "\\textquotedblright", "‘": "\\textquoteleft", "’": "\\textquoteright", "°": "\\textdegree", "§": "\\textsection", "•": "\\textbullet" };
    for (const [character, value] of Object.entries(symbols)) {
        if (project.includes(character)) mappings.push(`{${character}}{{${value}}}1`);
    }
    for (const [character, value] of Object.entries({ ...mathUnicode, "×": "\\times", "÷": "\\div", "±": "\\pm" })) {
        if (project.includes(character)) mappings.push(`{${character}}{{\\ensuremath{${value}}}}1`);
    }
    if (project.includes("₽") && !/\\DeclareUnicodeCharacter\s*\{20BD\}/i.test(project)) mappings.push(String.raw`{₽}{{\AstrolabeRuble}}1`);
    // Establish defaults before listings' own user-configurable literate rules.
    const defaults = ["showstringspaces=false", "columns=fullflexible", "keepspaces=true", "upquote=true"].filter(option => !new RegExp(`\\b${option.split("=")[0]}\\s*=`).test(project));
    // The pinned listings decoder's starred literate mode intentionally skips
    // user replacements in comments and strings. UTF-8 decoding must work there
    // too, so register our character tokens independently of that mode.
    return String.raw`\makeatletter
\@ifpackageloaded{listings}{%
\def\AstrolabeListingsUTF#1#2#3{%
  \ifx\relax#2\@empty\else
    \lst@CArgX #1\relax\lst@CDef {}{%
      \ifx\lst@OutputBox\@gobble\else
        \lst@XPrintToken \let\lst@scanmode\lst@scan@m
        \lst@token{#2}\lst@length#3\relax \lst@XPrintToken
      \fi
      \lst@CArgEmptyGobble
    }\@empty
    \expandafter\AstrolabeListingsUTF
  \fi}%
\lstset{${defaults.join(",")}}%
\lst@AddToHookAtTop{SelectCharTable}{\AstrolabeListingsUTF${mappings.join("")}{}\relax\z@}}{}
\makeatother`;
}

function cyrillicFontFallbacks(text) {
    const fallbacks = new Set();
    const roles = {
        lmodern: ["rm", "sf", "tt"], times: ["rm", "sf", "tt"],
        mathptmx: ["rm"], helvet: ["sf"], courier: ["tt"],
        "libertinus-type1": ["tt"],
    };
    const supported = {
        "libertinus-type1": ["rm", "sf"], paratype: ["rm", "sf", "tt"], dejavu: ["rm", "sf", "tt"],
        PTSerif: ["rm"], PTSans: ["sf"], PTMono: ["tt"], DejaVuSerif: ["rm"], DejaVuSans: ["sf"], DejaVuSansMono: ["tt"],
    };
    for (const { names } of packageDeclarations(text)) {
        for (const name of names) {
            for (const role of supported[name] ?? []) fallbacks.delete(role);
            for (const role of roles[name] ?? []) fallbacks.add(role);
        }
    }
    const family = { rm: "cmr", sf: "cmss", tt: "cmtt" };
    return [...fallbacks].map(role => `\\renewcommand{\\${role}default}{${family[role]}}`);
}

function prepareRussianSource(source, files) {
    let textFiles = projectTextFiles(files);
    const russian = cyrillic.test(transformOutsideLiterals(source, texWithoutComments)) ||
        textFiles.some(([name, text]) => cyrillic.test(/\.(?:tex|sty|cls|ltx|bib|bbl|tikz)$/i.test(name) ? transformOutsideLiterals(text, texWithoutComments) : text));
    if (!russian) {
        const info = preamble(source);
        if (!info) return { source, notices: [] };
        const project = [source, ...textFiles.map(([, text]) => text)].join("\n");
        const declarations = unicodeDeclarations([info.text, ...textFiles.map(([, text]) => text)].join("\n"), project);
        if (!declarations.length) return { source, notices: [] };
        return {
            source: source.slice(0, info.end) + declarations.join("\n") + "\n" + source.slice(info.end),
            notices: ["Для используемых символов Unicode добавлены определения pdfLaTeX."],
        };
    }

    source = normalizeCyrillic(source);
    const encoder = new TextEncoder();
    for (const [name, text] of textFiles) {
        if (!/\.(?:tex|sty|cls|ltx|bib|bbl|tikz)$/i.test(name)) continue;
        const normalized = normalizeCyrillic(text);
        if (normalized !== text) files[name] = encoder.encode(normalized);
    }
    textFiles = projectTextFiles(files);
    const adapted = adaptUnicodePreamble(source);
    if (adapted.error) return adapted;
    source = configureRussianPackages(adapted.source, textFiles, adapted.languages);
    const info = preamble(source);
    if (!info) return { source, notices: [] };
    const project = [source, ...textFiles.map(([, text]) => text)].join("\n");
    const declarations = unicodeDeclarations([info.text, ...textFiles.map(([, text]) => text)].join("\n"), project);
    const existingPackages = packageDeclarations(info.text).flatMap(item => item.names);
    const fonts = adapted.fonts.filter(command => !packageDeclarations(command).some(item => item.names.some(name => existingPackages.includes(name))));
    const fallbacks = cyrillicFontFallbacks([info.text, ...textFiles.map(([, text]) => text), ...fonts].join("\n"));
    if (/\\(?:begin\s*\{(?:verbatim\*?|Verbatim\*?|lstlisting)\}|verb\*?[^A-Za-z]|lstinputlisting\b|lstinline\b)/.test(project) && !existingPackages.includes("upquote")) {
        declarations.unshift(String.raw`\RequirePackage{upquote}`);
    }
    if (/\\(?:begin\s*\{lstlisting\}|lstinputlisting\b|lstinline\b)/.test(project)) {
        const packages = packageDeclarations(info.text);
        if (!packages.some(item => item.names.includes("listings")) && !textFiles.some(([, text]) => packageDeclarations(texWithoutComments(text)).some(item => item.names.includes("listings")))) {
            declarations.unshift(String.raw`\RequirePackage{listings}`);
        }
        declarations.push(russianListingsSetup(project));
    }
    source = source.slice(0, info.end) + [...fonts, ...fallbacks, ...declarations].join("\n") + "\n" + source.slice(info.end);
    return {
        source,
        notices: ["Для русского текста настроены UTF-8, T2A, кириллица и русский язык.", ...(adapted.notice ? [adapted.notice] : []), ...(fallbacks.length ? ["Для начертаний без поддержки T2A выбраны совместимые шрифты Computer Modern."] : [])],
    };
}

function sourceWithListingsColor(source, result) {
    if (!result.error?.includes("Undefined control sequence") ||
        !/\\lst@[A-Za-z@]+\s*->\s*\\color\b/.test(result.log ?? "")) return null;

    const uncommented = texWithoutComments(source);
    const documentStart = uncommented.search(/(?<!\\)\\begin\s*\{\s*document\s*\}/);
    if (documentStart < 0) return null;

    const preamble = uncommented.slice(0, documentStart);
    const declarations = preamble.matchAll(/\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*\])?\s*\{([^}]*)\}/g);
    for (const [, packages] of declarations) {
        if (packages.split(",").some(name => name.trim() === "xcolor")) return null;
    }

    return source.slice(0, documentStart) + String.raw`\usepackage{xcolor}` + source.slice(documentStart);
}

function unknownListingsKey(result) {
    const log = result.log ?? "";
    const firstError = /^(?:[^\r\n]+?:\d+:[ \t]*|![ \t]+)([^\r\n]+(?:\r?\n(?![ \t]*\r?\n)[^\r\n]+)*)/m.exec(log);
    const summary = (result.error ?? "").replace(/^.*?:\d+:[ \t]*/, "");
    // TeX wraps long diagnostic lines, including inside the key or family name.
    const diagnostic = (firstError?.[1] ?? summary).replace(/\r?\n/g, "").trim();
    const namedFamily = /^Package xkeyval Error:\s*[`'‘]([A-Za-z0-9_-]{1,64})['’]\s+undefined in families\s*[`'‘]lst['’](?:\.|$)/.exec(diagnostic);
    if (namedFamily) return namedFamily[1];

    // Plain keyval omits the family. A retry can only define the key for listings.
    const unnamedFamily = /^Package keyval Error:\s*([A-Za-z0-9_-]{1,64})\s+undefined\./.exec(diagnostic);
    return unnamedFamily && /\blistings\.sty\b/.test(log) ? unnamedFamily[1] : null;
}

function recoverStarredListings(source, result) {
    if (!/Invalid UTF-8 byte sequence/i.test((result.error ?? "") + "\n" + (result.log ?? "")) || !/\blistings\.sty\b/.test(result.log ?? "")) return null;
    const info = preamble(source);
    if (!info) return null;
    const edits = [];
    const literals = literalRanges(source);
    const inspect = (text, offset) => {
        for (const match of text.matchAll(/\bliterate\s*=\s*\*/g)) {
            const star = offset + match.index + match[0].length - 1;
            edits.push({ start: star, end: star + 1, text: " " });
        }
    };
    for (const match of info.text.matchAll(/\bliterate\s*=\s*\*/g)) {
        if (!literals.some(([start, end]) => match.index >= start && match.index < end)) inspect(match[0], match.index);
    }
    for (const match of source.slice(info.end).matchAll(/(?<!\\)\\(?:begin\s*\{lstlisting\}|lstinputlisting\b|lstinline\b)\s*\[([^\]\r\n]*)\]/g)) {
        const start = info.end + match.index;
        if (literals.some(([left, right]) => start > left && start < right)) continue;
        inspect(match[1], start + match[0].indexOf("[") + 1);
    }
    return edits.length ? {
        id: "listings:utf8-star",
        source: applySourceEdits(source, edits),
        notice: "Для совместимости с UTF-8 правила literate применены также к комментариям и строкам кода.",
    } : null;
}

function recoverListings(source, result) {
    const key = unknownListingsKey(result);
    if (key !== null) {
        const documentClass = texWithoutComments(source).search(/(?<!\\)\\documentclass\b/);
        if (documentClass < 0) return null;

        // Register only this missing listings key, even when the class loads the package.
        const definition = String.raw`\ifcsname KV@lst@\detokenize{${key}}\endcsname\else\csname lst@Key\endcsname{\detokenize{${key}}}\relax[]{}\fi`;
        const hook = String.raw`\AddToHook{package/listings/after}{${definition}}`;
        return {
            id: `listings:${key}`,
            source: source.slice(0, documentClass) + hook + source.slice(documentClass),
            notice: `В настройках listings пропущен неподдерживаемый параметр ${key}.`,
        };
    }

    const unicodeRepair = recoverStarredListings(source, result);
    if (unicodeRepair) return unicodeRepair;

    const sourceWithColor = sourceWithListingsColor(source, result);
    return sourceWithColor === null ? null : {
        id: "xcolor",
        source: sourceWithColor,
        notice: "Для цветного оформления listings подключён пакет xcolor.",
    };
}

window.startLaTeX = async ({ source, mainFile, files, maximumPDFBytes }) => {
    const recentMessages = [];
    const firstDiagnostics = [];
    const recentDiagnostics = [];
    let normalizationNotices = [];
    try {
        const additionalFiles = Object.create(null);
        for (const [name, base64] of Object.entries(files)) {
            additionalFiles[name] = Uint8Array.from(atob(base64), character => character.charCodeAt(0));
        }
        const prepared = prepareRussianSource(source, additionalFiles);
        if (prepared.error) {
            native.postMessage({ kind: "error", error: prepared.error.slice(0, 1000), log: prepared.error });
            return;
        }
        source = prepared.source;
        normalizationNotices = prepared.notices;
        const { packages, needsCyrillicFonts } = projectDependencies(source, additionalFiles);
        compiler = new SiglumCompiler({
            bundlesUrl: release + "bundles",
            wasmUrl: release + "wasm/busytex.wasm",
            jsUrl: release + "wasm/busytex.js",
            workerUrl: release + "worker.js",
            xzwasmUrl: release + "xzwasm.js",
            ctanProxyUrl: release.slice(0, -1),
            enableLazyFS: false,
            enableDocCache: false,
            eagerBundles: needsCyrillicFonts ? ["cm-super"] : [],
            maxRetries: 24,
            onLog(message) {
                const line = String(message).slice(0, 4000);
                recentMessages.push(line);
                if (recentMessages.length > 12) recentMessages.shift();
                if (line.startsWith("[TeX ERR]")) {
                    if (firstDiagnostics.length < 8) firstDiagnostics.push(line);
                    recentDiagnostics.push(line);
                    if (recentDiagnostics.length > 8) recentDiagnostics.shift();
                }
            },
        });
        await compiler.init();
        if (packages.length) await compiler.ctanFetcher.batchFetchPackages(packages);
        const options = { engine: "pdflatex", mainFile, additionalFiles, useCache: false };
        let result = await compiler.compile(source, options);
        const repairs = new Map();
        for (let attempt = 0; !result.success && attempt < maximumListingsRepairs; attempt++) {
            const repair = recoverListings(source, result);
            if (repair === null || repairs.has(repair.id)) break;
            recentMessages.length = 0;
            firstDiagnostics.length = 0;
            recentDiagnostics.length = 0;
            repairs.set(repair.id, repair.notice);
            source = repair.source;
            result = await compiler.compile(source, options);
        }
        if (!result.success) {
            const log = [...normalizationNotices, ...repairs.values(), result.log, ...new Set([...firstDiagnostics, ...recentDiagnostics]), ...recentMessages].filter(Boolean).join("\n");
            native.postMessage({ kind: "error", error: String(result.error).slice(0, 1000), log: compilerLog(log) });
        } else if (result.pdf.length > maximumPDFBytes) {
            native.postMessage({ kind: "tooLarge" });
        } else {
            const notices = [...normalizationNotices, ...repairs.values()];
            const repairNotice = notices.length ? notices.join("\n") + "\n\n" : "";
            native.postMessage({ kind: "pdf", base64: encode(result.pdf), log: repairNotice + compilerLog(result.log) });
        }
    } catch (error) {
        native.postMessage({ kind: "runtimeError", error: String(error).slice(0, 1000), log: compilerLog([...normalizationNotices, ...new Set([...firstDiagnostics, ...recentDiagnostics]), ...recentMessages].join("\n")) });
    } finally {
        compiler?.terminate();
        compiler = undefined;
    }
};

window.stopLaTeX = () => compiler?.terminate();
native.postMessage({ kind: "ready" });
