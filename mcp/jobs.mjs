// Runs the PowerShell scripts, one job at a time. A job that takes long keeps running while the tool call returns,
// so the conversation never blocks: the "progress" tool reads the rest.
import { spawn } from 'node:child_process';
import path from 'node:path';
import fs from 'node:fs';
import { reserve, activity, activeCopy, assertIdle, read } from './lifecycle.mjs';
import { fileURLToPath } from 'node:url';

const runner = fileURLToPath(new URL('./run.ps1', import.meta.url));
const waitMs = 90_000;
let job;
export const jobRunning = () => Boolean(job && !job.done);

function runScript({ script, values = {} }, onText, record) {
    return new Promise((resolve) => {
        const p = spawn('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', runner], {
            windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'],
            env: { ...process.env, COCKPIT_CALL: JSON.stringify({ script, values }) },
        });
        for (const stream of [p.stdout, p.stderr]) { stream.setEncoding('utf8'); stream.on('data', onText); }
        try { record?.step(script,p.pid); }
        catch { onText('ERROR: could not record the child process. Review the job before retrying.\n'); }
        p.on('error', (e) => { onText(`ERROR: ${e.message}\n`); resolve(1); });
        // Not "close": a program that stays open, as the web site does, inherits the output and would keep it open too.
        p.on('exit', (code) => setTimeout(() => { p.stdout.destroy(); p.stderr.destroy(); resolve(code ?? 1); }, 300));
    });
}

// A worker can outlive the MCP host and its SQLite locks. Record it on every copy
// it can change, including a trial first published by a preceding step.
function journal(root, mutation, copies, extraCopies) {
    const {script,values} = mutation;
    const targets = new Set(copies);
    if (script === 'try-version' || (script === 'task-workspace' && values.Task)) {
        const trial = script === 'try-version';
        const copy = values.Client + (trial ? '-'+values.Version.replaceAll('.','-') : '-task-'+values.Task);
        const cfg = read(path.join(root,'clients',copy,'client.json'));
        if (cfg && (trial ? cfg.trialOf !== values.Client || cfg.version !== values.Version
            : cfg.taskOf !== values.Client || cfg.task !== values.Task)) throw new Error('Unrelated copy uses this name.');
        targets.add(copy);
    }
    if (script === 'remove-version' && values.AllClients) {
        for (const name of extraCopies) {
            if (read(path.join(root,'clients',name,'client.json'))?.version === values.Version) targets.add(name);
        }
    }
    const records = new Map();
    return {
        step(step, child) {
            for (const name of targets) {
                const dir = path.join(root,'clients',name);
                if (!fs.existsSync(path.join(dir,'client.json'))) continue;
                const key = name.toLowerCase();
                if (!records.has(key)) records.set(key,activity(dir,script));
                records.get(key).step(step,child);
            }
        },
        finish(failed) {
            let error;
            for (const record of records.values()) {
                try { record.finish(failed); } catch (e) { error ??= e; }
            }
            if (error) throw error;
        },
    };
}

/** Runs scripts or functions in order until one fails. A started job always awaits onFinish before releasing its slot. */
export function startJob(name, steps, onFinish, extraCopies = []) {
    if (job && !job.done) return { text: `"${job.name}" is still running. Call progress until it ends, then try again.`, failed: true };
    const root = process.env.D365_ROOT || 'C:\\D365';
    const scripts = steps.filter(s => s.script);
    const copies = scripts.map(s => s.values?.Client).filter(Boolean);
    const heavy = scripts.some(s => s.script === 'prepare-references' && !s.values.Client) ? 'exclusive'
        : scripts.some(s => ['build','prepare-client','prepare-references','sync-database','run-tests','try-version','start-dynamics'].includes(s.script));
    const locks = [...copies,...extraCopies];
    let release, record;
    try {
        if (locks.length || heavy) release = reserve(root,locks,heavy);
        for (const name of extraCopies) assertIdle(path.join(root,'clients',name));
        for (const client of copies) {
            const dir = path.join(root,'clients',client);
            if (fs.existsSync(path.join(dir,'client.json'))) activeCopy(dir);
        }
        const mutation = scripts.find(s => ['build','prepare-client','prepare-references','get-latest','run-tests','merge','check-in','try-version','remove-version','task-workspace','start-dynamics','set-packages'].includes(s.script)
            && (s.values?.Client || s.values?.AllClients) && !s.values.Preview && !['list','compare'].includes(s.values.Action));
        if (mutation) {
            for (const client of copies) assertIdle(path.join(root,'clients',client));
            record = journal(root,mutation,copies,extraCopies);
        }
    } catch (e) { release?.(); throw e; }
    const current = job = { name, output: '', done: false, failed: false, started: Date.now() };
    const add = (text) => { current.output += text; };
    const fail = (error) => { add(`ERROR: ${error?.message ?? error}\n`); current.failed = true; };
    current.finished = (async () => {
        try {
            if (typeof steps[0] === 'function') record?.step('preparation');
            for (const step of steps) {
                if (typeof step === 'function') add(`${await step()}\n`);
                else {
                    record?.step(step.script);
                    if (step.prepare) add(step.prepare()+'\n');
                    if (await runScript(step, add, record) !== 0) { current.failed = true; break; }
                    step.complete?.();
                }
            }
        } catch (e) { fail(e); }
        if (onFinish) {
            try {
                const text = await onFinish();
                if (text) add(`${text}\n`);
            } catch (e) { fail(e); }
        }
        try { record?.finish(current.failed); } catch (e) { fail(e); }
        finally { release?.(); current.done = true; }
    })();
    return readJob();
}

/** Waits for the current job, but not longer than waitMs. */
export async function readJob() {
    if (!job) return { text: 'Nothing is running.' };
    const current = job;
    let timer;
    await Promise.race([current.finished, new Promise((r) => { timer = setTimeout(r, waitMs); })]);
    clearTimeout(timer);
    // Keep progress visible even when the current step has printed hundreds of lines.
    // Progress markers never take space away from the final diagnostics.
    let phase, pkg;
    const lines = current.output.replace(/\r/g, '').trimEnd().split('\n').filter(line => {
        if (/^\[Phase \d+\/\d+\] /.test(line)) { phase = line; pkg = undefined; return false; }
        if (/^\[Package \d+\/\d+\] /.test(line)) { pkg = line; return false; }
        if (pkg && line.includes(' : ok,')) pkg = undefined;
        return true;
    });
    const progress = current.done && !current.failed ? [] : [phase, pkg].filter(Boolean);
    const limit = !current.done && progress.length ? 8 : 200;
    const output = [...progress, ...(lines.length > limit ? ['...'] : []), ...lines.slice(-limit)].join('\n');
    const seconds = Math.round((Date.now() - current.started) / 1000);
    if (!current.done) return { text: `${output}\n\n"${current.name}" is still running after ${seconds} s. Tell the user, then call progress.` };
    return { text: `${output}\n\n"${current.name}" ${current.failed ? 'FAILED' : 'finished'} after ${seconds} s.`, failed: current.failed };
}
