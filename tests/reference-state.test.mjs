import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { referenceState } from '../mcp/reference-state.mjs';
import { sourceInputs, currentBuild, currentDatabase } from '../mcp/build-state.mjs';

function fixture(t) {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'cockpit-reference-state-'));
    t.after(() => {
        if (fs.realpathSync(root) === root && path.dirname(root) === os.tmpdir()) fs.rmSync(root, { recursive: true });
    });
    const dir = path.join(root, 'clients', 'Example');
    const standard = path.join(root, 'versions', '10.0.1', 'references.db');
    const database = path.join(dir, 'mcp', 'data', 'references.db');
    const refs = path.join(dir, 'build', 'references');
    function write(file, text = 'fixture') {
        fs.mkdirSync(path.dirname(file), { recursive: true });
        fs.writeFileSync(file, text);
    }
    const packages = ['Shop', 'Vendor Suite'];
    write(path.join(dir, 'client.json'), JSON.stringify({ version: '10.0.1', packages }));
    write(path.join(dir, 'mcp', 'd365fo-mcp.json'), '{}');
    write(standard);
    for (const pkg of packages) {
        write(path.join(dir, 'src', 'Metadata', pkg, 'Descriptor', pkg+'.xml'), '<Model />');
        write(path.join(dir, 'build', 'projects', pkg, 'good-build.txt'), pkg);
        write(path.join(dir, 'out',pkg,'bin','Dynamics.AX.'+pkg+'.dll'));
        write(path.join(refs, pkg + '.txt'), pkg);
        write(path.join(refs, pkg + '.xref'));
    }
    write(path.join(dir, 'build', 'validation.json'), JSON.stringify({
        id: 'fixture', version: '10.0.1', packages, inputs: sourceInputs(path.join(dir, 'src', 'Metadata')),
        fingerprints: Object.fromEntries(packages.map(p => [p, p])),
    }));
    write(database);
    return { dir, standard, database, refs };
}

test('external changes with identical length and timestamp invalidate references and synchronization', t => {
    const {dir} = fixture(t);
    const file = path.join(dir,'src','Metadata','Shop','Descriptor','Shop.xml');
    const stat = fs.statSync(file);
    fs.mkdirSync(path.join(dir,'run'));
    for (const name of ['database-ready','synchronized','runtime-build']) fs.writeFileSync(path.join(dir,'run',name), 'fixture');
    assert.ok(currentDatabase(dir,currentBuild(dir)));
    fs.writeFileSync(file, '<Other />');
    fs.utimesSync(file,stat.atime,stat.mtime);
    expectState(dir, 'build', 'build_and_test');
    assert.equal(currentDatabase(dir,currentBuild(dir)),false);
});

test('a legacy stamp alone cannot certify untracked source', t => {
    const {dir} = fixture(t);
    fs.unlinkSync(path.join(dir, 'build', 'validation.json'));
    expectState(dir, 'build', 'build_and_test');
});

test('a missing or empty DLL invalidates otherwise current references', t => {
    const {dir} = fixture(t);
    const file = path.join(dir,'out','Shop','bin','Dynamics.AX.Shop.dll');
    fs.writeFileSync(file, '');
    expectState(dir, 'build', 'build_and_test');
    fs.unlinkSync(file);
    expectState(dir, 'build', 'build_and_test');
});

function expectState(dir, state, advice) {
    const result = referenceState(dir);
    assert.equal(result.state, state);
    assert.ok(result.message.includes(advice), result.message);
}

test('a current database is ready, and the CLI gives the same JSON', t => {
    const { dir } = fixture(t);
    const result = referenceState(dir);
    assert.equal(result.state, 'ready');
    assert.ok(result.message);
    const script = fileURLToPath(new URL('../mcp/reference-state.mjs', import.meta.url));
    assert.deepEqual(JSON.parse(execFileSync(process.execPath, [script, dir], { encoding: 'utf8' })), result);
});

test('an interrupted database merge leaves current stamps but an older database', t => {
    const { dir, refs, database } = fixture(t);
    const later = fs.statSync(database).mtimeMs / 1000 + 60;
    fs.utimesSync(path.join(refs, 'Vendor Suite.xref'), later, later);
    expectState(dir, 'stale', 'refresh_references');
});

test('rebuilding standard references invalidates the combined database', t => {
    const { dir, standard, database } = fixture(t);
    const later = fs.statSync(database).mtimeMs / 1000 + 60;
    fs.utimesSync(standard, later, later);
    expectState(dir, 'stale', 'refresh_references');
    fs.unlinkSync(standard);
    expectState(dir, 'standard', 'prepare_references');
});

test('a removed package can still have references in the database', t => {
    const { dir, refs } = fixture(t);
    fs.writeFileSync(path.join(refs, 'Former.xref'), 'fixture');
    expectState(dir, 'stale', 'refresh_references');
});

test('a pending or incomplete build needs a build before refreshing', t => {
    const { dir } = fixture(t);
    const pending = path.join(dir, 'build', 'needs-build');
    fs.writeFileSync(pending, '');
    expectState(dir, 'build', 'build_and_test');
    fs.unlinkSync(pending);
    const stamp = path.join(dir, 'build', 'projects', 'Vendor Suite', 'good-build.txt');
    fs.writeFileSync(stamp, '');
    expectState(dir, 'build', 'build_and_test');
    fs.unlinkSync(stamp);
    expectState(dir, 'build', 'build_and_test');
});

for (const file of ['build/references/Shop.txt', 'build/references/Shop.xref', 'mcp/data/references.db']) {
    test('stale when missing or invalid: ' + file, t => {
        const { dir } = fixture(t);
        fs.writeFileSync(path.join(dir, file), file.endsWith('.txt') ? 'wrong stamp' : '');
        expectState(dir, 'stale', 'refresh_references');
        fs.unlinkSync(path.join(dir, file));
        expectState(dir, 'stale', 'refresh_references');
    });
}

test('missing configuration, empty selection and invalid path components are unprepared', t => {
    const { dir } = fixture(t);
    expectState(path.join(dir, 'missing'), 'unprepared', 'prepare_client');
    const config = path.join(dir, 'client.json');
    const original = fs.readFileSync(config);
    for (const settings of [{ packages: [] }, { packages: ['../Shop'] }, { version: '../10.0.1' }]) {
        fs.writeFileSync(config, JSON.stringify({ version: '10.0.1', packages: ['Shop'], ...settings }));
        expectState(dir, 'unprepared', 'prepare_client');
    }
    fs.writeFileSync(config, original);
    fs.unlinkSync(path.join(dir, 'mcp', 'd365fo-mcp.json'));
    expectState(dir, 'unprepared', 'prepare_client');
});
