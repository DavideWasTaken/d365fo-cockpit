import path from 'node:path';
import { read, write, snapshot, differences, safeNotes, sha } from './lifecycle.mjs';

const revision = current => sha(JSON.stringify(current));

// This stage compares observations. It cannot decide that a failing test proves a custom defect.
export function reproduction(dir,args,live) {
    const {workItem,action} = args;
    if (!Number.isSafeInteger(workItem) || workItem < 1) throw new Error('Supply a positive work item.');
    const file = path.join(dir,'sessions',workItem+'-reproduction.json');
    const saved = read(file);
    const current = snapshot(dir);
    if (action === 'report') {
        if (!saved) throw new Error('No recorded attempt for this work item.');
        const report = saved.report;
        const stale = report.revision !== revision(current) || (live && (report.build !== live.build || !live.database ||
            (report.attempt && report.attempt !== live.regressionAttempt) ||
            (report.state === 'VERIFIED' && (!report.attempt || !['none','passed'].includes(live.tests) || live.regressions !== 'passed'))));
        return stale ? {...report,state:'STALE',next:'Repeat validation and the original scenario with current evidence.'} : report;
    }
    const baseline = action === 'baseline';
    if (!baseline && (args.cause !== 'custom' || !args.evidence?.trim())) throw new Error('Verify a fix only for an evidenced custom defect. Record other causes in task_session and leave code alone.');
    if (!baseline && (saved?.initial?.state !== 'REPRODUCED' || !saved.initial.method)) throw new Error('No reproduced method failure for this copy and work item. Repeat the baseline.');
    const {test,expected,actual,method:requested} = baseline ? args : saved.initial;
    if (!test || !expected?.trim() || !actual?.trim()) throw new Error('Supply a reviewed regression class, expected and actual behavior.');
    if (requested !== undefined && !/^[a-z_]\w*$/i.test(requested)) throw new Error('Supply the SysTest method name.');
    safeNotes({test,expected,actual,evidence:args.evidence});
    const files = baseline ? [] : differences(saved.before.files,current.files);
    if (!baseline) {
        if (saved.before.environment !== current.environment) throw new Error('Environment changed. Repeat the baseline.');
        if (!files.length) throw new Error('No source change since reproduction.');
        if (files.some(f => f.toLowerCase().endsWith('/axclass/'+test.toLowerCase()+'.xml')))
            throw new Error('Original test changed. Reproduce the new baseline first.');
        const config = read(path.join(dir,'client.json'));
        if (files.some(f => !config.packages.includes(f.split('/')[0]) ||
            config.readOnly?.some(p => p.toLowerCase() === f.split('/')[0].toLowerCase()))) throw new Error('Unreviewed or read-only package changed.');
    }
    const previous = read(path.join(dir,'build','regression-results.json'))?.attempt;
    return {test,finish(result,validation) {
        const {build,database,tests,regressions,regressionAttempt} = validation;
        const cases = result?.methods?.filter(c => c.test === test && (!requested || c.method.toLowerCase() === requested.toLowerCase())) ?? [];
        const observed = cases.length === 1 ? cases[0] : null;
        const matches = database && result?.id === build && result.attempt && result.attempt !== previous && result.tests?.includes(test)
            && observed && observed.status === result.status && revision(snapshot(dir)) === revision(current);
        let state = 'UNKNOWN';
        if (matches && baseline && result.status === 'failed' && result.tests.length === 1) state = 'REPRODUCED';
        if (matches && baseline && result.status === 'passed') state = 'NOT_REPRODUCED';
        if (matches && !baseline && build !== saved.initial.build && result.status === 'passed' && ['none','passed'].includes(tests)
            && regressions === 'passed' && regressionAttempt === result.attempt) state = 'VERIFIED';
        const report = {state,workItem,test,method:observed?.method ?? requested,attempt:result?.attempt,expected,actual,build,revision:revision(current),files,
            previousBuild:saved?.initial?.build,cause:args.cause,evidence:args.evidence,
            checkedAt:new Date().toISOString(),next:state === 'VERIFIED' ?
                'Review the complete diff and repeat any UI scenario. Request a check_in preview only on the linked primary copy.' :
                'Review test evidence and configuration. No submission or code change is authorized.'};
        write(file,baseline ? {initial:report,before:current,report} : {...saved,report});
        return report;
    }};
}
