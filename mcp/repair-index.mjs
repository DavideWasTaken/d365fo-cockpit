// prepare-mcp.ps1 sends the package and model from each selected descriptor, including read-only ones.
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const config = process.env.D365FO_CONFIG;
const dir = path.dirname(config);
const { environment, index } = JSON.parse(fs.readFileSync(config, 'utf8'));
const d365fo = path.join(process.env.D365_ROOT || 'C:\\D365', 'tools', 'mcp', 'node_modules', 'd365fo-mcp', 'dist');
const load = name => import(pathToFileURL(path.join(d365fo, name)));
const models = JSON.parse(fs.readFileSync(0, 'utf8'));
const manifest = path.resolve(dir, index.metadataPath, '.extract-manifest.json');
const extracted = new Set(JSON.parse(fs.readFileSync(manifest, 'utf8')).customModels);

// The bulk extractor also skips these XMLs in models it otherwise covers. Only scan
// the three folders themselves, never the label translations under LabelResources.
const extraTypes = new Map([['AxTile', 'tile'], ['AxLabelFile', 'labelfile'], ['AxReference', 'reference']]);
function extraFiles(folder) {
    const files = [];
    for (const name of extraTypes.keys()) {
        const dir = path.join(folder, name);
        if (!fs.existsSync(dir)) continue;
        for (const item of fs.readdirSync(dir, { withFileTypes: true })) {
            if (item.isFile() && /\.xml$/i.test(item.name)) files.push(path.join(dir, item.name));
        }
    }
    return files;
}

function symbolCheck(db) {
    // A malformed extension can have a bare symbol but no searchable extension members.
    const query = db.prepare(`
        SELECT s.type, s.name FROM symbols s
        WHERE s.model = ? AND s.file_path = ? COLLATE NOCASE
        AND (s.type NOT LIKE '%-extension' OR EXISTS (
            SELECT 1 FROM extension_metadata e
            WHERE e.model = s.model AND e.extension_name = s.name AND e.extension_type = s.type
        )) LIMIT 1`);
    return (model, file) => {
        if (!/\.xml$/i.test(file)) return true; // Label translations have a separate database.
        const row = query.get(model, file);
        // For these three types update_symbol_index uses the XML file stem, including any dots.
        const type = extraTypes.get(path.basename(path.dirname(file)));
        return row && (!type || (row.type === type && row.name === path.parse(file).name));
    };
}

const db = new DatabaseSync(path.resolve(dir, index.dbPath), { readOnly: true });
const symbols = db.prepare('SELECT 1 FROM symbols WHERE model = ? LIMIT 1');
const recorded = db.prepare('SELECT file_path, mtime_ms FROM indexed_files WHERE model = ?');
const hasSymbol = symbolCheck(db);
const missing = [], partial = [];
for (const { package: pkg, model } of models) {
    const folder = path.join(environment.packagePath, pkg, model);
    if (extracted.has(model) && symbols.get(model)) {
        const files = extraFiles(folder).filter(file => !hasSymbol(model, file));
        if (files.length) partial.push({ model, files });
        continue;
    }
    // Extension-only models can be absent from the current extraction even if an old
    // metadata directory survived. Files already repaired are recorded separately.
    await load('bootstrapEnv.js');
    const { listModelFiles } = await load('tools/sdlc/modelReindex.js');
    const all = listModelFiles(folder);
    if (!all.length) console.log('No indexable files: ' + model);
    const known = new Map(recorded.all(model).map(row => [row.file_path.toLowerCase(), row.mtime_ms]));
    const files = all.filter(file => known.get(file.toLowerCase()) !== fs.statSync(file).mtimeMs || !hasSymbol(model, file));
    if (files.length) missing.push({ model, files });
}
db.close();
if (missing.length) console.log('Missing from index: ' + missing.map(item => item.model).join(', '));
if (partial.length) console.log('Missing XML symbols in: ' + partial.map(item => item.model).join(', '));
if (missing.length || partial.length) {
    await load('bootstrapEnv.js');
    await repair([...missing, ...partial]);
}

async function repair(pending) {
    // Use the installed update_symbol_index handler directly. Only the local symbol index is needed.
    const { XppSymbolIndex } = await load('metadata/symbolIndex.js');
    const { updateSymbolIndexTool } = await load('tools/sdlc/updateSymbolIndex.js');
    const symbolIndex = new XppSymbolIndex(path.resolve(dir, index.dbPath), path.resolve(dir, index.labelsDbPath));
    try {
        const hasSymbol = symbolCheck(symbolIndex.db);
        for (const { model, files } of pending) {
            const result = await updateSymbolIndexTool({ filePath: files }, { symbolIndex });
            if (result.isError) throw new Error(model + ': ' + result.content[0]?.text);
            // A partially successful update does not set isError. Verify each file the model scan found.
            const indexed = symbolIndex.getIndexedFileMtimes(model);
            const absent = files.filter(file => !indexed.has(file.toLowerCase()) || !hasSymbol(model, file));
            if (absent.length) throw new Error(model + ': missing after re-indexing: ' + absent.join(', '));
            console.log('Re-indexed ' + model + ', files checked: ' + files.length);
        }
    } finally {
        symbolIndex.close();
    }
}
