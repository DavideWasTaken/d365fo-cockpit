import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const tools = path.join(process.env.D365_ROOT || 'C:\\D365', 'tools');
const node = path.join(tools, 'node24', 'node.exe');
const sdk = path.join(tools, 'mcp/node_modules/@modelcontextprotocol/sdk');
const installed = fs.existsSync(node) && fs.existsSync(path.join(sdk, 'dist/esm/client/index.js'));

async function cockpit(t, clientName = 'fixture') {
    const load = file => import(pathToFileURL(path.join(sdk, 'dist/esm', file)));
    const { Client } = await load('client/index.js');
    const { StdioClientTransport } = await load('client/stdio.js');
    const temp = fs.realpathSync(os.tmpdir());
    const root = fs.mkdtempSync(path.join(temp, 'cockpit-refresh-'));
    const modules = path.join(root, 'tools/mcp/node_modules');
    const link = path.join(modules, '@modelcontextprotocol/sdk');
    const client = new Client({ name: clientName, version: '1' });
    t.after(async () => {
        await client.close();
        if (fs.lstatSync(link, { throwIfNoEntry: false })?.isSymbolicLink()) fs.unlinkSync(link);
        if (fs.realpathSync(root) === root && path.dirname(root) === temp) fs.rmSync(root, { recursive: true });
    });
    const write = (file, data = 'fixture') => {
        const target = path.join(root, file);
        fs.mkdirSync(path.dirname(target), { recursive: true });
        fs.writeFileSync(target, data);
    };
    for (const file of fs.readdirSync(new URL('../mcp/', import.meta.url))) {
        if (file.endsWith('.mjs') || file === 'run.ps1') write('mcp/' + file, fs.readFileSync(new URL('../mcp/' + file, import.meta.url)));
    }
    fs.mkdirSync(path.dirname(link), { recursive: true });
    fs.symlinkSync(sdk, link, 'junction');
    write('tools/mcp/node_modules/d365fo-mcp/package.json', '{"type":"module"}');
    write('tools/mcp/node_modules/d365fo-mcp/dist/index.js', `
        import { Server } from '@modelcontextprotocol/sdk/server/index.js';
        import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
        import { ListToolsRequestSchema, CallToolRequestSchema } from '@modelcontextprotocol/sdk/types.js';
        const server = new Server({name:'fixture', version:'1'}, {capabilities:{tools:{}}});
        server.setRequestHandler(ListToolsRequestSchema, () => ({tools:['find_references','get_workspace_info','axdb_sql'].map(name => ({
            name, description: name === 'axdb_sql' ? 'Read-only live AxDB SQL on the dev VM.' : name, inputSchema:{type:'object'}
        }))}));
        server.setRequestHandler(CallToolRequestSchema, ({params}) => ({content:[{type:'text', text:
            params.name === 'get_workspace_info' ? JSON.stringify({config:process.env.D365FO_CONFIG, pid:process.pid}) : '_Source: xref SQLite file (fixture)_'}]}));
        await server.connect(new StdioServerTransport());
    `);
    write('scripts/prepare-references.ps1', `
        param([string]$Client)
        $dir = "$env:D365_ROOT/clients/$Client"
        [IO.File]::AppendAllText("$env:D365_ROOT/calls", $Client)
        if (Test-Path "$env:D365_ROOT/fail") { throw 'Simulated compiler failure' }
        [IO.File]::WriteAllText("$dir/build/references/Shop.txt", 'new')
        [IO.File]::WriteAllText("$dir/mcp/data/references.db", 'updated')
    `);
    write('versions/10.0.1/references.db');
    for (const name of ['Other', 'Example', 'Example-UAT']) {
        const dir = 'clients/' + name + '/';
        const branchOf = name === 'Example-UAT' ? 'Example' : undefined;
        const tfvc = { collection: 'https://example.invalid', branch: '$/ERP/' + (branchOf ? 'Acceptance' : 'Main') };
        if (branchOf) tfvc.mergeFrom = '$/ERP/Main';
        write(dir + 'client.json', JSON.stringify({ name, branchOf, tfvc, version: '10.0.1', packages: ['Shop'] }));
        write(dir + 'mcp/d365fo-mcp.json', JSON.stringify({ workspace: { modelName: 'Shop', models: ['Shop'] } }));
        write(dir + 'src/Metadata/Shop/Descriptor/Shop.xml', '<AxModelInfo><Name>Shop</Name></AxModelInfo>');
        write(dir + 'mcp/data/xpp-metadata.db');
        write(dir + 'build/projects/Shop/good-build.txt', 'new');
        write(dir + 'build/references/Shop.txt', 'old');
        write(dir + 'build/references/Shop.xref');
        write(dir + 'mcp/data/references.db');
    }
    await client.connect(new StdioClientTransport({
        command: node, args: [path.join(root, 'mcp/server.mjs')], env: { D365_ROOT: root },
    }));
    const call = (name, args = {}) => client.callTool({ name, arguments: args });
    const text = result => result.content.map(c => c.text).join('\n');
    return { client, root, call, text, write };
}

