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

test('refresh_references only refreshes the open client after a successful build', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const load = file => import(pathToFileURL(path.join(sdk, 'dist/esm', file)));
    const { Client } = await load('client/index.js');
    const { StdioClientTransport } = await load('client/stdio.js');
    const temp = fs.realpathSync(os.tmpdir());
    const root = fs.mkdtempSync(path.join(temp, 'cockpit-refresh-'));
    const modules = path.join(root, 'tools/mcp/node_modules');
    const link = path.join(modules, '@modelcontextprotocol/sdk');
    const client = new Client({ name: 'fixture', version: '1' });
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
        server.setRequestHandler(ListToolsRequestSchema, () => ({tools:[{name:'find_references', inputSchema:{type:'object'}}]}));
        server.setRequestHandler(CallToolRequestSchema, () => ({content:[{type:'text', text:'_Source: xref SQLite file (fixture)_'}]}));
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
    for (const name of ['Other', 'Example']) {
        const dir = 'clients/' + name + '/';
        write(dir + 'client.json', JSON.stringify({ name, version: '10.0.1', packages: ['Shop'] }));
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
