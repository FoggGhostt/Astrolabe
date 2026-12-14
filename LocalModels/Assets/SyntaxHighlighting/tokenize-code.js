// The app renders these runs as native text. Model output is never evaluated.
function tokenizeCode(source, language) {
    let highlighted;
    if (language === "") {
        highlighted = hljs.highlightAuto(source, [
            "bash", "cpp", "csharp", "css", "go", "java", "javascript", "json",
            "kotlin", "python", "ruby", "rust", "sql", "swift", "typescript", "xml", "yaml"
        ]);
        if (highlighted.relevance < 4) return null;
    } else {
        if (!hljs.getLanguage(language)) return null;
        highlighted = hljs.highlight(source, { language, ignoreIllegals: true });
    }

    const styles = {
        "hljs-keyword": "keyword",
        "hljs-selector-tag": "keyword",
        "hljs-string": "string",
        "hljs-regexp": "string",
        "hljs-addition": "string",
        "hljs-number": "number",
        "hljs-literal": "number",
        "hljs-symbol": "number",
        "hljs-comment": "comment",
        "hljs-doctag": "comment",
        "hljs-title": "name",
        "hljs-built_in": "name",
        "hljs-type": "name",
        "hljs-meta": "name",
        "hljs-name": "name",
        "hljs-attr": "name",
        "hljs-attribute": "name",
        "hljs-deletion": "deletion"
    };
    const entities = { amp: "&", lt: "<", gt: ">", quot: '"', "#x27": "'" };
    const segments = [];
    const scopes = [""];
    const markup = /<span class="([^"]+)">|<\/span>|[^<]+/g;
    let match;
    while ((match = markup.exec(highlighted.value)) !== null) {
        const [part, classes] = match;
        const scope = scopes[scopes.length - 1];
        if (classes) {
            const style = classes.split(" ").map(name => styles[name]).find(Boolean);
            scopes.push(style || scope);
        } else if (part === "</span>") {
            scopes.pop();
        } else {
            const text = part.replace(/&(amp|lt|gt|quot|#x27);/g, (_, key) => entities[key]);
            const previous = segments[segments.length - 1];
            if (previous && previous[0] === scope) {
                previous[1] += text;
            } else {
                segments.push([scope, text]);
            }
        }
    }
    return segments;
}