test('ordinary check-ins stay on the main profile even after opening another branch', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { call, text } = await cockpit(t);
    const open = client => call('open_client', { client });
    const main = await open('Example');
    assert.match(text(main), /Ordinary check-ins: Example .*Main/);
    const other = await open('Example-UAT');
    assert.match(text(other), /Acceptance/);
    assert.match(text(other), /merge-only/i);
    assert.match(text(other), /Ordinary check-ins: Example .*Main/);
    const result = await call('check_in', { workItem: 1, action: 'associate', comment: 'Example', files: ['Shop/Shop/AxClass/Rule.xml'] });
    assert.ok(result.isError);
    assert.match(text(result), /merge-only/i);
    assert.doesNotMatch(text(await open('Example')), /merge-only/i);
});

test('merge guidance offers three modes before building, in either direction', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { call, text, write } = await cockpit(t);
    write('scripts/merge.ps1', `
        param($Client, $Action, $Changesets, $Files, $TakeSource, $From)
        if ($Action -eq 'apply' -and $Changesets -contains 41) { return }
        if ($Action -in 'apply','resolved') {
            [IO.File]::WriteAllText("$env:D365_ROOT/clients/$Client/build/needs-build", '')
        }
        Write-Host "fixture $Action"
    `);
    const choice = /ask once.*Quick.*Standard.*Full/i;
    for (const client of ['Example-UAT', 'Example']) {
        const opened = text(await call('open_client', { client }));
        if (client === 'Example') assert.match(opened, /ordinary.*browser check/i);
        else assert.match(opened, choice);
        const from = client === 'Example' ? '$/ERP/Acceptance' : '$/ERP/Main';
        const empty = await call('merge', { action: 'apply', from, changesets: [41] });
        assert.ok(!empty.isError, text(empty));
        assert.doesNotMatch(text(empty), choice);
        for (const action of ['list', 'apply', 'resolved', 'undo']) {
            const result = await call('merge', { action, from, changesets: [42] });
            assert.ok(!result.isError, text(result));
            const output = text(result);
            if (action === 'apply' || action === 'resolved') {
                assert.match(output, /before.*build/i);
                assert.match(output, /Quick.*skip.*Standard.*build_and_test.*Full.*UI/i);
                assert.match(output, choice);
                assert.match(output, /separate.*approval/i);
            } else assert.doesNotMatch(output, choice);
        }
        // A previous Quick merge may still need a local build. A no-op is not a new merge.
        const again = await call('merge', { action: 'apply', from, changesets: [41] });
        assert.doesNotMatch(text(again), choice);
    }
});

