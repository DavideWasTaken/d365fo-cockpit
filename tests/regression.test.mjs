import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { DatabaseSync } from 'node:sqlite';
import { registry, selectTests } from '../mcp/regression.mjs';
import { write, snapshot } from '../mcp/lifecycle.mjs';

const request = {action:'approve',test:'DemoRiskServiceTest',model:'DemoExt',package:'DemoExt',
    process:'Sales',workItem:12,objects:['DemoRiskService.isLineAllowed'],data:'Synthetic customer',expected:'Refuses high amount',approved:true};
function fixture(t) {
    const temp = fs.realpathSync(os.tmpdir());
    const dir = fs.mkdtempSync(path.join(temp,'cockpit-scenarios-'));
    t.after(() => { if (path.dirname(fs.realpathSync(dir)) === temp) fs.rmSync(dir,{recursive:true}); });
    fs.cpSync(new URL('../examples/DemoA/Metadata',import.meta.url),path.join(dir,'src/Metadata'),{recursive:true});
    write(path.join(dir,'client.json'),{packages:['DemoBase','DemoExt'],version:'10.0.1'});
    return dir;
}
test('only approved reviewed content can run, in its own copy', t => {
    const dir = fixture(t);
    for(const bad of [{approved:false},{model:'..'},{test:'DemoRiskService'},{test:'not-there'},{data:''}]) {
        assert.throws(() => registry(dir,{...request,...bad}));
    }
    registry(dir,request);
    assert.deepEqual(selectTests(dir,{}).tests,[request.test]);
    assert.deepEqual(selectTests(fixture(t),{}).tests,[]);
    fs.appendFileSync(path.join(dir,'src/Metadata/DemoExt/DemoExt/AxClass/DemoRiskServiceTest.xml'),' ');
    assert.throws(() => selectTests(dir,{}),/review/i);
    registry(dir,{action:'revoke',test:request.test});
    assert.deepEqual(selectTests(dir,{}).tests,[]);
});
const fixturePath = 'DemoExt/DemoExt/AxClass/DemoRiskFixture.xml';
const servicePath = 'DemoBase/DemoBase/AxClass/DemoRiskService.xml';
const classFile = (dir,key) => path.join(dir,'src/Metadata',key);
test('fixture changes invalidate the reviewed test even when the class is unchanged', t => {
    const dir = fixture(t);
    const [review] = registry(dir,request);
    assert.deepEqual(review.dependencies,{[fixturePath]:snapshot(dir).files[fixturePath]});
    fs.appendFileSync(classFile(dir,servicePath),' ');
    assert.deepEqual(selectTests(dir,{}).tests,[request.test]);
    fs.appendFileSync(classFile(dir,fixturePath),' ');
    assert.throws(() => selectTests(dir,{}),/review/i);
    assert.throws(() => selectTests(dir,{tests:[request.test]}),/review/i);
    registry(dir,request);
    assert.deepEqual(selectTests(dir,{}).tests,[request.test]);
    fs.unlinkSync(classFile(dir,fixturePath));
    assert.throws(() => selectTests(dir,{}),/review/i);
});
test('cross-package, cyclic, and newly resolved local helpers must all be reviewed', t => {
    const dir = fixture(t);
    const nested = 'DemoBase/DemoBase/AxClass/SeedCustomer.xml';
    const helperFile = classFile(dir,fixturePath);
    fs.writeFileSync(helperFile,fs.readFileSync(helperFile,'utf8').replace('customer.doInsert();','seedCustomer::create();'));
    registry(dir,request);
    fs.writeFileSync(classFile(dir,nested),'<AxClass><SourceCode><Declaration>class SeedCustomer { DemoRiskFixture ref; }</Declaration></SourceCode></AxClass>');
    assert.throws(() => selectTests(dir,{}),/review/i);
    const [review] = registry(dir,request);
    assert.deepEqual(Object.keys(review.dependencies).sort(),[nested,fixturePath]);
    fs.appendFileSync(classFile(dir,nested),' ');
    assert.throws(() => selectTests(dir,{}),/review/i);
    fs.copyFileSync(classFile(dir,nested),classFile(dir,fixturePath.replace('DemoRiskFixture','SeedCustomer')));
    assert.throws(() => registry(dir,request),/ambiguous/i);
});
test('an explicit helper is mandatory even if also named as a production object', t => {
    const dir = fixture(t);
    for (const helpers of [['Missing'],['../Model'],[request.test],'DemoRiskService'])
        assert.throws(() => registry(dir,{...request,helpers}));
    const [review] = registry(dir,{...request,helpers:['DemoRiskService']});
    assert.equal(review.dependencies[servicePath],snapshot(dir).files[servicePath]);
    delete review.dependencies[servicePath];
    write(path.join(dir,'regressions.json'),[review]);
    assert.throws(() => selectTests(dir,{}),/review/i);
});
test('named dynamic helpers include their own transitive dependencies', t => {
    const dir = fixture(t);
    const dynamic = 'DemoBase/DemoBase/AxClass/DynamicFixture.xml';
    const nested = 'DemoBase/DemoBase/AxClass/LocalSeed.xml';
    fs.writeFileSync(classFile(dir,dynamic),'<AxClass><SourceCode><Declaration>class DynamicFixture { LocalSeed data; }</Declaration></SourceCode></AxClass>');
    fs.writeFileSync(classFile(dir,nested),'<AxClass><SourceCode><Declaration>class LocalSeed {}</Declaration></SourceCode></AxClass>');
    const [review] = registry(dir,{...request,helpers:['DynamicFixture']});
    assert.deepEqual(Object.keys(review.dependencies).sort(),[dynamic,nested,fixturePath]);
    fs.appendFileSync(classFile(dir,nested),' ');
    assert.throws(() => selectTests(dir,{}),/review/i);
});
test('historical class-only approvals require review for local dependencies', t => {
    const dir = fixture(t);
    const [review] = registry(dir,request);
    delete review.dependencies;
    delete review.helpers;
    // Older "objects" entries did not distinguish helpers from the code under test.
    review.objects.push('DemoRiskFixture');
    write(path.join(dir,'regressions.json'),[review]);
    assert.throws(() => selectTests(dir,{}),/review/i);
    for (const invalid of [null,[],'']) {
        write(path.join(dir,'regressions.json'),[{...review,dependencies:invalid}]);
        assert.throws(() => selectTests(dir,{}),/review/i);
    }
});
test('impact includes modified objects, rebuilt packages, and current compiler callers', t => {
    const dir = fixture(t);
    registry(dir,request);
    const before = snapshot(dir);
    const changed = path.join(dir,'src/Metadata/DemoBase/DemoBase/AxClass/DemoRiskService.xml');
    fs.appendFileSync(changed,' ');
    const build = {rebuilt:['DemoExt']};
    const plan = selectTests(dir,{before,build});
    assert.match(plan.reasons[request.test].join(' '),/DemoRiskService.*DemoExt/);
    const db = new DatabaseSync(path.join(dir,'refs.db'));
    db.exec("CREATE TABLE Names(Id,Path); CREATE TABLE [References](SourceId,TargetId); INSERT INTO Names VALUES (1,'Class/DemoRiskServiceTest/method'),(2,'Class/DemoRiskService/isLineAllowed'); INSERT INTO [References] VALUES (1,2)");
    db.close();
    assert.match(selectTests(dir,{before,build,refs:path.join(dir,'refs.db')}).reasons[request.test].join(' '),/compiler/);
    assert.throws(() => selectTests(dir,{tests:['NotApproved']}),/approved/);
    assert.deepEqual(selectTests(dir,{before:snapshot(dir),build:{rebuilt:[]}}).tests,[]);
});
