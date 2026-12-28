// Claude Code and Codex use these hooks to keep a conversation on one client,
// protect read-only files and flag outstanding local checks.
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(process.env.D365_ROOT || 'C:\\D365');
const input = JSON.parse(fs.readFileSync(0, 'utf8'));
const { hook_event_name: event, tool_name: tool = '', tool_input: args = {} } = input;
const sessions = path.join(root, 'tools', 'cockpit-sessions');
const session = path.join(sessions, String(input.session_id).replace(/[^\w-]/g, ''));
const answer = (o) => { console.log(JSON.stringify(o)); process.exit(0); };
const decide = (permissionDecision, permissionDecisionReason) => answer({ hookSpecificOutput: { hookEventName: event, permissionDecision, permissionDecisionReason } });
const file = (client, ...parts) => path.join(root, 'clients', client, ...parts);
const openClient = () => {
    try { const client = fs.readFileSync(session, 'utf8'); return fs.existsSync(file(client, 'client.json')) ? client : undefined; } catch { return undefined; }
};
const readClient = (client) => JSON.parse(fs.readFileSync(file(client, 'client.json'), 'utf8').replace(/^\uFEFF/, ''));
const family = (client) => readClient(client).branchOf ?? client;   // Contoso and its branch Contoso-UAT belong together

// Claude Code edits one file at a time. Codex sends a patch that can touch, delete or move several.
const edited = tool === 'apply_patch'
    ? [...String(args.command ?? '').matchAll(/^\s*\*\*\* (?:(?:Add|Update|Delete) File|Move to): (.+?)\s*$/gm)].map((m) => m[1])
    : /^(Edit|Write)$/.test(tool) && args.file_path ? [args.file_path] : [];

const place = (target) => path.relative(root, path.resolve(input.cwd ?? '.', target)).split(path.sep);
const isClientFile = (target) => { const [area, , ...rest] = place(target); return area.toLowerCase() === 'clients' && rest.length > 0; };

function checkEdit(target) {
    const [area, client, ...rest] = place(target);
    if (area.toLowerCase() === 'versions' && event === 'PreToolUse') decide('deny', 'Microsoft files are shared by every client and never change. Extend them from a client package.');
    if (!isClientFile(target)) return;
    if (event === 'PostToolUse') {
        for (const f of ['needs-build', 'needs-test']) fs.writeFileSync(file(client, 'build', f), '');
        return;
    }
    const current = openClient();
    if (!current) decide('deny', `Call open_client with ${client} first.`);
    if (current.toLowerCase() !== client.toLowerCase() && family(client) === family(current)) decide('deny', `This conversation is on ${current}. Call open_client with ${client} to move to that branch.`);
    if (current.toLowerCase() !== client.toLowerCase()) decide('deny', `This conversation works on ${current}. Work on ${client} needs its own conversation.`);
    if (rest[0].toLowerCase() !== 'src') decide('deny', `Only ${file(client, 'src')} can be edited. The rest is generated.`);
    const locked = [].concat(readClient(client).readOnly ?? []).find((p) => p.toLowerCase() === rest[2]?.toLowerCase());
    if (locked) decide('deny', `${locked} is read-only for this client. Extend it from a writable package.`);
}

if (event === 'PostToolUse' && tool.endsWith('__open_client')) {
    const client = fs.readdirSync(path.join(root, 'clients')).find((n) => n.toLowerCase() === String(args.client).toLowerCase());
    if (client && (!openClient() || family(client) === family(openClient()))) {
        fs.mkdirSync(sessions, { recursive: true });
        fs.writeFileSync(session, client);
    }
} else if (event === 'PreToolUse' && tool.endsWith('__check_in')) {
    const checks = args.mergeMode === 'quick' ? ' Quick merge skips the local build and tests.' : '';
    if (args.code) decide('ask', `Check in to Azure DevOps, ${args.action} work item ${args.workItem}: ${args.comment}${checks}`);
} else if (event === 'UserPromptSubmit') {   // Codex only: see requireAnswer in server.mjs
    if (openClient()) fs.writeFileSync(file(openClient(), 'build', 'user-message'), '');
} else if (event === 'Stop') {
    const client = openClient();
    if (!client || input.stop_hook_active) process.exit(0);
    const untested = fs.existsSync(file(client, 'build', 'needs-test')) && fs.existsSync(file(client, 'run', 'database-ready'));
    if (fs.existsSync(file(client, 'build', 'needs-build')) || untested) {
        answer({ decision: 'block', reason: `Local checks are pending for ${client}. For ordinary edits call build_and_test and follow xpp-change. For a merge follow merge-branches. If the user chose Quick for this merge, leave the checks pending and report what was skipped without starting a build. If stopping on purpose, explain why.` });
    }
} else if (edited.length) {
    for (const f of edited) checkEdit(f);
    // The source is outside the folder of the conversation. Whoever accepts edits there accepts them for the client they opened.
    if (tool !== 'apply_patch' && event === 'PreToolUse' && input.permission_mode === 'acceptEdits' && isClientFile(edited[0])) decide('allow', `Source of ${openClient()}, the client of this conversation`);
} else if (event === 'PreToolUse') {
    // Commands, searches and reads: whatever names the folder of another client is refused. This stops mistakes. It is not
    // a sandbox: a command can still build a path in ways that are not seen here.
    const current = openClient();
    if (!current) process.exit(0);
    const text = Object.values(args).filter((v) => typeof v === 'string').join('\n').replace(/[\\/]+/g, '/').toLowerCase();
    const names = (n) => new RegExp(`(^|[^\\w-])clients/${n.toLowerCase()}(?![\\w-])`).test(text);
    const other = fs.readdirSync(path.join(root, 'clients')).find((n) => names(n) && family(n) !== family(current));
    if (other) decide('deny', `This conversation works on ${current}. ${other} needs its own conversation: its code must not be read or changed from here.`);
    if (new RegExp(`${path.basename(root).toLowerCase()}/clients/?($|["'\\s*?{])`, 'm').test(text)) decide('deny', `This conversation works on ${current}. Use ${file(current)} instead of the folder of every client.`);
}
