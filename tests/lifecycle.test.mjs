import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { reserve, session, read, write, snapshot, activity, activeCopy, validateArgs, safeNotes } from '../mcp/lifecycle.mjs';

function fixture(t) {
    const temp = fs.realpathSync(os.tmpdir());
    const root = fs.mkdtempSync(path.join(temp, 'cockpit-journal-'));
    const dir = path.join(root, 'clients', 'DemoA');
    fs.mkdirSync(path.join(dir, 'src/Metadata/DemoBase'), { recursive: true });
    fs.writeFileSync(path.join(dir, 'client.json'), '{"version":"10.0.1","packages":["DemoBase"]}');
    t.after(() => { if (path.dirname(fs.realpathSync(root)) === temp) fs.rmSync(root, { recursive: true }); });
    return { dir, root };
}

test('leases exclude simultaneous writers across sessions and release partial acquisitions', t => {
    const {root} = fixture(t);
    const release = reserve(root, ['DemoA']);
    try {
        assert.throws(() => reserve(root, ['DemoA-task-1', 'demoa']), /busy/);
        reserve(root, ['DemoA-task-1'])();
        reserve(root, ['DemoB'])();
    } finally { release(); }
    reserve(root, ['DemoA'])();
    assert.throws(() => reserve(root, ['../other']), /Invalid/);
});

test('low memory limits heavy work to one job regardless of which slot finishes first', t => {
    const {root} = fixture(t);
    const gb = 1024 ** 3;
    let free = 6 * gb;
    t.mock.method(os,'totalmem',() => 32 * gb);
    t.mock.method(os,'freemem',() => free);
    const leases = [];
    const run = name => {
        const release = reserve(root,[name],true);
        leases.push(release);
        return release;
    };
    try {
        const first = run('DemoA');
        const second = run('DemoB');
        assert.throws(() => run('DemoC'),/resources busy/);
        first();
        free = 2 * gb;
        assert.throws(() => run('DemoC'),/resources busy/);
        reserve(root,['DemoC'])();
        free = 6 * gb;
        const next = run('DemoC');
        second();
        free = 6 * gb - 1;
        assert.throws(() => run('DemoB'),/resources busy/);
        next();
        run('DemoA')();
    } finally { for (const release of leases) release(); }
});

test('standard references stay exclusive and small machines cannot admit two heavy jobs', t => {
    const {root} = fixture(t);
    let total = 32;
    t.mock.method(os,'totalmem',() => total * 1024 ** 3);
    t.mock.method(os,'freemem',() => 12 * 1024 ** 3);
    const first = reserve(root,['DemoA'],'exclusive');
    try { assert.throws(() => reserve(root,['DemoB'],true), /resources busy/); }
    finally { first(); }
    total = 16;
    const second = reserve(root,['DemoB'],true);
    try { assert.throws(() => reserve(root,['DemoA'],true), /resources busy/); }
    finally { second(); }
});

test('resume compares content, configuration and outstanding operations without replaying approvals', t => {
    const {dir} = fixture(t);
    const file = path.join(dir,'src/Metadata/DemoBase/Rule.xml');
    fs.writeFileSync(file, 'a');
    const before = snapshot(dir);
    session(dir,{action:'save',workItem:12,requirements:'Verify tax',remaining:['Run test'],code:'never'}, before);
    fs.writeFileSync(file, 'b');
    write(path.join(dir,'check-in-pending.json'), {code:'never'});
    write(path.join(dir,'last-job.json'), {status:'running', pid:99999999, step:'merge'});
    const result = session(dir, {action:'resume',workItem:12}, snapshot(dir));
    assert.equal(session(dir,{action:'status'}).activeWorkItem,12);
    write(path.join(dir,'task-baseline.json'),{'DemoBase\\Rule.xml':before.files['DemoBase/Rule.xml'].toUpperCase()});
    assert.deepEqual(session(dir,{action:'resume',workItem:12},before).changedFromBaseline,[]);
    assert.deepEqual(session(dir,{action:'resume',workItem:12},snapshot(dir)).changedFromBaseline,['DemoBase/Rule.xml']);
    assert.deepEqual(result.changedSinceSave, ['DemoBase/Rule.xml']);
    assert.equal(result.checkInPending,true);
    assert.equal(result.job.status,'interrupted');
    assert.equal(JSON.stringify(result).includes('never'), false);
    assert.throws(() => session(dir, {action:'resume',workItem:13}, snapshot(dir)), /No saved/);
    assert.throws(() => session(dir, {action:'save',workItem:12,requirements:'password=bad'}, before), /secret/i);
    assert.equal(read(path.join(dir,'last-job.json')).status,'running');
    write(path.join(dir,'client.json'),{version:'10.0.2',packages:['DemoBase']});
    assert.equal(session(dir,{action:'resume',workItem:12},snapshot(dir)).environmentChanged,true);
});

test('job history survives later reads and interrupted mutations require review', t => {
    const {dir} = fixture(t);
    const op = activity(dir,'build');
    op.step('run-tests');
    assert.throws(() => activity(dir,'merge'), /busy/);
    op.finish(true);
    assert.equal(read(path.join(dir,'last-job.json')).status,'failed');
    write(path.join(dir,'last-job.json'),{pid:99999999,step:'merge',status:'running'});
    assert.throws(() => activity(dir,'check-in'), /review/i);
    assert.equal(read(path.join(dir,'last-job.json')).step,'merge');
});

test('session and scenario notes reject credential fields in text, config and JSON', t => {
    const {dir} = fixture(t);
    for (const field of ['client_secret','clientSecret','DatabasePassword','DataAccess.SqlPwd',
        'sessionToken','refresh_token','access-token','apiKey','account_key','ConnectionString','Cookie']) {
        for (const note of [field+' = fixture', JSON.stringify({[field]:'fixture'}), '<'+field+'>fixture</'+field+'>']) {
            assert.throws(() => safeNotes({expected:note}), /secret/);
            assert.throws(() => session(dir, {action:'save',workItem:1,decisions:[note]},snapshot(dir)), /secret/);
        }
    }
    assert.ok(!fs.existsSync(path.join(dir,'sessions')));
    assert.equal(safeNotes('Check password validation in the form'), 'Check password validation in the form');
});

test('inactive workspace and malformed MCP arguments are refused', t => {
    const {dir} = fixture(t);
    write(path.join(dir,'client.json'), {taskOf:'DemoA',task:1});
    assert.throws(() => activeCopy(dir));
    write(path.join(dir,'task-state.json'), {client:'DemoA',task:1,status:'suspended'});
    assert.throws(() => activeCopy(dir), /suspended/);
    const tool = {input:{task:{type:'integer',minimum:1},mode:{type:'string',enum:['try']}, confirmed:{type:'boolean'}}};
    for (const arg of [{task:-1},{mode:'other'},{confirmed:'true'},{extra:'oops'}]) assert.throws(() => validateArgs(tool,arg));
    const versionTool = {input:{version:{type:'string'}}};
    for (const version of ['..','10..0','1.2/3']) assert.throws(() => validateArgs(versionTool,{version}));
    validateArgs(versionTool,{version:'10.0.45'});
});
