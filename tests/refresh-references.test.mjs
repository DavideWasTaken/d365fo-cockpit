import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { sourceInputs } from '../mcp/build-state.mjs';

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
        server.setRequestHandler(ListToolsRequestSchema, () => ({tools:['find_references','get_workspace_info','axdb_sql','tfvc'].map(name => ({
            name, description: name === 'axdb_sql' ? 'Read-only live AxDB SQL on the dev VM.' : name, inputSchema:{type:'object'}
        }))}));
        server.setRequestHandler(CallToolRequestSchema, ({params}) => ({content:[{type:'text', text:
            params.name === 'get_workspace_info' ? JSON.stringify({config:process.env.D365FO_CONFIG, pid:process.pid,tfvc:process.env.D365FO_TFVC_ENABLED}) : '_Source: xref SQLite file (fixture)_'}]}));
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
        write(dir + 'out/Shop/bin/Dynamics.AX.Shop.dll', 'fixture');
        write(dir + 'build/references/Shop.txt', 'old');
        write(dir + 'build/references/Shop.xref');
        write(dir + 'mcp/data/references.db');
        write(dir + 'build/validation.json', JSON.stringify({id:'test-id',version:'10.0.1',packages:['Shop'],
            inputs:sourceInputs(path.join(root,dir,'src/Metadata')),fingerprints:{Shop:'new'}}));
    }
    await client.connect(new StdioClientTransport({
        command: node, args: [path.join(root, 'mcp/server.mjs')], env: { D365_ROOT: root },
    }));
    const call = (name, args = {}) => client.callTool({ name, arguments: args });
    const text = result => result.content.map(c => c.text).join('\n');
    return { client, root, call, text, write };
}

test('both plugin manifests match the MCP release and only Cockpit can submit TFVC changes', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { call, client, text } = await cockpit(t);
    for (const host of ['claude','codex']) {
        const plugin = JSON.parse(fs.readFileSync(new URL('../.'+host+'-plugin/plugin.json',import.meta.url),'utf8'));
        assert.equal(plugin.version,client.getServerVersion().version);
        assert.equal(plugin.name,client.getServerVersion().name);
    }
    assert.ok(!(await client.listTools()).tools.some(tool => tool.name === 'tfvc'));
    await call('open_client',{client:'Example'});
    assert.equal(JSON.parse(text(await call('get_workspace_info'))).tfvc,'false');
    const names = (await client.listTools()).tools.map(tool => tool.name);
    assert.ok(names.includes('check_in'));
    assert.ok(!names.includes('tfvc'));
    assert.ok((await call('tfvc',{action:'status'})).isError);
});

test('opening a copy waits for a surviving worker after its MCP process exits', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { call, text, write } = await cockpit(t);
    write('clients/Example/last-job.json', JSON.stringify({status:'running',pid:99999999,child:process.pid}));
    const blocked = await call('open_client',{client:'Example'});
    assert.ok(blocked.isError);
    assert.match(text(blocked),/busy|running/i);
});

test('new lifecycle tools require an open copy, validate input, isolate notes and reject foreign SQL', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { call, text, write, client } = await cockpit(t);
    const names = (await client.listTools()).tools.map(t => t.name);
    for (const name of ['task_workspace','task_session','resume_check_in','regression_tests','trace_deployment',
        'plan_merge','diagnose_xpp','reproduce_bug','role_diagnostics','bug_evidence']) assert.ok(names.includes(name),name);
    assert.ok((await call('task_session',{action:'status'})).isError);
    await call('open_client',{client:'Example'});
    assert.ok((await call('axdb_sql',{action:'status'})).isError);
    assert.ok((await call('task_session',{action:'save',workItem:-1})).isError);
    assert.ok(!(await call('task_session',{action:'save',workItem:1,requirements:'Verify tax'})).isError);
    assert.match(text(await call('task_session',{action:'resume',workItem:1})),/Verify tax/);
    await call('open_client',{client:'Example-UAT'});
    assert.ok((await call('task_session',{action:'resume',workItem:1})).isError);
    write('scripts/resume-check-in.ps1','param($Client) Write-Host "only read $Client"');
    assert.match(text(await call('resume_check_in')),/only read Example-UAT/);
    assert.ok((await call('task_workspace',{client:'Other',action:'list'})).isError);
});

