import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';

const read = file => fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '');
const excluded = name => /^(?:XppMetadata|\$tf)$/i.test(name);
const hash = data => createHash('sha256').update(data).digest('hex').toUpperCase();

// Match SourceDigest.cs without starting PowerShell on each lookup.
export function sourceInputs(source) {
    function visit(dir, prefix, output) {
        for (const entry of fs.readdirSync(dir, {withFileTypes: true})) {
            const file = path.join(dir, entry.name);
            if (entry.isSymbolicLink()) throw new Error('Unexpected link: ' + file);
            if (entry.isDirectory()) {
                if (!excluded(entry.name)) visit(file, prefix + entry.name + '/', output);
            } else if (entry.isFile() && !/\.backup-/i.test(entry.name)) {
                output.push(prefix + entry.name + '\0' + hash(fs.readFileSync(file)) + '\n');
            }
        }
    }
    const result = Object.create(null);
    if (fs.lstatSync(source).isSymbolicLink()) throw new Error('Unexpected link: ' + source);
    for (const entry of fs.readdirSync(source, {withFileTypes: true})) {
        if (entry.isSymbolicLink()) throw new Error('Unexpected link: ' + entry.name);
        if (!entry.isDirectory() || excluded(entry.name)) continue;
        const rows = [];
        visit(path.join(source, entry.name), '', rows);
        result[entry.name] = hash(rows.sort().join(''));
    }
    return result;
}

export function currentBuild(dir) {
    try {
        const build = path.join(dir, 'build');
        if (fs.existsSync(path.join(build, 'needs-build'))) return null;
        const record = JSON.parse(read(path.join(build, 'validation.json')));
        const config = JSON.parse(read(path.join(dir, 'client.json')));
        if (!record.id || !Array.isArray(config.packages) || !config.packages.length || config.version !== record.version ||
            JSON.stringify(config.packages) !== JSON.stringify(record.packages)) return null;
        const inputs = sourceInputs(path.join(dir, 'src', 'Metadata'));
        if (Object.keys(inputs).length !== Object.keys(record.inputs).length ||
            Object.keys(inputs).some(name => inputs[name] !== record.inputs[name])) return null;
        for (const name of config.packages) {
            if (!/^[\w-]+(?:[. ][\w-]+)*$/.test(name) || !inputs[name] || !record.fingerprints[name] ||
                read(path.join(build, 'projects', name, 'good-build.txt')) !== record.fingerprints[name]) return null;
            const output = fs.lstatSync(path.join(dir, 'out', name, 'bin', 'Dynamics.AX.' + name + '.dll'));
            if (!output.isFile() || output.size === 0) return null;
        }
        return record;
    } catch { return null; }
}

export function currentDatabase(dir, record = currentBuild(dir)) {
    try {
        return !!record?.id && fs.existsSync(path.join(dir, 'run', 'database-ready')) &&
            ['runtime-build', 'synchronized'].every(file => read(path.join(dir, 'run', file)) === record.id);
    } catch { return false; }
}