test('only an explicit Quick merge skips the MCP preview build and its mode never carries over', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { client, call, text, write, root } = await cockpit(t);
    write('scripts/build.ps1', `
        param($Client, [switch]$Changed)
        if (!$Changed) { throw 'Expected incremental build' }
        Write-Host "local build $Client"
    `);
    write('scripts/check-in.ps1', `
        param($Client, $MergeMode, $Code, $WorkItem, $Action, $Comment, $Files, $TestsNotPassed)
        Write-Host "check-in $Client [$MergeMode] $Code"
    `);
    const tool = (await client.listTools()).tools.find(t => t.name === 'check_in');
    assert.deepEqual(tool.inputSchema.properties.mergeMode.enum, ['quick', 'standard', 'full']);
    const check = extra => call('check_in', { workItem: 1, action: 'associate', comment: 'Example', ...extra });
    for (const name of ['Example-UAT', 'Example']) {
        await call('open_client', { client: name });
        const marker = 'clients/' + name + '/build/needs-build';
        write(marker, '');
        for (const args of [{mergeMode: 'quick', files: ['Rule.xml']}, {mergeMode: 'quick', testsNotPassed: true}, {mergeMode: 'wrong'}]) {
            const rejected = await check(args);
            assert.ok(rejected.isError, text(rejected));
            assert.doesNotMatch(text(rejected), /local build|check-in Example/);
        }
        for (const code of [undefined, '1234ABCD']) {
            const result = await check({ mergeMode: 'quick', code });
            assert.ok(!result.isError, text(result));
            assert.ok(text(result).includes('check-in ' + name + ' [quick]' + (code ? ' ' + code : '')));
            assert.doesNotMatch(text(result), /local build/);
            assert.ok(fs.existsSync(path.join(root, marker)));
        }
        for (const mergeMode of [undefined, 'standard', 'full']) {
            const result = await check({ mergeMode });
            assert.ok(!result.isError, text(result));
            assert.match(text(result), /local build/);
            assert.ok(text(result).includes('check-in ' + name + ' [' + (mergeMode ?? '') + ']'));
        }
    }
});

test('only the most recent merge preview can be submitted, once', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { call, text, write } = await cockpit(t);
    write('scripts/build.ps1', 'param($Client, $Changed)');
    write('scripts/check-in.ps1', `
        param($Client, $MergeMode, $Code, $WorkItem, $Action, $Comment, $TestsNotPassed)
        if ($Code) { Write-Host "Sent $MergeMode" }
        else { Write-Host "Preview $MergeMode" }
    `);
    const check = (mergeMode, code) => call('check_in', { workItem: 1, action: 'associate', comment: 'Example', mergeMode, code });
    await call('open_client', { client: 'Example-UAT' });
    assert.match(text(await check('quick')), /Preview quick/);
    assert.match(text(await check('standard')), /Preview standard/);
    const stale = await check('quick', '1234ABCD');
    assert.ok(stale.isError, text(stale));
    assert.doesNotMatch(text(stale), /Sent quick/);
    assert.match(text(await check('standard', 'ABCD1234')), /Sent standard/);
    assert.ok((await check('standard', 'ABCD1234')).isError);
});

test('Codex still needs a new user reply after a Quick preview', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { call, text, write } = await cockpit(t, 'codex-fixture');
    write('scripts/check-in.ps1', `
        param($Client, $MergeMode, $Code, $WorkItem, $Action, $Comment, $TestsNotPassed)
        if ($Code) { Write-Host "Sent $MergeMode" }
        else { Write-Host "Preview $MergeMode" }
    `);
    await call('open_client', { client: 'Example-UAT' });
    const args = { workItem: 1, action: 'associate', comment: 'Example', mergeMode: 'quick' };
    const note = 'clients/Example-UAT/build/user-message';
    write(note, '');
    assert.match(text(await call('check_in', args)), /Preview quick/);
    const send = () => call('check_in', { ...args, code: '1234ABCD' });
    const early = await send();
    assert.ok(early.isError);
    assert.match(text(early), /message of the user/);
    write(note, '');
    assert.match(text(await send()), /Sent quick/);
});

test('SQL tool identifies the local test database before and after branch selection', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { client, call } = await cockpit(t);
    for (const name of [undefined, 'Example', 'Example-UAT']) {
        if (name) assert.ok(!(await call('open_client', { client: name })).isError);
        const sql = (await client.listTools()).tools.find(tool => tool.name === 'axdb_sql');
        assert.match(sql.description, /local test database/);
        assert.match(sql.description, /contract.*status/);
    }
});