test('approved regressions run after synchronization and cannot escape their copy', async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { call, text, write } = await cockpit(t);
    await call('open_client',{client:'Example'});
    write('clients/Example/src/Metadata/Shop/Shop/AxClass/FakeTest.xml','<Declaration>class FakeTest extends SysTestCase</Declaration>[SysTestMethod]');
    const request = {action:'approve',test:'FakeTest',package:'Shop',model:'Shop',objects:['Order'],workItem:1,
        process:'Order',data:'Synthetic line',expected:'Rejected',approved:true};
    assert.ok(!(await call('regression_tests',request)).isError);
    const plan = await call('regression_tests',{action:'plan'});
    assert.match(text(plan),/FakeTest/);
    write('clients/Example/run/packages/placeholder');
    for (const script of ['build','prepare-runtime','sync-database','run-tests']) {
        write('scripts/'+script+'.ps1','param($Client,$Changed,$Tests,$Regression) Write-Host "'+script+' $Client $Tests $Regression"');
    }
    assert.match(text(await call('build_and_test')),/sync-database[\s\S]*run-tests Example FakeTest True/);
    await call('open_client',{client:'Example-UAT'});
    assert.ok((await call('regression_tests',{action:'run',tests:['FakeTest']})).isError);
});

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
    const { call, text, write, root } = await cockpit(t, 'codex-fixture');
    write('scripts/check-in.ps1', `
        param($Client, $MergeMode, $Code, $WorkItem, $Action, $Comment, $TestsNotPassed)
        if ($Code) { Write-Host "Sent $MergeMode" }
        else { Write-Host "Preview $MergeMode" }
    `);
    await call('open_client', { client: 'Example-UAT' });
    const args = { workItem: 1, action: 'associate', comment: 'Example', mergeMode: 'quick' };
    const note = 'clients/Example-UAT/build/user-message';
    write(note, '');
    const preview = await call('check_in',args);
    assert.match(text(preview), /Preview quick/);
    const send = () => call('check_in', { ...args, code: '1234ABCD' });
    const early = await send();
    assert.ok(early.isError);
    assert.match(text(early), /message of the user/);
    write(note, '');
    assert.ok((await send()).isError, 'a shared timestamp must not authorize this preview');
    const guard = (session_id,hook_event_name,tool_name,tool_input,tool_response,prompt) => execFileSync(
        process.execPath,[fileURLToPath(new URL('../hooks/guard.mjs',import.meta.url))], {
            env:{...process.env,D365_ROOT:root},input:JSON.stringify({session_id,hook_event_name,tool_name,tool_input,tool_response,prompt})});
    for (const id of ['one','two']) guard(id,'PostToolUse','mcp__dynamics_365__open_client',{client:'Example-UAT'});
    guard('one','PostToolUse','mcp__dynamics_365__check_in',args,preview);
    guard('two','UserPromptSubmit');
    assert.ok((await send()).isError, 'a reply in another session must not authorize this preview');
    guard('one','UserPromptSubmit',undefined,undefined,undefined,'No');
    assert.ok((await send()).isError, 'a refusal must never authorize the submission');
    const fresh = await call('check_in',args);
    guard('one','PostToolUse','mcp__dynamics_365__check_in',args,fresh);
    guard('one','UserPromptSubmit',undefined,undefined,undefined,text(fresh).match(/APPROVE [a-f0-9]{8}/i)[0]);
    assert.match(text(await send()), /Sent quick/);
});

