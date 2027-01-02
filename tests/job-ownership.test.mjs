import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { pathToFileURL } from 'node:url';

async function fixture(t) {
    const temp = fs.realpathSync(os.tmpdir());
    const root = fs.mkdtempSync(path.join(temp,'cockpit-multicopy-'));
    const saved = process.env.D365_ROOT;
    process.env.D365_ROOT = root;
    t.after(() => {
        if (saved === undefined) delete process.env.D365_ROOT;
        else process.env.D365_ROOT = saved;
        if (path.dirname(fs.realpathSync(root)) === temp) fs.rmSync(root,{recursive:true});
    });
    for (const name of ['jobs.mjs','lifecycle.mjs']) fs.copyFileSync(new URL('../mcp/'+name,import.meta.url),path.join(root,name));
    // The test PowerShell worker never runs the real scripts.
    fs.writeFileSync(path.join(root,'run.ps1'),`
        $ErrorActionPreference='Stop'
        $call = $env:COCKPIT_CALL | ConvertFrom-Json
        $clients = "$env:D365_ROOT/clients"
        if ($call.script -eq 'try-version') {
            New-Item -ItemType Directory "$clients/Demo-10-0-99" | Out-Null
            [IO.File]::WriteAllText("$clients/Demo-10-0-99/client.json", '{"version":"10.0.99","name":"Demo-10-0-99","trialOf":"Demo"}')
            return
        }
        foreach ($client in 'Demo','Demo-10-0-99') {
            $file = "$clients/$client/last-job.json"
            if (![IO.File]::Exists($file)) { throw "Missing journal for $client" }
            $record = [IO.File]::ReadAllText($file) | ConvertFrom-Json
            if ($record.status -ne 'running' -or $record.child -ne $PID -or $record.step -ne $call.script) {
                throw "Wrong process for $client"
            }
        }
        if ($call.script -eq 'remove-version') { throw 'Test failed cleanup' }
    `);
    const add = name => {
        const dir=path.join(root,'clients',name);
        fs.mkdirSync(dir,{recursive:true});
        fs.writeFileSync(path.join(dir,'client.json'),JSON.stringify({name,version:'10.0.99'}));
    };
    add('Demo');
    const { startJob } = await import(pathToFileURL(path.join(root,'jobs.mjs')));
    return {startJob,add,root,record:name=>JSON.parse(fs.readFileSync(path.join(root,'clients',name,'last-job.json'),'utf8'))};
}

test('the trial preparation worker is tracked on both source and newly created copy', async t => {
    const {startJob,record} = await fixture(t);
    const result = await startJob('try',[
        {script:'try-version',values:{Client:'Demo',Version:'10.0.99'}},
        {script:'prepare-client',values:{Client:'Demo-10-0-99'}},
    ],null,['Demo-10-0-99']);
    assert.equal(result.failed,false,result.text);
    for (const name of ['Demo','Demo-10-0-99']) assert.equal(record(name).status,'finished');
});

test('failed cleanup records all affected copies and never creates a fake client for the version lock', async t => {
    const {startJob,record,add,root} = await fixture(t);
    add('Demo-10-0-99');
    const result = await startJob('cleanup',[
        {script:'remove-version',values:{Version:'10.0.99',AllClients:true}},
    ],null,['Demo','Demo-10-0-99','version-10-0-99']);
    assert.equal(result.failed,true);
    assert.match(result.text,/Test failed cleanup/);
    for (const name of ['Demo','Demo-10-0-99']) assert.equal(record(name).status,'failed');
    assert.equal(fs.existsSync(path.join(root,'clients','version-10-0-99')),false);
});

test('colliding names do not overwrite a different client journal', async t => {
    const {startJob,add,root} = await fixture(t);
    for (const [name,script,details] of [
        ['Demo-10-0-99','try-version',{Version:'10.0.99',Remove:true}],
        ['Demo-task-123','task-workspace',{Action:'remove',Task:123}],
    ]) {
        add(name);
        assert.throws(() => startJob('cleanup',[{script,values:{Client:'Demo',...details}}],null,[name]),/Unrelated/);
        assert.equal(fs.existsSync(path.join(root,'clients',name,'last-job.json')),false);
    }
});