for (const target of ['Example', 'Example-UAT']) for (const fails of [false, true]) {
    test(`DEV stays available when preparing ${target} ${fails ? 'fails' : 'succeeds'}`, async t => {
        if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
        const { root, call, text, write } = await cockpit(t);
        write('scripts/prepare-client.ps1', `
            param([string]$Client)
            if ($Client -ne '${target}') { throw 'Wrong target' }
            ${fails ? "throw 'Simulated preparation failure'" : 'Write-Host "$Client : ready"'}
        `);
        const opened = await call('open_client', { client: 'Example' });
        assert.ok(!opened.isError, text(opened));
        const workspace = async () => JSON.parse(text(await call('get_workspace_info')));
        const before = await workspace();
        const result = await call('prepare_client', { client: target });
        assert.equal(!!result.isError, fails, text(result));
        if (fails) assert.match(text(result), /Simulated preparation failure/);
        else assert.ok(text(result).includes(target + ' : ready'));
        const after = await workspace();
        assert.equal(after.config, path.join(root, 'clients/Example/mcp/d365fo-mcp.json'));
        if (target === 'Example-UAT') assert.equal(after.pid, before.pid);
        assert.match(text(result), /^Active X\+\+ client: Example$/m);
    });
}

test('a failed index rebuild cannot reconnect or open a partial index', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { call, text, write } = await cockpit(t);
    write('scripts/prepare-client.ps1', `
        param([string]$Client)
        [IO.File]::WriteAllText("$env:D365_ROOT/clients/$Client/mcp/data/index-incomplete", '')
        throw 'Simulated index failure'
    `);
    const args = { client: 'Example' };
    assert.ok(!(await call('open_client', args)).isError);
    const failure = await call('prepare_client', args);
    assert.match(text(failure), /Simulated index failure/);
    assert.doesNotMatch(text(failure), /Active X\+\+ client/);
    assert.ok((await call('get_workspace_info')).isError);
    const retry = await call('open_client', args);
    assert.ok(retry.isError);
    assert.match(text(retry), /prepare_client/);
});

test('refresh_references only refreshes the open client after a successful build', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { client, root, call, text, write } = await cockpit(t);
    const refresh = () => call('refresh_references');
    const lookup = () => call('find_references', { targetName: 'Order', targetType: 'table' });
    const tool = (await client.listTools()).tools.find(t => t.name === 'refresh_references');
    assert.ok(tool, 'refresh_references is missing from the tool list');
    assert.deepEqual(tool.inputSchema.properties, {});
    assert.equal(tool.inputSchema.additionalProperties, false);
    const closed = await refresh();
    assert.ok(closed.isError);
    assert.match(text(closed), /open_client/);
    const opened = await call('open_client', { client: 'Example' });
    assert.ok(!opened.isError, text(opened));
    assert.match(text(await lookup()), /refresh_references/);
    const pending = 'clients/Example/build/needs-build';
    write(pending, '');
    const blocked = await refresh();
    assert.ok(blocked.isError);
    assert.match(text(blocked), /build_and_test/);
    assert.ok(!fs.existsSync(path.join(root, 'calls')));
    fs.unlinkSync(path.join(root, pending));
    write('fail');
    const failed = await refresh();
    assert.ok(failed.isError);
    assert.match(text(failed), /Simulated compiler failure/);
    assert.match(text(await lookup()), /refresh_references[\s\S]*xref SQLite file/);
    fs.unlinkSync(path.join(root, 'fail'));
    const done = await refresh();
    assert.ok(!done.isError, text(done));
    const ready = text(await lookup());
    assert.match(ready, /xref SQLite file/);
    assert.doesNotMatch(ready, /refresh_references/);
    const repeated = await refresh();
    assert.ok(!repeated.isError, text(repeated));
    assert.equal(fs.readFileSync(path.join(root, 'calls'), 'utf8'), 'ExampleExample');
    assert.equal(fs.readFileSync(path.join(root, 'clients/Other/build/references/Shop.txt'), 'utf8'), 'old');
});
