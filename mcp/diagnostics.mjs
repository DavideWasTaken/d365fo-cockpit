import fs from 'node:fs';
import path from 'node:path';
import { randomUUID } from 'node:crypto';
import { activeCopy, read, write, snapshot, sha } from './lifecycle.mjs';
import { selectTests } from './regression.mjs';

const identifier = value => typeof value === 'string' && /^[a-z_]\w*$/i.test(value);
const journal = dir => path.join(dir,'probe-pending.json');
const metadata = (dir,file) => path.join(dir,'src','Metadata',file);
const classes = current => Object.keys(current.files).filter(f => /^[^/]+\/[^/]+\/AxClass\/\w+\.xml$/i.test(f));
const target = (item,object) => path.basename(item,'.xml').toLowerCase() === object.toLowerCase();

export function inspect(dir,{object,method}) {
    if (!identifier(object) || !identifier(method)) throw new Error('Supply object and method identifiers.');
    const matches = [];
    const ext = new RegExp('ExtensionOf\\s*\\(\\s*\\w+Str\\s*\\(\\s*'+object+'\\s*\\)','i');
    const call = new RegExp('\\b'+object+'\\s*::\\s*'+method+'\\s*\\(','i');
    const next = new RegExp('\\bnext\\s+'+method+'\\s*\\(','i');
    for (const file of classes(snapshot(dir))) {
        const xml = fs.readFileSync(metadata(dir,file),'utf8');
        const kind = ext.test(xml) ? 'extension' : target(file,object) ? 'implementation' : 'caller';
        for (const [,name,source] of xml.matchAll(/<Method>\s*<Name>(\w+)<\/Name>[\s\S]*?<Source>([\s\S]*?)<\/Source>/gi)) {
            if ((kind !== 'caller' && name.toLowerCase() === method.toLowerCase()) || call.test(source))
                matches.push({file,method:name,kind,chainOfCommand:next.test(source)});
        }
    }
    const result = {static:matches.slice(0,100),total:matches.length,
        limitations:'Local class XML only. Check standard objects, dynamic calls and other metadata using extension_info and find_references. Static matches do not establish execution order.'};
    const evidence = read(path.join(dir,'diagnosis.json'));
    if (evidence?.object === object && evidence.method === method) {
        result.observed = evidence;
        result.sameSource = evidence.revision === sha(JSON.stringify(snapshot(dir)));
    }
    return result;
}

function detached(dir) {
    const cfg = read(path.join(dir,'client.json'));
    if (!cfg?.taskOf || cfg.tfvc || cfg.trialOf || cfg.name !== path.basename(dir) || cfg.name !== cfg.taskOf+'-task-'+cfg.task)
        throw new Error('Probes require a detached task workspace without TFVC.');
    return cfg;
}
function replace(file,bytes,expected) {
    const temp = file+'.backup-'+randomUUID();
    try {
        fs.writeFileSync(temp,bytes,{flag:'wx',flush:true});
        if (sha(fs.readFileSync(file)) !== expected) throw new Error('Concurrent edit. Review the file and probe journal.');
        fs.renameSync(temp,file);
    } finally { fs.rmSync(temp,{force:true}); }
}
function invalidate(dir) {
    for (const name of ['needs-build','needs-test']) fs.writeFileSync(path.join(dir,'build',name),'');
}

