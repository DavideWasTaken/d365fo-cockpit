import test from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import fs from 'node:fs';
import os from 'node:os';
import { beginProbe, endProbe, inspect } from '../mcp/diagnostics.mjs';
import { write, read } from '../mcp/lifecycle.mjs';
import { registry } from '../mcp/regression.mjs';

const args = {object:'DemoRiskService',method:'isLineAllowed',condition:'_amount > 1000',test:'DemoRiskServiceTest'};
function fixture(t) {
    const temp = fs.realpathSync(os.tmpdir());
    const base = fs.mkdtempSync(path.join(temp,'cockpit-diag-'));
    const dir = path.join(base,'DemoA-task-1');
    t.after(() => { if (path.dirname(fs.realpathSync(base)) === temp) fs.rmSync(base,{recursive:true}); });
    fs.cpSync(new URL('../examples/DemoA/Metadata',import.meta.url),path.join(dir,'src/Metadata'),{recursive:true});
    const config = {name:'DemoA-task-1',taskOf:'DemoA',task:1,packages:['DemoBase','DemoExt']};
    write(path.join(dir,'client.json'),config);
    write(path.join(dir,'task-state.json'),{client:'DemoA',task:1,status:'active'});
    fs.mkdirSync(path.join(dir,'build'));
    registry(dir,{action:'approve',test:args.test,package:'DemoExt',model:'DemoExt',workItem:1,
        process:'Sales',objects:['DemoRiskService'],data:'Synthetic customer',expected:'Rejected',approved:true});
    return {dir,config,file:path.join(dir,'src/Metadata/DemoBase/DemoBase/AxClass/DemoRiskService.xml')};
}

test('probe preserves pending edits, limits evidence to boolean events, invalidates the probe build and recovers after a crash', t => {
    const {dir,file} = fixture(t);
    fs.appendFileSync(file,' ');
    const original = fs.readFileSync(file);
    const probe = beginProbe(dir,args);
    assert.match(fs.readFileSync(file,'utf8'),/System.IO.File::AppendAllText/);
    fs.writeFileSync(probe.events,'101');
    assert.throws(() => beginProbe(dir,args),/recover/i);
    assert.deepEqual(endProbe(dir).observed,[true,false,true]);
    assert.deepEqual(fs.readFileSync(file),original);
    assert.ok(fs.existsSync(path.join(dir,'build/needs-build')));
    assert.equal(endProbe(dir),null);
    const second = beginProbe(dir,args);
    fs.writeFileSync(second.events,'sensitive log');
    assert.deepEqual(endProbe(dir).observed,[]);
    assert.deepEqual(fs.readFileSync(file),original);
    assert.doesNotMatch(JSON.stringify(read(path.join(dir,'diagnosis.json'))),/sensitive/);
});

test('reject TFVC, read-only, unsafe expressions, test changes and concurrent edits', t => {
    const {dir,file,config} = fixture(t);
    for(const bad of [{object:'../Bad'},{condition:'_secret == 1'},{condition:'doSomething()'},{test:'Other'}]) {
        assert.throws(() => beginProbe(dir,{...args,...bad}));
    }
    for(const extra of [{tfvc:{}},{readOnly:['demobase']}]) {
        write(path.join(dir,'client.json'),{...config,...extra});
        assert.throws(() => beginProbe(dir,args));
    }
    write(path.join(dir,'client.json'),config);
    beginProbe(dir,args);
    fs.appendFileSync(file,'<!-- pending -->');
    assert.throws(() => endProbe(dir),/concurrent/i);
    assert.match(fs.readFileSync(file,'utf8'),/pending/);
});
test('static extension and call analysis never claims execution', t => {
    const {dir} = fixture(t);
    const result = inspect(dir,{object:'CustTable',method:'validateWrite'});
    assert.match(JSON.stringify(result.static),/DemoBaseCustTable_Extension/);
    assert.match(JSON.stringify(inspect(dir,args).static),/DemoRiskServiceTest/);
    assert.equal(result.observed,undefined);
});
