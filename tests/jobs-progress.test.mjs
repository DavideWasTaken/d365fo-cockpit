import test from 'node:test';
import assert from 'node:assert/strict';
import { startJob, readJob } from '../mcp/jobs.mjs';

test('a long build keeps the current phase and package visible without repeating the full log', async t => {
    const timer = globalThis.setTimeout;
    t.mock.method(globalThis, 'setTimeout', fn => timer(fn, 0));
    let finish;
    const pause = new Promise(resolve => { finish = resolve; });
    const phase = '[Phase 1/6] Build packages (5 remaining)';
    const pkg = '[Package 2/3] Compiling Shop';
    const running = await startJob('preparation', [
        () => [phase, '[Package 1/3] Compiling Base', 'Base : ok', ...Array(210).fill('details'), pkg].join('\r\n'),
        () => pause,
        () => { throw new Error('Compiler failed'); },
    ]);
    finish('Shop : FAILED\nCompile Error: missing field');
    const failed = await readJob();
    assert.ok(running.text.includes(phase) && running.text.includes(pkg));
    assert.doesNotMatch(running.text, /Compiling Base/);
    assert.match(running.text, /still running/);
    assert.ok(running.text.split('\n').length < 20);
    assert.equal(failed.failed, true);
    assert.match(failed.text, /Shop : FAILED\nCompile Error: missing field\nERROR: Compiler failed/);
    assert.match(failed.text, /"preparation" FAILED/);
});

test('a later phase replaces the package and completed jobs keep the diagnostics', async t => {
    const timer = globalThis.setTimeout;
    t.mock.method(globalThis, 'setTimeout', fn => timer(fn, 0));
    let finish;
    const pause = new Promise(resolve => { finish = resolve; });
    const running = await startJob('preparation', [
        () => '[Phase 1/3] Build packages (2 remaining)\n[Package 1/1] Compiling Shop\nShop : ok\n  best practices: 1 warning',
        () => '[Phase 2/3] Index X++ (1 remaining)',
        () => pause,
    ]);
    finish('Example : ready');
    const done = await readJob();
    assert.match(running.text, /Phase 2\/3/);
    assert.doesNotMatch(running.text, /Phase 1\/3|Compiling Shop/);
    assert.equal(done.failed, false);
    assert.match(done.text, /Shop : ok\n  best practices: 1 warning\nExample : ready/);
});
