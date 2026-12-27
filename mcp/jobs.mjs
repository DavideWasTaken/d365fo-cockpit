// Runs the PowerShell scripts, one job at a time. A job that takes long keeps running while the tool call returns,
// so the conversation never blocks: the "progress" tool reads the rest.
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const runner = fileURLToPath(new URL('./run.ps1', import.meta.url));
const waitMs = 90_000;
let job;

function runScript({ script, values = {} }, onText) {
    return new Promise((resolve) => {
        const p = spawn('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', runner], {
            windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'],
            env: { ...process.env, COCKPIT_CALL: JSON.stringify({ script, values }) },
        });
        for (const stream of [p.stdout, p.stderr]) { stream.setEncoding('utf8'); stream.on('data', onText); }
        p.on('error', (e) => { onText(`ERROR: ${e.message}\n`); resolve(1); });
        // Not "close": a program that stays open, as the web site does, inherits the output and would keep it open too.
        p.on('exit', (code) => setTimeout(() => { p.stdout.destroy(); p.stderr.destroy(); resolve(code ?? 1); }, 300));
    });
}

/** Runs scripts or functions in order until one fails. A started job always awaits onFinish before releasing its slot. */
export function startJob(name, steps, onFinish) {
    if (job && !job.done) return { text: `"${job.name}" is still running. Call progress until it ends, then try again.`, failed: true };
    const current = job = { name, output: '', done: false, failed: false, started: Date.now() };
    const add = (text) => { current.output += text; };
    const fail = (error) => { add(`ERROR: ${error?.message ?? error}\n`); current.failed = true; };
    current.finished = (async () => {
        try {
            for (const step of steps) {
                if (typeof step === 'function') add(`${await step()}\n`);
                else if (await runScript(step, add) !== 0) { current.failed = true; break; }
            }
        } catch (e) { fail(e); }
        if (onFinish) {
            try {
                const text = await onFinish();
                if (text) add(`${text}\n`);
            } catch (e) { fail(e); }
        }
        current.done = true;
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
