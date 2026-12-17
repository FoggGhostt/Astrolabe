import { SiglumCompiler } from "./engine.js";

const release = new URL(".", location.href).href;
const native = window.webkit.messageHandlers.latexResult;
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
        const result = await compiler.compile(source, { engine: "pdflatex", mainFile, additionalFiles, useCache: false });
        if (!result.success) {
            const log = [result.log, ...diagnostics, ...recentMessages].filter(Boolean).join("\n");
            native.postMessage({ kind: "error", error: String(result.error).slice(0, 1000), log: logTail(log) });
        } else if (result.pdf.length > maximumPDFBytes) {
            native.postMessage({ kind: "tooLarge" });
        } else {
            native.postMessage({ kind: "pdf", base64: encode(result.pdf), log: logTail(result.log) });
        }
    } catch (error) {
        native.postMessage({ kind: "error", error: String(error).slice(0, 1000), log: logTail(recentMessages.join("\n")) });
    } finally {
        compiler?.terminate();
        compiler = undefined;
    }
};

window.stopLaTeX = () => compiler?.terminate();
native.postMessage({ kind: "ready" });
