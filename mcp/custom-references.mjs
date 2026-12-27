// The general where-used list can fill up with standard callers before the first client row.
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const dist = path.join(process.env.D365_ROOT || 'C:\\D365', 'tools', 'mcp', 'node_modules', 'd365fo-mcp', 'dist');
const load = name => import(pathToFileURL(path.join(dist, name)));

// Match the same paths as the installed provider, including metadata twins and
// extension members. Deduplicate target IDs, never distinct calls to the same target.
function query(db, { exact, patterns }, prefixRange, packages, limit) {
    const searches = ['SELECT Id, Path FROM Names WHERE Path COLLATE NOCASE IN (SELECT value FROM json_each(?))'];
    const values = [JSON.stringify(exact)];
    for (const { prefix, like } of patterns) {
        const { lo, hi } = prefixRange(prefix);
        searches.push('SELECT Id, Path FROM Names WHERE Path >= ? COLLATE NOCASE AND Path < ? COLLATE NOCASE'
            + (like ? " AND Path LIKE ? ESCAPE '\\'" : ''));
        values.push(lo, hi);
        if (like) values.push(like);
    }
    return db.prepare(`
        WITH targets AS (${searches.join(' UNION ')})
        SELECT m.Module AS sourceModule, src.Path AS sourcePath, r.Line AS line, r."Column" AS "column",
               t.Path AS targetPath, r.Kind AS kind, count(*) OVER () AS total
        FROM targets t
        CROSS JOIN "References" r INDEXED BY ReferencesTarget ON r.TargetId = t.Id
        CROSS JOIN Names src ON src.Id = r.SourceId
        CROSS JOIN Modules m ON m.Id = src.ModuleId
        WHERE m.Module COLLATE NOCASE IN (SELECT value FROM json_each(?))
        ORDER BY sourceModule, sourcePath, line, "column", targetPath
        LIMIT ?`).all(...values, JSON.stringify(packages), limit);
}

async function clientSection(dir, args, limit) {
    const config = JSON.parse(fs.readFileSync(path.join(dir, 'd365fo-mcp.json'), 'utf8').replace(/^\uFEFF/, ''));
    const packages = config.environment.customModels;
    if (!Array.isArray(packages) || !packages.length) return '';
    const { findReferencesTool } = await load('tools/analysis/findReferences.js');
    const { referenceTargets, prefixRange, categorizeReference } = await load('xref/xrefPaths.js');
    const { openXrefSqliteReadOnly } = await load('xref/sqliteXrefProvider.js');
    const db = openXrefSqliteReadOnly(path.join(dir, 'data', 'references.db'));
    let symbols;
    try {
        // Let the same tool resolve owners, bare methods and [ExtensionOf] declarations.
        // Collect only hits from this provider. A text-search fallback is never client-scoped.
        const rows = [];
        let total = 0;
        const symbolIndex = {
            getReadDb: () => symbols ??= new DatabaseSync(path.join(dir, 'data', 'xpp-metadata.db'), { readOnly: true }),
        };
        const xrefSqlite = {
            isReady: true, xrefAvailable: true,
            findReferences(target) {
                const hits = query(db, referenceTargets(target), prefixRange, packages, limit);
                total += hits[0]?.total ?? 0;
                rows.push(...hits.slice(0, limit - rows.length));
                return { references: hits.map(r => ({ ...r, referenceType: categorizeReference(r.kind, r.targetPath) })) };
            },
        };
        await findReferencesTool({ params: { arguments: args } }, { symbolIndex, xrefSqlite }, 'full');
        if (!rows.length) return '';
        const clean = value => value.replace(/[`\r\n]/g, ' ');
        return [
            '## Client references',
            `**${total} occurrence${total === 1 ? '' : 's'}** in the configured packages (showing ${rows.length}). These overlap the full search below.`,
            '',
            ...rows.map(r => `- \`${clean(r.sourceModule)}\` \`${clean(r.sourcePath)}${r.line ? ':' + r.line + ':' + r.column : ''}\` uses \`${clean(r.targetPath)}\``),
        ].join('\n');
    } finally {
        symbols?.close();
        db.close();
    }
}

export async function withClientReferences(result, args, dir) {
    if (result.isError || !result.content?.some(item => item.type === 'text' && /^_Source: xref SQLite file /m.test(item.text))) return result;
    const { targetName, name, targetType, ownerName, limit = 50 } = args;
    if (!Number.isSafeInteger(limit) || limit < 1) return result;
    try {
        const text = await clientSection(dir, { targetName, name, targetType, ownerName }, Math.min(limit, 500));
        if (text) return { ...result, content: [{ type: 'text', text: text + '\n\n' }, ...result.content] };
    } catch {
        // The extra view is optional. Preserve the native reply even while an index is being replaced.
    }
    return result;
}
