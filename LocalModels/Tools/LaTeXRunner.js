import { SiglumCompiler } from "./engine.js";

const release = new URL(".", location.href).href;
const native = window.webkit.messageHandlers.latexResult;
const maximumListingsRepairs = 6;
let compiler;

function logTail(log) {
    return String(log ?? "").slice(-16000);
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
    let hasLibertinus = false;
    const inspect = text => {
        const preamble = text.split(/\\begin\s*\{document\}/, 1)[0].replace(/(^|[^\\])%.*$/gm, "$1");
        if (/\\(?:usepackage|RequirePackage)\s*\[[^\]]*\b(?:T2A|T2B|T2C|X2)\b[^\]]*\]\s*\{\s*fontenc\s*\}/.test(preamble)) {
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
        if (/\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*\])?\s*\{[^}]*\blibertinus-type1\b/.test(preamble)) {
            hasLibertinus = true;
        }
    };
    inspect(source);
    const decoder = new TextDecoder();
    for (const [name, content] of Object.entries(files)) {
        if (/\.(tex|sty|cls|ltx)$/i.test(name)) inspect(decoder.decode(content.subarray(0, 65536)));
    }
    return { packages: [...packages], needsCyrillicFonts: packages.has("cyrillic") && !hasLibertinus };
}

function texWithoutComments(source) {
    // Keep source offsets and line numbers when ignoring comments.
    return source.replace(/\\[%\\]|%[^\r\n]*/g, match => match[0] === "%" ? " ".repeat(match.length) : match);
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

    const sourceWithColor = sourceWithListingsColor(source, result);
    return sourceWithColor === null ? null : {
        id: "xcolor",
        source: sourceWithColor,
        notice: "Для цветного оформления listings подключён пакет xcolor.",
    };
}

window.startLaTeX = async ({ source, mainFile, files, maximumPDFBytes }) => {
    const recentMessages = [];
    const diagnostics = [];
    try {
        const additionalFiles = Object.create(null);
        for (const [name, base64] of Object.entries(files)) {
            additionalFiles[name] = Uint8Array.from(atob(base64), character => character.charCodeAt(0));
        }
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
                const line = String(message).slice(-1000);
                recentMessages.push(line);
                if (recentMessages.length > 12) recentMessages.shift();
                if (line.startsWith("[TeX ERR]")) {
                    diagnostics.push(line);
                    if (diagnostics.length > 8) diagnostics.shift();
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
            diagnostics.length = 0;
            repairs.set(repair.id, repair.notice);
            source = repair.source;
            result = await compiler.compile(source, options);
        }
        if (!result.success) {
            const log = [result.log, ...diagnostics, ...recentMessages].filter(Boolean).join("\n");
            native.postMessage({ kind: "error", error: String(result.error).slice(0, 1000), log: logTail(log) });
        } else if (result.pdf.length > maximumPDFBytes) {
            native.postMessage({ kind: "tooLarge" });
        } else {
            const repairNotice = repairs.size ? [...repairs.values()].join("\n") + "\n\n" : "";
            native.postMessage({ kind: "pdf", base64: encode(result.pdf), log: repairNotice + logTail(result.log) });
        }
    } catch (error) {
        native.postMessage({ kind: "runtimeError", error: String(error).slice(0, 1000), log: logTail(recentMessages.join("\n")) });
    } finally {
        compiler?.terminate();
        compiler = undefined;
    }
};

window.stopLaTeX = () => compiler?.terminate();
native.postMessage({ kind: "ready" });
