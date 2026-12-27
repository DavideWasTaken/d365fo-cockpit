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

// The bulk extractor skips models with only extensions. Old JSON files may remain in metadata,
// so check the current extraction as well as the database built from it.
const db = new DatabaseSync(path.resolve(dir, index.dbPath), { readOnly: true });
const symbols = db.prepare('SELECT 1 FROM symbols WHERE model = ? LIMIT 1');
const missing = models.filter(({ model }) => !extracted.has(model) || !symbols.get(model));
db.close();

if (missing.length) {
    await load('bootstrapEnv.js');
    const { listModelFiles } = await load('tools/sdlc/modelReindex.js');
    const pending = [];
    for (const { package: pkg, model } of missing) {
        const files = listModelFiles(path.join(environment.packagePath, pkg, model));
        if (files.length) pending.push({ model, files });
        else console.log('No indexable files: ' + model);
    }
    if (pending.length) await repair(pending);
}

async function repair(pending) {
    console.log('Missing from index: ' + pending.map(item => item.model).join(', '));
    // Use the installed update_symbol_index handler directly. Only the local symbol index is needed.
    const { XppSymbolIndex } = await load('metadata/symbolIndex.js');
    const { updateSymbolIndexTool } = await load('tools/sdlc/updateSymbolIndex.js');
    const symbolIndex = new XppSymbolIndex(path.resolve(dir, index.dbPath), path.resolve(dir, index.labelsDbPath));
    try {
        // A malformed extension can have a bare symbol but no searchable extension members.
        const missingExtension = symbolIndex.db.prepare(`
            SELECT s.file_path FROM symbols s
            LEFT JOIN extension_metadata e ON e.model = s.model AND e.extension_name = s.name AND e.extension_type = s.type
            WHERE s.model = ? AND s.type LIKE '%-extension' AND e.extension_name IS NULL LIMIT 1`);
        for (const { model, files } of pending) {
            const result = await updateSymbolIndexTool({ filePath: files }, { symbolIndex });
            if (result.isError) throw new Error(model + ': ' + result.content[0]?.text);
            // A partially successful update does not set isError. Verify each file the model scan found.
            const indexed = symbolIndex.getIndexedFileMtimes(model);
            const absent = files.filter(file => !indexed.has(file.toLowerCase()));
            if (absent.length) throw new Error(model + ': missing after re-indexing: ' + absent.join(', '));
            const broken = missingExtension.get(model);
            if (broken) throw new Error(model + ': missing extension metadata for ' + broken.file_path);
            console.log('Re-indexed ' + model + ', files checked: ' + files.length);
        }
    } finally {
        symbolIndex.close();
    }
}
