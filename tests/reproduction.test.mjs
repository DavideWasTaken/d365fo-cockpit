import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { snapshot, write, sha } from '../mcp/lifecycle.mjs';
import { sourceInputs } from '../mcp/build-state.mjs';
import { validation } from '../mcp/work-tools.mjs';
import { reproduction } from '../mcp/reproduction.mjs';

function fixture(t) {
    const temp = fs.realpathSync(os.tmpdir());
    const dir = fs.mkdtempSync(path.join(temp,'cockpit-reproduction-'));
    t.after(() => { if (path.dirname(fs.realpathSync(dir)) === temp) fs.rmSync(dir,{recursive:true}); });
    fs.cpSync(new URL('../examples/DemoA/Metadata',import.meta.url),path.join(dir,'src/Metadata'),{recursive:true});
    write(path.join(dir,'client.json'),{version:'10.0.1',packages:['DemoBase','DemoExt']});
    return dir;
}
const args = {workItem:1234,test:'DemoRiskServiceTest',expected:'High risk limit',actual:'No limit',action:'baseline'};
const fix = {action:'verify',workItem:1234,cause:'custom',evidence:'Wrong comparison'};
const method = 'highRiskAboveLimit';
const red = {test:args.test,method,status:'failed'};
const green = {...red,status:'passed'};
const failed = {status:'failed',id:'a',attempt:'first',tests:[args.test],methods:[red]};
const passed = {status:'passed',id:'b',attempt:'second',tests:[args.test],methods:[green]};
const verified = {build:'b',database:true,tests:'passed',regressions:'passed',regressionAttempt:'second'};

test('a failed attempt is not evidence without a matching build and test',t => {
    const dir = fixture(t);
    const record = reproduction(dir,args);
    for(const result of [undefined,{...failed,tests:['Other']},{...failed,id:'old'}]) {
        assert.equal(record.finish(result,{build:'a',database:true}).state,'UNKNOWN');
    }
    assert.throws(() => reproduction(dir,fix),/reproduced/i);
    assert.throws(() => reproduction(dir,{...fix,cause:'configuration'}),/custom/i);
});

test('same scenario must fail then pass on a changed revision with all checks green',t => {
    const dir = fixture(t);
    const record = reproduction(dir,args);
    assert.equal(record.finish(failed,{build:'a',database:true}).state,'REPRODUCED');
    assert.throws(() => reproduction(dir,fix),/change/i);
    fs.appendFileSync(path.join(dir,'src/Metadata/DemoBase/DemoBase/AxClass/DemoRiskService.xml'),' ');
    const run = reproduction(dir,fix);
    assert.equal(run.finish(passed,{build:'b',database:true,tests:'UNVERIFIED'}).state,'UNKNOWN');
    assert.equal(run.finish(passed,{...verified,regressions:'UNVERIFIED'}).state,'UNKNOWN');
    assert.equal(run.finish({...passed,methods:[{...green,method:'other'}]},verified).state,'UNKNOWN');
    const report = run.finish(passed,verified);
    assert.equal(report.state,'VERIFIED');
    assert.deepEqual(report.files,['DemoBase/DemoBase/AxClass/DemoRiskService.xml']);
    fs.appendFileSync(path.join(dir,'src/Metadata/DemoExt/DemoExt/AxClass/DemoRiskServiceTest.xml'),' ');
    assert.throws(() => reproduction(dir,fix),/test/i);
    assert.equal(reproduction(dir,{action:'report',workItem:1234}).state,'STALE');
});

test('a different failing method or ambiguous class cannot establish the scenario', t => {
    const dir = fixture(t);
    for (const bad of [{actual:'  '},{expected:'  '},{method:'not valid'}])
        assert.throws(() => reproduction(dir,{...args,...bad}));
    const result = {...failed,methods:[red,{...green,method:'other'}]};
    const live = {build:'a',database:true};
    assert.equal(reproduction(dir,args).finish(result,live).state,'UNKNOWN');
    assert.equal(reproduction(dir,{...args,method:'other'}).finish(result,live).state,'UNKNOWN');
    const report = reproduction(dir,{...args,method}).finish(result,live);
    assert.equal(report.state,'REPRODUCED');
    assert.equal(report.method,method);
    assert.throws(() => reproduction(dir,{...fix,evidence:'  '}),/custom/i);
});

test('verified reports require a current complete registry and the original verification attempt', t => {
    const dir = fixture(t);
    reproduction(dir,args).finish(failed,{build:'a',database:true});
    fs.appendFileSync(path.join(dir,'src/Metadata/DemoBase/DemoBase/AxClass/DemoRiskService.xml'),' ');
    const packages = ['DemoBase','DemoExt'];
    function put(name,text) {
        const file = path.join(dir,name);
        fs.mkdirSync(path.dirname(file),{recursive:true});
        fs.writeFileSync(file,text);
    }
    for (const pkg of packages) {
        put('build/projects/'+pkg+'/good-build.txt',pkg);
        put('out/'+pkg+'/bin/Dynamics.AX.'+pkg+'.dll','fixture');
    }
    for (const name of ['runtime-build','synchronized','database-ready']) put('run/'+name,'b');
    write(path.join(dir,'build/validation.json'),{id:'b',version:'10.0.1',packages,
        inputs:sourceInputs(path.join(dir,'src/Metadata')),fingerprints:Object.fromEntries(packages.map(p => [p,p]))});
    write(path.join(dir,'build/tests.json'),{id:'b',status:'passed'});
    const entries = JSON.stringify([{test:args.test},{test:'Other'}]);
    put('regressions.json',entries);
    const suite = {...passed,dependenciesChecked:true,registry:sha(entries).toUpperCase(),tests:[args.test,'Other']};
    const result = path.join(dir,'build/regression-results.json');
    const verify = reproduction(dir,fix);
    write(result,suite);
    const report = () => reproduction(dir,{action:'report',workItem:1234},validation(dir));
    assert.equal(verify.finish(suite,validation(dir)).state,'VERIFIED');
    assert.equal(report().state,'VERIFIED');
    for (const mismatch of [{attempt:'new'},{registry:'old'},{tests:[args.test]},{status:'failed'},{dependenciesChecked:undefined}]) {
        write(result,{...suite,...mismatch});
        assert.equal(report().state,'STALE');
        assert.doesNotMatch(report().next,/check_in/);
    }
    write(result,suite);
    put('regressions.json','[]');
    assert.equal(report().state,'STALE');
});

test('a different work item and a different copy cannot reuse the evidence', t => {
    const dir = fixture(t);
    reproduction(dir,args).finish(failed,{build:'a',database:true});
    assert.throws(() => reproduction(fixture(t),fix),/reproduced/i);
    assert.throws(() => reproduction(dir,{...fix,workItem:1235}),/reproduced/i);
    assert.ok(snapshot(dir).files);
});
