import fs from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { read, write, snapshot, differences, safeNotes, sha } from './lifecycle.mjs';

const file = dir => path.join(dir,'regressions.json');
const identifier = value => typeof value === 'string' && /^[a-z_]\w*$/i.test(value);

function classIndex(current) {
    const index = new Map();
    for (const key of Object.keys(current.files)) {
        const name = key.match(/^[^/]+\/[^/]+\/AxClass\/(\w+)\.xml$/i)?.[1]?.toLowerCase();
        if (name) index.set(name,index.has(name) ? null : key);
    }
    return index;
}

// Follow local class identifiers, including transitive fixture calls and class names in
// literals. An extra match can require review. Dynamic calls need explicit helpers.
function source(dir, {test,model,package:pkg,helpers=[],objects=[]}, current, classes, legacy=false) {
    const config = read(path.join(dir,'client.json'));
    if (!identifier(test) || !/^[\w-]+(?:[. ][\w-]+)*$/.test(model) || !config.packages.includes(pkg) ||
        config.readOnly?.some(p => p.toLowerCase() === pkg.toLowerCase())) throw new Error('Review the writable model and class.');
    const key = [pkg,model,'AxClass',test+'.xml'].join('/');
    const root = test.toLowerCase();
    if (classes.get(root) !== key) throw new Error('Review missing or ambiguous test '+test);
    if (!Array.isArray(helpers) || helpers.some(n => !identifier(n) || n.toLowerCase() === root))
        throw new Error('Review the list of helper class names.');
    function load(file) {
        const bytes = fs.readFileSync(path.join(dir,'src','Metadata',file));
        if (sha(bytes) !== current.files[file]) throw new Error('Source changed during review. Retry.');
        return new TextDecoder('utf-8',{fatal:true}).decode(bytes);
    }
    const xml = load(key);
    const declaration = xml.match(/<Declaration\b[^>]*>([\s\S]*?)<\/Declaration>/i)?.[1].replace(/\/\*[\s\S]*?\*\/|\/\/[^\r\n]*/g,'');
    if (!new RegExp('\\bclass\\s+'+test+'\\s+extends\\s+SysTestCase\\b','i').test(declaration) ||
        !/\[\s*SysTestMethod\b/i.test(xml)) throw new Error('Review the SysTest class and test methods.');
    // Historical approvals did not distinguish production targets from fixtures.
    const targets = new Set(legacy ? [] : objects.map(o => o.split('.')[0].toLowerCase()));
    const pending = new Set([root,...helpers.map(n => n.toLowerCase())]);
    const dependencies = {};
    for (const name of pending) {
        const file = classes.get(name);
        if (!file) throw new Error('Review missing or ambiguous helper '+name+' for '+test+'.');
        if (name !== root) dependencies[file] = current.files[file];
        const content = name === root ? xml : load(file);
        for (const token of content.match(/[a-z_]\w*/gi) ?? []) {
            const ref = token.toLowerCase();
            if (classes.has(ref) && !targets.has(ref)) pending.add(ref);
        }
    }
    return {digest:current.files[key],dependencies};
}

export function registry(dir, args) {
    const rows = read(file(dir)) ?? [];
    if (args.action === 'list') return rows;
    if (!identifier(args.test)) throw new Error('Supply a test class.');
    const entries = rows.filter(r => r.test.toLowerCase() !== args.test.toLowerCase());
    if (args.action === 'approve') {
        const {test,model,package:pkg,workItem,process,objects,data,expected,approved} = args;
        if (approved !== true || ![model,pkg,process,data,expected].every(v => typeof v === 'string' && v.trim()) ||
            !objects?.length || objects.some(o => !/^[a-z_]\w*(?:\.[a-z_]\w*)?$/i.test(o)) || !(workItem > 0))
            throw new Error('Explicit approval, work item, process, package, model, objects, synthetic data and expected result are required.');
        const current = snapshot(dir);
        const notes = safeNotes({test,model,package:pkg,workItem,process,objects,data,expected,helpers:args.helpers ?? []});
        entries.push({...notes,...source(dir,args,current,classIndex(current))});
    } else if (args.action !== 'revoke') throw new Error('Unknown registry action.');
    write(file(dir),entries);
    return entries;
}

// Use a bounded set of paths from the compiler index. A missing edge never excludes a test.
function callers(database, names) {
    const result = new Set();
    if (!database || !names.size || names.size > 200) return result;
    const db = new DatabaseSync(database,{readOnly:true});
    try {
        const query = db.prepare('SELECT DISTINCT s.Path FROM Names t JOIN "References" r ON r.TargetId=t.Id JOIN Names s ON s.Id=r.SourceId WHERE t.Path COLLATE NOCASE >= ? AND t.Path COLLATE NOCASE < ? LIMIT 2000');
        for (const name of names) {
            for (const type of ['Class','Table','Form','Enum','Edt']) {
                const key = type+'/'+name;
                for (const {Path} of query.all(key,key+'0')) result.add(Path.split('/')[1]?.toLowerCase());
            }
        }
        return result;
    } finally { db.close(); }
}

export function selectTests(dir,{tests,before,build,refs}) {
    const entries = read(file(dir)) ?? [];
    if (tests?.some(name => !entries.some(r => r.test === name))) throw new Error('Test is not approved on this copy.');
    const current = snapshot(dir);
    const classes = classIndex(current);
    const all = !before || before.environment !== current.environment || !build || !Array.isArray(build.rebuilt);
    const changed = before ? differences(before.files,current.files) : [];
    const names = new Set(changed.map(f => path.basename(f).split('.')[0].toLowerCase()));
    const found = callers(refs,names);
    const reasons = Object.create(null);
    const run = [];
    for (const row of entries) {
        if (tests && !tests.includes(row.test)) continue;
        const why = [];
        const legacy = row.dependencies === undefined;
        const checked = source(dir,row,current,classes,legacy);
        const previous = legacy ? {} : row.dependencies;
        if (!previous || typeof previous !== 'object' || Array.isArray(previous) || row.digest !== checked.digest ||
            Object.keys(previous).length !== Object.keys(checked.dependencies).length ||
            Object.keys(checked.dependencies).some(key => checked.dependencies[key] !== previous[key]))
            throw new Error('Review and approve changed test or helper for '+row.test+' again.');
        if (tests || all) why.push(tests ? 'explicit request' : 'full approved suite');
        for (const obj of row.objects ?? []) if (names.has(obj.split('.')[0].toLowerCase())) why.push('changed '+obj);
        if (build?.rebuilt?.includes(row.package)) why.push('rebuilt '+row.package);
        if (found.has(row.test.toLowerCase())) why.push('compiler reference');
        if (changed.length && !why.length) why.push('indirect impact cannot be excluded');
        if (why.length) { run.push(row.test); reasons[row.test]=why; }
    }
    return {tests:run,reasons};
}

// Direct PowerShell invocations must use the same gate as MCP before starting SysTest.
if (import.meta.main) {
    try {
        const tests = process.argv[3].split(',');
        selectTests(process.argv[2],{tests});
        console.log('APPROVED');
    } catch (error) {
        console.error(error.message);
        process.exitCode = 1;
    }
}
