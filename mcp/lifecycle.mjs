import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { createHash, randomUUID } from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';

export function read(file) {
    try { return JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '')); }
    catch (e) { if (e.code !== 'ENOENT') throw e; }
}

export function write(file, value) {
    fs.mkdirSync(path.dirname(file), {recursive:true});
    const tmp = file + '.' + randomUUID();
    try {
        fs.writeFileSync(tmp, JSON.stringify(value, null, 2), {flag:'wx',flush:true});
        fs.renameSync(tmp, file);
    } finally { fs.rmSync(tmp, {force:true}); }
}

// SQLite provides OS locks that disappear on process exit. No dependency or daemon.
export function reserve(root, names, heavy = false) {
    const dir = path.join(root,'tools','cockpit-locks');
    fs.mkdirSync(dir,{recursive:true});
    const held = [];
    const release = () => { while (held.length) held.pop().close(); };
    function take(key) {
        const db = new DatabaseSync(path.join(dir,key+'.db'));
        try { db.exec('BEGIN IMMEDIATE'); held.push(db); return true; }
        catch (e) { db.close(); if (e.errcode !== 5) throw e; return false; }
    }
    try {
        for (const name of new Set(names.map(n => n.toLowerCase()))) {
            if (!/^[\w-]+$/.test(name)) throw new Error('Invalid working copy');
            if (!take('copy-'+name)) throw new Error(name+' is busy in another operation. Retry when it ends.');
        }
        if (heavy) {
            const gb = 1024 ** 3;
            const twoSlots = os.totalmem() >= 28 * gb;
            // Either slot can outlive the other. Low-memory jobs must hold both locks.
            const exclusive = heavy === 'exclusive' || os.freemem() < 6 * gb;
            const ok = exclusive ? take('slot1') && (!twoSlots || take('slot2'))
                : take('slot1') || (twoSlots && take('slot2'));
            if (!ok) throw new Error('Build resources busy. Retry when the other job ends.');
        }
        return release;
    } catch (e) { release(); throw e; }
}

export function activeCopy(dir) {
    const config = read(path.join(dir,'client.json'));
    if (!config) throw new Error('Missing working copy');
    if (!config.taskOf) return;
    const state = read(path.join(dir,'task-state.json'));
    if (state?.task !== config.task || state.client !== config.taskOf || state.status !== 'active') {
        throw new Error('Workspace is '+(state?.status ?? 'incomplete')+'. Check task_workspace before opening it.');
    }
}

function alive(pid) {
    if (!Number.isSafeInteger(pid) || pid <= 0) return false;
    try { process.kill(pid,0); return true; }
    catch (e) { return e.code !== 'ESRCH'; }
}

export function lastJob(dir) {
    const job = read(path.join(dir,'last-job.json'));
    if (job?.status === 'running' && !alive(job.pid) && !alive(job.child)) job.status = 'interrupted';
    return job;
}

export function assertIdle(dir) {
    const prior = lastJob(dir);
    if (prior?.status === 'running') throw new Error('Working copy busy. Check the surviving process.');
    if (prior?.status === 'interrupted') throw new Error('Interrupted '+prior.step+'. Review task_session and acknowledge the interruption before continuing.');
}

export function activity(dir, name) {
    assertIdle(dir);
    const file = path.join(dir,'last-job.json');
    const job = {name,status:'running',pid:process.pid,started:new Date().toISOString()};
    write(file, job);
    return {
        step(step, child) { Object.assign(job,{step,child}); write(file,job); },
        finish(failed) {
            job.status = failed ? 'failed' : 'finished';
            job.finished = new Date().toISOString();
            if (fs.existsSync(path.join(dir,'client.json'))) write(file,job);
        },
    };
}

export const sha = bytes => createHash('sha256').update(bytes).digest('hex');
export function snapshot(dir) {
    const source = path.join(dir,'src','Metadata');
    const files = Object.create(null);
    function walk(folder) {
        if (!fs.lstatSync(folder).isDirectory()) throw new Error('Expected local source directory.');
        for (const f of fs.readdirSync(folder,{withFileTypes:true})) {
            if (/^(?:XppMetadata|\$tf)$/i.test(f.name) || /\.backup-/i.test(f.name)) continue;
            const file = path.join(folder,f.name);
            if (f.isDirectory()) walk(file);
            else if (f.isFile()) files[path.relative(source,file).split(path.sep).join('/')] = sha(fs.readFileSync(file));
            else throw new Error('Unexpected link in working copy');
        }
    }
    if (!fs.lstatSync(path.dirname(source)).isDirectory()) throw new Error('Invalid source directory');
    walk(source);
    const config = read(path.join(dir,'client.json'));
    const environment = sha(JSON.stringify([path.basename(dir),config.version,config.packages,config.readOnly,config.tfvc,config.task]));
    return {files,environment};
}