test('Dynamics trial apply needs a reply bound to the reviewed trial and parent before resetting SQL',async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { call, text, write, root } = await cockpit(t,'codex-fixture');
    const parent = 'Example';
    const trial = 'Example-10-0-9';
    write('versions/10.0.9/example');
    write('clients/'+trial+'/client.json',JSON.stringify({name:trial,trialOf:parent,branchOf:parent,version:'10.0.9'}));
    const source = 'clients/'+trial+'/src/Metadata/Shop/Descriptor/Shop.xml';
    write(source,'first');
    write('scripts/try-version.ps1','param($Client,$Version,[switch]$Apply,[switch]$Remove) Write-Host "trial invoked"');
    await call('open_client',{client:parent});
    const guard = body => execFileSync(process.execPath,[fileURLToPath(new URL('../hooks/guard.mjs',import.meta.url))], {
        env:{...process.env,D365_ROOT:root},input:JSON.stringify({session_id:'upgrade',...body})});
    guard({hook_event_name:'PostToolUse',tool_name:'mcp__dynamics_365__open_client',tool_input:{client:parent}});
    const args = {client:parent,version:'10.0.9',action:'apply'};
    const apply = () => call('try_version',args);
    for (const edit of [source,'clients/Example/src/Metadata/Shop/Descriptor/Shop.xml',null]) {
        const preview = await apply();
        assert.match(text(preview),/remove the local test database/i);
        assert.doesNotMatch(text(preview),/trial invoked/);
        guard({hook_event_name:'PostToolUse',tool_name:'mcp__dynamics_365__try_version',tool_input:args,tool_response:preview});
        guard({hook_event_name:'UserPromptSubmit',prompt:text(preview).match(/APPROVE [a-f0-9]{8}/i)[0]});
        if (edit) write(edit,'second');
    }
    assert.match(text(await apply()),/trial invoked/);
    assert.match(text(await call('try_version',{...args,action:'remove'})),/APPROVE /);
});

test('Codex enrollment requires a fresh affirmative reply to this exact revision and request',async t => {
    if (!installed) return t.skip('Requires the installed Node 24 and MCP SDK');
    const { call, text, write, root } = await cockpit(t,'codex-fixture');
    await call('open_client',{client:'Example'});
    const file = 'clients/Example/src/Metadata/Shop/Shop/AxClass/FakeTest.xml';
    const code = '<Declaration>class FakeTest extends SysTestCase</Declaration>[SysTestMethod]';
    write(file,code);
    const request = {action:'approve',test:'FakeTest',package:'Shop',model:'Shop',objects:['Order'],workItem:1,
        process:'Order',data:'Synthetic line',expected:'Rejected',approved:true};
    const enroll = () => call('regression_tests',request);
    const guard = body => execFileSync(process.execPath,[fileURLToPath(new URL('../hooks/guard.mjs',import.meta.url))], {
        env:{...process.env,D365_ROOT:root},input:JSON.stringify({session_id:'enroll',...body})});
    guard({hook_event_name:'PostToolUse',tool_name:'mcp__dynamics_365__open_client',tool_input:{client:'Example'}});
    function approve(result) {
        guard({hook_event_name:'PostToolUse',tool_name:'mcp__dynamics_365__regression_tests',tool_input:request,tool_response:result});
        guard({hook_event_name:'UserPromptSubmit',prompt:text(result).match(/APPROVE [a-f0-9]{8}/i)[0]});
    }
    const pending = text(await enroll());
    assert.match(pending, /APPROVE /);
    assert.match(pending, /Production targets.*Order/);
    assert.equal(text(await call('regression_tests',{action:'list'})),'[]');
    approve(await enroll());
    write(file,code+' ');
    const fresh = await enroll();
    assert.equal(text(await call('regression_tests',{action:'list'})),'[]');
    approve(fresh);
    assert.match(text(await enroll()), /digest/);
    assert.match(text(await enroll()), /APPROVE /);
    assert.match(text(await call('merge',{action:'apply',changesets:[10]})),/APPROVE /);
    assert.match(text(await call('merge',{action:'undo'})),/APPROVE /);
    const task = 'clients/Example-task-9/';
    write(task+'client.json',JSON.stringify({name:'Example-task-9',taskOf:'Example',branchOf:'Example',task:9}));
    write(task+'src/Metadata/Shop/Descriptor/Shop.xml','fixture');
    const remove = {client:'Example',action:'remove',task:9,discardChanges:true,approved:true};
    const result = await call('task_workspace',remove);
    assert.match(text(result),/discard changed source/);
    guard({hook_event_name:'PostToolUse',tool_name:'mcp__dynamics_365__task_workspace',tool_input:remove,tool_response:result});
    guard({hook_event_name:'UserPromptSubmit',prompt:text(result).match(/APPROVE [a-f0-9]{8}/i)[0]});
    write(task+'src/Metadata/Shop/Descriptor/Shop.xml','new content');
    assert.match(text(await call('task_workspace',remove)),/APPROVE /);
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
