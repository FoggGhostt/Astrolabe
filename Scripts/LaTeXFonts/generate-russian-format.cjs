// Developer-only generator for the pinned BusyTeX pdfLaTeX format.
// The application build uses the generated, checksummed artifact and needs no Node.js.
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const zlib = require('node:zlib');
const crypto = require('node:crypto');
const { execFileSync } = require('node:child_process');

const runtime = path.resolve(process.argv[2] || path.join(__dirname, '../../Vendor/LaTeXRuntime'));
const output = path.resolve(process.argv[3] || path.join(__dirname, 'pdflatex-ru1.fmt.gz'));
const manifest = JSON.parse(fs.readFileSync(path.join(runtime, 'runtime.json')));
if (manifest.releaseId !== 'tl2026-0cc2592f50103429') throw new Error('Unexpected Siglum release');

const packages = {
    'hyphen-russian': '0886909c81731d7a51636f831fac58ff19317d2f1f81a87953090bb13aef9a8a',
    'hyph-utf8': 'bb7ddfa4129050cd5d446ecad5bf033c9be3ee2a5614e0035c344a0323f6d344',
    'hyphen-base': 'fe8136043cf4f3a9b2750066e031fee12e0a2d15724aa484abd0b4ca1fbf6f8b',
    'ruhyphen': '09a5ee8b916df34c038574d78fb090b1a22d479f318c72e554617fa59504b3f7',
};

function verifiedFile(relativePath, sha256) {
    const data = fs.readFileSync(path.join(runtime, relativePath));
    if (crypto.createHash('sha256').update(data).digest('hex') !== sha256) {
        throw new Error(`Checksum mismatch: ${relativePath}`);
    }
    return data;
}

function bundleFile(name) {
    return verifiedFile('bundles/' + name, manifest.files[name].sha256);
}

async function generate() {
    const temporary = fs.mkdtempSync(path.join(os.tmpdir(), 'astrolabe-russian-format.'));
    try {
        for (const [name, digest] of Object.entries(packages)) {
            verifiedFile('api/texlive/' + name, digest);
            execFileSync('python3', ['-c', `
import pathlib, sys, tarfile
with tarfile.open(sys.argv[1]) as archive:
    for member in archive.getmembers():
        if member.isfile() and member.name.startswith('tex/') and '..' not in pathlib.PurePosixPath(member.name).parts:
            destination = pathlib.Path(sys.argv[2]) / member.name
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(archive.extractfile(member).read())
`, path.join(runtime, 'api/texlive', name), temporary]);
        }

        verifiedFile('wasm/busytex.js', manifest.files['wasm/busytex.js'].sha256);
        const busytex = require(path.join(runtime, 'wasm/busytex.js'));
        const logs = [];
        const config = {
            thisProgram: '/bin/busytex', noInitialRun: true, noExitRuntime: true,
            wasmBinary: verifiedFile('wasm/busytex.wasm', manifest.files['wasm/busytex.wasm'].sha256),
            print: text => logs.push(text), printErr: text => logs.push(text),
            preRun: [() => Object.assign(config.ENV ||= {}, {
                TEXMFCNF: '/texlive/texmf-dist/web2c',
                TEXMFROOT: '/texlive',
                TEXMFDIST: '/texlive/texmf-dist',
                TEXMFVAR: '/texlive/texmf-dist/texmf-var',
                TEXMFSYSVAR: '/texlive/texmf-dist/texmf-var',
                TEXMFSYSCONFIG: '/texlive/texmf-dist',
                TEXMFLOCAL: '/texlive/texmf-dist',
                TEXMFHOME: '/texlive/texmf-dist',
                TEXMFCONFIG: '/texlive/texmf-dist',
                TEXMFAUXTREES: '',
                TEXMF: '/texlive/texmf-dist',
                TEXMFDOTDIR: '.',
                TEXINPUTS: '.:/texlive/texmf-dist/tex/latex//:/texlive/texmf-dist/tex/generic//:/texlive/texmf-dist/tex//:',
                TFMFONTS: '.:/texlive/texmf-dist/fonts/tfm//',
                SOURCE_DATE_EPOCH: '1780617600', FORCE_SOURCE_DATE: '1', TZ: 'UTC',
            })],
        };
        const module = await busytex(config);
        const vfs = module.FS;
        const mounted = new Set();
        function put(filename, data) {
            if (mounted.has(filename)) return;
            vfs.mkdirTree(path.posix.dirname(filename));
            vfs.writeFile(filename, data);
            mounted.add(filename);
        }
        for (const name of ['core', 'l3', 'fonts-cm', 'fonts-lm-tfm', 'fonts-lm-type1',
            'fonts-misc', 'dvips', 'extra-maps', 'babel', 'tex-latex-misc', 'tex-generic', 'extra', 'amsmath']) {
            const metadata = JSON.parse(bundleFile(name + '.meta.json'));
            const raw = zlib.gunzipSync(bundleFile(name + '.data.gz'));
            for (const entry of metadata.files) {
                put(entry.path + '/' + entry.name, raw.subarray(entry.start, entry.end));
            }
        }
        function mountPackageFiles(directory) {
            for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
                const filename = path.join(directory, entry.name);
                if (entry.isDirectory()) mountPackageFiles(filename);
                else put('/texlive/texmf-dist/' + path.relative(temporary, filename), fs.readFileSync(filename));
            }
        }
        mountPackageFiles(temporary);

        // Make kpathsea's filename database, preserving mounted package paths.
        const groups = new Map();
        for (const filename of mounted) {
            const directory = path.posix.dirname(filename);
            if (!directory.startsWith('/texlive/texmf-dist')) continue;
            if (!groups.has(directory)) groups.set(directory, []);
            groups.get(directory).push(path.posix.basename(filename));
        }
        vfs.writeFile('/texlive/texmf-dist/ls-R', '% ls-R -- filename database.\n' +
            [...groups.entries()].map(([directory, files]) =>
                '.' + directory.slice('/texlive/texmf-dist'.length) + ':\n' + files.join('\n') + '\n').join('\n'));

        // Preserve the original format's reduced language table and add Russian.
        const languageConfig = '/texlive/texmf-dist/texmf-var/tex/generic/config/language.dat';
        const languages = vfs.readFile(languageConfig, { encoding: 'utf8' }) + '\nrussian loadhyph-ru.tex\n';
        vfs.writeFile(languageConfig, languages);
        vfs.writeFile('/texlive/texmf-dist/tex/generic/config/language.dat', languages);
        module.thisProgram = '/bin/pdflatex';
        const code = module.callMain(['pdflatex', '-ini', '-etex', '-jobname=pdflatex', '-progname=pdflatex',
            '-interaction=nonstopmode', '-halt-on-error', '/texlive/texmf-dist/tex/latex/tex-ini-files/pdflatex.ini']);
        module._flush_streams();
        const log = logs.join('\n');
        if (code !== 0 || !log.includes('T2A Russian hyphenation patterns')) throw new Error(log);
        const format = vfs.readFile('/pdflatex.fmt');
        fs.writeFileSync(output, zlib.gzipSync(format, { level: 9 }));
        console.log(`Generated ${format.length} byte format with English and Russian hyphenation`);
    } finally {
        fs.rmSync(temporary, { recursive: true, force: true });
    }
}

generate().catch(error => { console.error(error); process.exitCode = 1; });