export function beginProbe(dir,{object,method,condition,test}) {
    const cfg = detached(dir);
    activeCopy(dir);
    if (fs.existsSync(journal(dir))) throw new Error('Recover the pending probe first.');
    if (![object,method,test].every(identifier) || object === test) throw new Error('Use separate implementation and approved test classes.');
    selectTests(dir,{tests:[test]});
    const current = snapshot(dir);
    const files = classes(current).filter(file => target(file,object));
    const key = files[0];
    const pkg = key?.split('/')[0];
    if (files.length !== 1 || !cfg.packages.includes(pkg) || cfg.readOnly?.some(x => x.toLowerCase() === pkg.toLowerCase()))
        throw new Error('Select one writable custom class.');
    const file = metadata(dir,key);
    const bytes = fs.readFileSync(file);
    const xml = bytes.toString('utf8');
    if (!Buffer.from(xml).equals(bytes) || sha(bytes) !== current.files[key]) throw new Error('Expected stable UTF-8 metadata.');
    const entry = [...xml.matchAll(/<Method>\s*<Name>(\w+)<\/Name>[\s\S]*?<Source><!\[CDATA\[([\s\S]*?)\]\]><\/Source>/gi)]
        .filter(m => m[1].toLowerCase() === method.toLowerCase());
    if (entry.length !== 1) throw new Error('Expected a unique method with X++ CDATA.');
    const signature = new RegExp('\\b'+method+'\\s*\\(([^(){}]*)\\)\\s*\\{','i').exec(entry[0][2]);
    if (!signature) throw new Error('Method signature not supported for an entry probe.');
    const check = /^([a-z_]\w*)\s*(==|!=|<=|>=|>|<)\s*(-?\d{1,9}(?:\.\d{1,6})?|true|false)$/i.exec(condition);
    if (!check || /pass|secret|token|key|auth|credential/i.test(check[1]) ||
        !new RegExp('\\b'+check[1]+'\\b','i').test(signature[1])) throw new Error('Compare a non-sensitive parameter with a numeric or boolean constant.');
    const id = randomUUID();
    const events = path.join(dir,'probe-'+id+'.events');
    if (!/^[\w. :\\/()-]+$/.test(events)) throw new Error('Unsupported path for a literal X++ probe.');
    const position = entry[0].index + entry[0][0].indexOf(entry[0][2]) + signature.index + signature[0].length;
    const statement = '\r\n        System.IO.File::AppendAllText(@"'+events+'", int2Str(('+condition+') ? 1 : 0));';
    const modified = Buffer.from(xml.slice(0,position)+statement+xml.slice(position));
    const record = {id,key,object,method,test,condition,original:sha(bytes),modified:sha(modified),revision:sha(JSON.stringify(current))};
    const backup = path.join(dir,'probe-'+id+'.original');
    fs.writeFileSync(backup,bytes,{flag:'wx',flush:true});
    write(journal(dir),record);
    invalidate(dir);
    replace(file,modified,record.original);
    return {events};
}

export function endProbe(dir) {
    const record = read(journal(dir));
    if (!record) return null;
    detached(dir);
    const {id,key,original,modified,object,method,test,condition,revision} = record;
    if (!/^[a-f0-9-]{36}$/.test(id) || !classes(snapshot(dir)).includes(key)) throw new Error('Invalid probe journal or missing target. Review manually.');
    const file = metadata(dir,key);
    const backup = path.join(dir,'probe-'+id+'.original');
    const current = sha(fs.readFileSync(file));
    invalidate(dir);
    if (current !== original) {
        if (current !== modified || sha(fs.readFileSync(backup)) !== original) throw new Error('Concurrent edits. Preserve both versions and review the probe journal.');
        replace(file,fs.readFileSync(backup),modified);
    }
    const events = path.join(dir,'probe-'+id+'.events');
    const stat = fs.lstatSync(events,{throwIfNoEntry:false});
    const bits = stat?.isFile() && stat.size <= 4096 ? fs.readFileSync(events,'utf8') : '';
    const observed = /^[01]+$/.test(bits) ? [...bits].map(b => b === '1') : [];
    const result = {object,method,condition,test,revision,observed,recordedAt:new Date().toISOString(),
        interpretation:observed.length ? 'Method entry predicate results in order. Verify against the original scenario.' : 'UNKNOWN. No usable events.'};
    write(path.join(dir,'diagnosis.json'),result);
    fs.rmSync(events,{force:true});
    fs.rmSync(backup,{force:true});
    fs.unlinkSync(journal(dir));
    return result;
}
