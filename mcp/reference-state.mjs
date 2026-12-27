import fs from 'node:fs';
import path from 'node:path';

function modified(file) {
    const stat = fs.statSync(file, { bigint: true, throwIfNoEntry: false });
    return stat?.isFile() && stat.size > 0n ? stat.mtimeNs : undefined;
}

function read(file) {
    return fs.existsSync(file) ? fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '') : '';
}

// Match the build fingerprints used by prepare-references.ps1 without opening the databases.
export function referenceState(clientDir) {
    const unprepared = { state: 'unprepared', message: 'Check the client configuration and selected packages, then run prepare_client.' };
    if (typeof clientDir !== 'string' || !path.isAbsolute(clientDir)) return unprepared;
    try {
        const { version, packages } = JSON.parse(read(path.join(clientDir, 'client.json')));
        if (typeof version !== 'string' || !/^\d+(?:\.\d+)+$/.test(version) ||
            !Array.isArray(packages) || !packages.length ||
            packages.some(p => typeof p !== 'string' || !/^[\w-]+(?:[. ][\w-]+)*$/.test(p) || /^bin$/i.test(p)) ||
            modified(path.join(clientDir, 'mcp', 'd365fo-mcp.json')) === undefined) return unprepared;

        const build = { state: 'build', message: 'Run build_and_test for the pending or incomplete build before refreshing exact references.' };
        const dir = path.join(clientDir, 'build');
        if (fs.existsSync(path.join(dir, 'needs-build'))) return build;
        const stamps = new Map();
        for (const pkg of packages) {
            const stamp = read(path.join(dir, 'projects', pkg, 'good-build.txt'));
            if (!stamp.trim()) return build;
            stamps.set(pkg, stamp);
        }

        const standard = modified(path.resolve(clientDir, '..', '..', 'versions', version, 'references.db'));
        if (standard === undefined) return { state: 'standard', message: `Run prepare_references for Dynamics ${version}, then refresh_references for this client.` };
        const stale = { state: 'stale', message: 'Exact references are missing or out of date. Run refresh_references.' };
        const database = modified(path.join(clientDir, 'mcp', 'data', 'references.db'));
        if (database === undefined || database < standard) return stale;
        const refs = path.join(dir, 'references');
        for (const [pkg, stamp] of stamps) {
            // Stamps are saved before the final merge. An interrupted merge leaves an older database.
            const file = modified(path.join(refs, pkg + '.xref'));
            if (file === undefined || database < file || read(path.join(refs, pkg + '.txt')) !== stamp) return stale;
        }
        const selected = new Set(packages.map(p => p.toLowerCase() + '.xref'));
        if (fs.readdirSync(refs).some(f => /\.xref$/i.test(f) && !selected.has(f.toLowerCase()))) return stale;
        return { state: 'ready', message: 'Exact references are current for the last successful build.' };
    } catch {
        return unprepared;
    }
}

if (import.meta.main) console.log(JSON.stringify(referenceState(process.argv[2])));