export function differences(before, after) {
    return [...new Set([...Object.keys(before),...Object.keys(after)])].filter(k => before[k] !== after[k]);
}

export function safeNotes(value) {
    const reject = () => { throw new Error('Keep notes short and remove secrets.'); };
    // Inspect the original strings before JSON escaping hides quotes around configuration keys.
    const field = /(?:password|pwd|secret|token|authorization|cookie|api[_ -]?key|account[_ -]?key|connection[_ -]?string|shared[_ -]?access[_ -]?signature)["']?\s*[:=>]|bearer\s+\S+|-----BEGIN .*PRIVATE KEY/i;
    const notes = JSON.stringify(value, (key, entry) => {
        if (field.test(key+'=') || (typeof entry === 'string' && field.test(entry))) reject();
        return entry;
    });
    if (notes.length > 16000) reject();
    return value;
}

export function session(dir, args, current, validation = {}) {
    const {workItem,action} = args;
    const job = lastJob(dir);
    const status = {copy:path.basename(dir),job,activeWorkItem:read(path.join(dir,'sessions','active.json'))?.workItem,
        checkInPending:fs.existsSync(path.join(dir,'check-in-pending.json')),
        incompleteIndex:fs.existsSync(path.join(dir,'mcp','data','index-incomplete')),validation};
    if (action === 'status') return status;
    if (action === 'acknowledge') {
        if (args.reviewed !== true || job?.status !== 'interrupted') throw new Error('Review the interrupted operation first.');
        job.status = 'reviewed';
        write(path.join(dir,'last-job.json'),job);
        return status;
    }
    if (!Number.isSafeInteger(workItem) || workItem < 1) throw new Error('Supply a positive work item.');
    const file = path.join(dir,'sessions',workItem+'.json');
    const saved = read(file);
    if (action === 'save') {
        const notes = {...saved?.notes};
        for (const key of ['requirements','acceptance','decisions','remaining','evidence','changedFiles']) {
            if (args[key] !== undefined) notes[key] = args[key];
        }
        const record = {workItem,notes:safeNotes(notes),savedAt:new Date().toISOString(),...current,validation};
        write(file,record);
        write(path.join(dir,'sessions','active.json'),{workItem});
        return {...status,workItem,activeWorkItem:workItem,savedAt:record.savedAt};
    }
    if (!saved) throw new Error('No saved session for this work item on this copy.');
    const baseline = read(path.join(dir,'task-baseline.json'));
    if (baseline) {
        const files = Object.fromEntries(Object.entries(baseline).map(([file,digest]) =>
            [file.replaceAll('\\','/'),digest.toLowerCase()]));
        status.changedFromBaseline = differences(files,current.files);
    }
    return {...status,workItem,notes:saved.notes,savedAt:saved.savedAt,previousValidation:saved.validation,
        changedSinceSave:differences(saved.files,current.files),environmentChanged:saved.environment !== current.environment,
        instruction:'Review current files and outstanding operations. No approvals were restored. Never repeat a submission.'};
}

// Low-level MCP Server receives arbitrary JSON even when a client ignores inputSchema.
export function validateArgs(tool, values) {
    function valid(rule, value) {
        if (rule.enum && !rule.enum.includes(value)) return false;
        if (rule.type === 'array') return Array.isArray(value) && value.every(item => valid(rule.items,item));
        if (rule.type === 'integer') return Number.isSafeInteger(value) && value >= (rule.minimum ?? 0) && value <= 2147483647;
        return typeof value === rule.type;
    }
    for (const [key,value] of Object.entries(values)) {
        if (key === 'version' && !/^\d+(?:\.\d+)+$/.test(value)) throw new Error('Invalid version.');
        if (!Object.hasOwn(tool.input ?? {},key) || !valid(tool.input[key],value)) throw new Error('Invalid argument '+key);
    }
}
