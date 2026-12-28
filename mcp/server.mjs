// The one MCP server of D365FO Cockpit. Claude Code or Codex starts it with each conversation and stops it at the end.
// It sets up the PC and the clients, and connects the conversation to one client: from then on it passes the
// X++ tools of that client's own d365fo-mcp server through.
import fs from 'node:fs';
import https from 'node:https';
import path from 'node:path';
import { createRequire } from 'node:module';
import { pathToFileURL } from 'node:url';
import { startJob, readJob } from './jobs.mjs';
import { selectNaming, checkCreation } from './naming.mjs';
import { withClientReferences } from './custom-references.mjs';
import { referenceState } from './reference-state.mjs';

const identity = { name: 'd365fo-cockpit', version: '1.6.0' };
const root = process.env.D365_ROOT || 'C:\\D365';
const d365fo = path.join(root, 'tools', 'mcp', 'node_modules', 'd365fo-mcp', 'dist', 'index.js');
const sdk = createRequire(d365fo);   // the MCP library comes with d365fo-mcp
const load = (name) => import(pathToFileURL(sdk.resolve(`@modelcontextprotocol/sdk/${name}`)));
const { Server } = await load('server/index.js');
const { StdioServerTransport } = await load('server/stdio.js');
const { Client } = await load('client/index.js');
const { StdioClientTransport } = await load('client/stdio.js');
const { ListToolsRequestSchema, CallToolRequestSchema } = await load('types.js');

// --- Clients

const clientDir = (name) => path.join(root, 'clients', name);
const has = (name, ...parts) => fs.existsSync(path.join(clientDir(name), ...parts));
const indexReady = name => has(name, 'mcp', 'data', 'xpp-metadata.db') && !has(name, 'mcp', 'data', 'index-incomplete');
const listFolder = (dir) => { try { return fs.readdirSync(dir); } catch { return []; } };
const clientNames = () => listFolder(path.join(root, 'clients')).filter((n) => has(n, 'client.json'));
const versions = () => listFolder(path.join(root, 'versions'));
const readClient = (name) => JSON.parse(fs.readFileSync(path.join(clientDir(name), 'client.json'), 'utf8').replace(/^\uFEFF/, ''));

const family = (name) => readClient(name).branchOf ?? name;   // Contoso and its branch Contoso-UAT belong together
const mergeOnly = c => Boolean(c.tfvc?.branch && (c.branchOf || c.tfvc.mergeFrom));
const mergeModes = ['quick', 'standard', 'full'];
const mergeChecks = 'After reviewing dependencies and resolving conflicts, ask once per merge before building unless the user already chose. Quick skips local build, database sync, SysTest and UI. Standard runs build_and_test without UI. Full adds the local UI test. Recommend Standard for conflicts or uncertain dependencies. Pass mergeMode to check_in for both preview and send. Sending requires separate approval of the preview.';

let open;          // the client of this conversation
let xpp;           // connection to that client's d365fo-mcp server
let xppTools = [];
let naming;        // conventions of the writable model selected for this conversation
// These expect a development VM. build_and_test replaces them.
const hidden = new Set(['build_d365fo_project', 'run_bp_check', 'run_systest_class']);
const writers = new Set(['d365fo_file', 'generate_object', 'labels']);

function findClient(name) {
    const found = clientNames().find((n) => n.toLowerCase() === String(name).toLowerCase());
    if (!found) throw new Error(`There is no client "${name}". Clients: ${clientNames().join(', ') || 'none yet'}. Ask the user which one, or add it with add_client.`);
    if (open && family(found) !== family(open)) throw new Error(`This conversation works on ${open}. To keep clients apart, ask the user to open a new conversation for ${found}.`);
    return found;
}

function openClient() {
    if (!open) throw new Error('No client is open in this conversation. Call open_client first.');
    return open;
}

async function startXpp(config, database, modelEnv) {
    const transport = new StdioClientTransport({
        command: process.execPath, args: [d365fo], stderr: 'ignore',
        env: {
            ...process.env, ...modelEnv, D365FO_CONFIG: config,
            // axdb_sql: read-only queries on this client's local test database, and on no other.
            ...(database ? { D365FO_SQL_ENABLED: 'true', D365FO_SQL_SERVER: 'localhost', D365FO_SQL_TRUST_CERTIFICATE: 'true', D365FO_SQL_DATABASE: database } : {}),
        },
    });
    const connection = new Client(identity);
    await connection.connect(transport);
    const { tools } = await connection.listTools();
    const sql = tools.find(t => t.name === 'axdb_sql');
    if (sql) sql.description = 'Read-only SQL on the local test database of the active working copy. Fetch contract first, then use status to verify the database after switching branches.';
    return { connection, tools: tools.filter((t) => !hidden.has(t.name)) };
}

// Claude Code follows a tool list that changes during the conversation. Codex reads it once, so it gets the X++ tools
// from the start: they answer only after open_client.
async function toolsBeforeOpening() {
    if (/claude/i.test(server.getClientVersion()?.name ?? '')) return [];
    try {
        const { connection, tools } = await startXpp(path.join(root, 'no-client.json'), 'none');
        await connection.close();
        return tools;
    } catch { return []; }
}

async function connect(name, profile = selectNaming(clientDir(name), name === open ? naming?.model : undefined)) {
    if (!indexReady(name)) throw new Error(`The X++ index of ${name} is incomplete. Run prepare_client again.`);
    // Keep prepare's grounding tokens alive when a second lookup confirms the same settings.
    const reuse = xpp && open === name && JSON.stringify(naming.env) === JSON.stringify(profile.env);
    if (reuse) { naming = profile; return; }
    await disconnect();
    const { connection, tools } = await startXpp(path.join(clientDir(name), 'mcp', 'd365fo-mcp.json'), has(name, 'run', 'database-ready') && `D365_${name.replace(/\W/g, '_')}`, profile.env);
    naming = profile;
    xpp = connection;
    xppTools = tools;
    connection.onclose = () => { if (xpp === connection) xpp = undefined; };
}

// The X++ server follows its own writes only. After any other change of the source, its index is brought up to date here.
async function refreshIndex(name) {
    if (!xpp || open !== name) return `${name} : the X++ index follows when the client is opened or prepared`;
    const source = path.join(clientDir(name), 'src', 'Metadata');
    const models = [].concat(readClient(name).packages ?? []).flatMap((p) => listFolder(path.join(source, p, 'Descriptor')).filter((f) => f.endsWith('.xml'))
        .map((f) => /<Name>([^<]+)<\/Name>/.exec(fs.readFileSync(path.join(source, p, 'Descriptor', f), 'utf8'))?.[1]).filter(Boolean));
    for (const model of models) {
        const r = await xpp.callTool({ name: 'update_symbol_index', arguments: { model } }, undefined, { timeout: 600_000 });
        if (r.isError) return `${name} : the X++ index of ${model} was not updated, call prepare_client. ${r.content?.[0]?.text ?? ''}`;
    }
    return `${name} : X++ index up to date`;
}

async function disconnect() {
    const connection = xpp;
    xpp = undefined;
    await connection?.close();
}

function describe(name) {
    const c = readClient(name);
    const readOnly = [].concat(c.readOnly ?? []);
    const writable = [].concat(c.packages ?? []).filter((p) => !readOnly.includes(p));
    return [
        `Client ${name}, Dynamics ${c.version}`,
        `Packages you may change: ${writable.join(', ')}`,
        naming.description,
        `Read-only packages: ${readOnly.join(', ') || 'none'}. Extend them from a writable package instead.`,
        `Source: ${path.join(clientDir(name), 'src', 'Metadata')}`,
        has(name, 'run', 'database-ready') ? 'Local test database: ready' : 'Local test database: none, so tests cannot run',
        referenceState(clientDir(name)).message,
        c.tfvc?.branch ? `Azure DevOps: ${c.tfvc.collection} ${c.tfvc.branch}`
            : 'Azure DevOps: not linked, so get_latest, work_items and check_in are off',
        ...(c.tfvc?.branch ? [`Ordinary check-ins: ${c.branchOf ?? name} (${c.tfvc.mergeFrom ?? c.tfvc.branch})`] : []),
        ...(mergeOnly(c) ? [`Active copy ${name} is merge-only. Use open_client on ${c.branchOf} for development. Follow merge-branches for a merge.`] : []),
        ...clientNames().filter((n) => n !== name && family(n) === family(name)).map((n) => `${readClient(n).trialOf ? `Trial copy on Dynamics ${readClient(n).version}` : `Other branch of the same client: ${readClient(n).tfvc?.branch}`}: ${n}. open_client moves there.`),
        ...(has(name, 'build', 'needs-build') || (has(name, 'build', 'needs-test') && has(name, 'run', 'database-ready')) ? ['The source holds earlier changes that were not built and tested yet.'] : []),
        ...(c.trialOf ? [`This is a trial copy of ${c.trialOf}, to make its code work on Dynamics ${c.version}. Its changes reach ${c.trialOf} with try_version, action apply.`] : []),
        '',
        'Rules: look names up with the X++ tools before writing them. Extend Microsoft code, never change it. Never read or copy code of another client.',
        mergeOnly(c) ? mergeChecks : 'For ordinary X++ changes follow xpp-change. Run build_and_test and a browser check when forms are involved before proposing check_in. For a merge into this branch follow merge-branches.',
    ].join('\n');
}

// In Codex a hook cannot ask the user, and Codex can be set to never ask. So a check-in needs a message of the user after
// the preview: the hook in guard.mjs notes each one. Without approved hooks there is no note, and nothing is sent.
let previewed;
function requireAnswer(values) {
    // A reply to a later Standard preview must not authorize an earlier Quick request.
    if (previewed?.request !== JSON.stringify(values)) throw new Error('Nothing was sent. Use the same working copy, merge mode and details as the latest preview, or request a new preview and approval.');
    if (!/codex/i.test(server.getClientVersion()?.name ?? '')) return;
    const note = path.join(clientDir(values.Client), 'build', 'user-message');
    const answered = fs.existsSync(note) && fs.statSync(note).mtimeMs > previewed.at;
    if (!answered) throw new Error('Nothing was sent. Show the user the preview and wait for their answer: a check-in needs a message of the user after it. If the user did answer, the hooks of this plugin are not active: ask them to type /hooks and approve them, then start from the preview.');
}

const markChanged = (name) => { for (const f of ['needs-build', 'needs-test']) fs.writeFileSync(path.join(clientDir(name), 'build', f), ''); };

async function waitForSite(name) {
    const url = `https://localhost:${41300 + readClient(name).mcpPort}/`;
    for (const end = Date.now() + 150_000; Date.now() < end; await new Promise((r) => setTimeout(r, 1000))) {
        const status = await new Promise((resolve) => {
            const r = https.get(url, { rejectUnauthorized: false, timeout: 60_000 }, (a) => { a.resume(); resolve(a.statusCode); });
            r.on('error', () => resolve(0));
            r.on('timeout', () => r.destroy());
        });
        if (status >= 500) throw new Error(`${name} answers with error ${status} at ${url}. See ${path.join(clientDir(name), 'run', 'logs', 'web.log')}`);
        if (status) return `${name} is open at ${url}. A form opens directly with ${url}?cmp=DAT&mi=<display menu item>.`;
    }
    throw new Error(`${name} did not answer at ${url} in time.`);
}

// --- Tools

const text = (description) => ({ type: 'string', description });
const list = (description) => ({ type: 'array', items: { type: 'string' }, description });
const flag = (description) => ({ type: 'boolean', description });
const clientInput = text('Client name');
const lcsFiles = (v) => `Ask the user to download these from LCS, Shared asset library, into one folder, and to tell you the folder:
- NuGet packages for ${v}: Microsoft.Dynamics.AX.Platform.CompilerPackage, and Microsoft.Dynamics.AX.Platform, Application1, Application2 and ApplicationSuite, each ending in .DevALM.BuildXpp
- Application package: FinanceAndOperations_<build>_Application.zip
- Asset type Model: "Microsoft Dynamics 365 Finance + Operations (on-premises), Version ${v} Empty Data.zip"
Then call add_version.`;

const tools = [
    {
        name: 'status', readOnly: true,
        description: 'Checks local setup, silently renews saved Azure DevOps sessions when possible and verifies each client account and TFVC read access. CHECK means access needs attention and local work can continue.',
        input: { localOnly: flag('Check local setup without contacting Azure DevOps') },
        run: ({ localOnly }) => startJob('status', [{ script: 'check-setup', values: { LocalOnly: localOnly === true } }]),
    },
    {
        name: 'check_client_version', readOnly: true,
        description: 'Compare local Dynamics NuGet packages with successful Azure DevOps builds. Shows branch mappings and build dates. A build does not prove which version is deployed.',
        input: { client: clientInput }, required: ['client'],
        run: ({ client }) => startJob('version check', [{ script: 'check-client-version', values: { Client: findClient(client) } }]),
    },
    {
        name: 'install_sql',
        description: 'Installs SQL Server 2022 Developer and Microsoft ODBC Driver 17 for the local test databases. Windows asks for administrator rights: warn the user first.',
        input: { licensesAccepted: flag('True only after the user has read and accepted both Microsoft licenses in this conversation') }, required: ['licensesAccepted'],
        run: ({ licensesAccepted }) => {
            if (licensesAccepted !== true) throw new Error('The user must accept the licenses of SQL Server 2022 Developer and ODBC Driver 17 first.');
            return startJob('SQL Server setup', [{ script: 'install-sql', values: { AcceptLicenses: true } }]);
        },
    },
    {
        name: 'add_version',
        description: 'Installs the Microsoft files of one Dynamics version, shared by every client on it, from the folder where the user downloaded them from LCS. Takes several minutes, once per version.',
        input: { version: text('For example 10.0.45'), folder: text('Folder with the downloaded files') }, required: ['version', 'folder'],
        run: ({ version, folder }) => startJob(`version ${version}`, [{ script: 'add-version', values: { Version: version, From: folder } }]),
    },
    {
        name: 'remove_version',
        description: 'Removes a Dynamics version. With client: only from that client (links, build, index, local database with its test data). With allClients: from every client on it, then Microsoft\'s files too, about 25 GB. With neither: only Microsoft\'s files, refused while a client uses them. The source of the clients is never touched. Ask the user first, and say which clients lose their environment: having it again means prepare_client, or downloading the version again.',
        input: { version: text('The old version, for example 10.0.45'), client: clientInput, allClients: { type: 'boolean' } }, required: ['version'],
        run: ({ version, client, allClients }) => {
            if (client && allClients) throw new Error('Give either client or allClients.');
            return startJob(`remove version ${version}`, [
                async () => { await disconnect(); return `Dynamics ${version} : starting`; },   // the server keeps the index open
                { script: 'remove-version', values: { Version: version, Client: client && findClient(client), AllClients: allClients } },
            ]);
        },
    },
    {
        name: 'try_version',
        description: 'Tries a new Dynamics version on a client before the update. try: copies the client into a trial copy named <client>-<version with dashes>, on this PC only, then builds it, prepares its database and lists what breaks. Fix that in the copy, after open_client on it, with the xpp-change skill. apply: only when the client itself was updated and the user said so. It moves the client to the new version with the fixes of the copy, as pending changes, and starts from a new empty local database: call prepare_client next. remove: deletes the copy and its local database, only after the user\'s yes.',
        input: { client: clientInput, version: text('The new version, for example 10.0.49'), action: { type: 'string', enum: ['try', 'apply', 'remove'] } }, required: ['client', 'version', 'action'],
        run: ({ client, version, action }) => {
            const Client = findClient(client);
            if (!versions().includes(version)) throw new Error(`Dynamics ${version} is not on this PC. Installed: ${versions().join(', ') || 'none'}.\n${lcsFiles(version)}`);
            const copy = `${Client}-${version.replaceAll('.', '-')}`;
            return startJob(`${action} ${version} on ${Client}`, [
                ...(action === 'try' ? [] : [async () => { await disconnect(); return `${Client} : starting`; }]),   // the server keeps the index open
                { script: 'try-version', values: { Client, Version: version, Apply: action === 'apply', Remove: action === 'remove' } },
                action === 'try' ? { script: 'prepare-client', values: { Client: copy } } : () => {
                    if (open && !has(open, 'client.json')) open = Client;   // the copy is gone
                    return `Next: ${action === 'apply' ? 'prepare_client, then ' : ''}open_client ${Client}.`;
                },
            ]);
        },
    },
    {
        name: 'prepare_references',
        description: 'Lets Microsoft\'s compiler list every use of every standard object of a Dynamics version, so that find_references is exact instead of a search by name. Once per version, one to two hours in the background with 32 GB of memory. It can be interrupted: call it again to go on. Then call prepare_client for the clients on that version.',
        input: { version: text('For example 10.0.45') }, required: ['version'],
        run: ({ version }) => startJob(`references of ${version}`, [{ script: 'prepare-references', values: { Version: version } }]),
    },
    {
        name: 'set_browser_sign_in',
        description: 'Saves the Microsoft Entra identifiers used to open Dynamics in the browser. No secret is needed. The app belongs to the user\'s own company, never to a client.',
        input: { tenant: text('Directory (tenant) id'), application: text('Application (client) id'), user: text('User name for the sign-in, such as you@company.com') }, required: ['tenant', 'application', 'user'],
        run: ({ tenant, application, user }) => {
            const id = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
            if (!id.test(tenant) || !id.test(application) || !/^[^\s@]+@[^\s@]+$/.test(user)) throw new Error('Tenant and application are GUIDs, and user is an address such as you@company.com.');
            fs.writeFileSync(path.join(root, 'sign-in.json'), JSON.stringify({ tenant, application, user }, null, 2));
            return { text: 'Saved. Each client also needs its own redirect address of type Web in the app: the dynamics tool prints it.' };
        },
    },
    {
        name: 'add_client',
        description: 'Creates a new client on this PC. It connects to nothing. For a real client give the Azure DevOps organization: the branch and the packages can be found after the sign-in.',
        input: {
            name: text('Letters, digits, - and _'), version: text('Dynamics version, for example 10.0.45'),
            clientAgreed: flag('True only if the user confirmed that this client allows its source on this PC and its use with an AI assistant, or that the client is fictitious'),
            collection: text('Azure DevOps organization, for example https://dev.azure.com/contoso'), branch: text('TFVC folder that contains Metadata, for example $/ERP/Trunk/Main'),
            packages: list('Custom packages, in dependency order. Leave out to find them after get_latest'), readOnly: list('Packages nobody may change here, usually third-party'),
        },
        required: ['name', 'version', 'clientAgreed'],
        run: ({ name, version, clientAgreed, collection, branch, packages, readOnly }) => {
            if (clientAgreed !== true) throw new Error('Ask the user first: does this client allow its source on this PC, and its use with an AI assistant?');
            if (!versions().includes(version)) throw new Error(`Dynamics ${version} is not on this PC. Installed: ${versions().join(', ') || 'none'}.\n${lcsFiles(version)}`);
            return startJob(`new client ${name}`, [
                { script: 'new-client', values: { Name: name, Version: version, Collection: collection, Branch: branch, Packages: packages, ReadOnly: readOnly } },
                () => collection ? `Next: sign_in_azure_devops${branch ? '' : ', then browse_azure_devops to find the branch'}, then get_latest, set_packages and prepare_client.`
                    : `Next: put the source in ${path.join(clientDir(name), 'src', 'Metadata')}, then ${packages ? '' : 'set_packages and '}prepare_client.`,
            ]);
        },
    },
    {
        name: 'add_branch',
        description: 'Adds a working copy named <client>-<name> for a requested branch comparison or merge. Each copy gets separate source, workspace, build, index and local test database. Use get_latest with preview first, then download and prepare_client on the new name.',
        input: { client: text('The client that has the source branch, usually development'), name: text('Short name, for example UAT'), branch: text('TFVC folder of the new branch, for example $/ERP/Trunk/UAT') }, required: ['client', 'name', 'branch'],
        run: ({ client, name, branch }) => startJob('new branch', [{ script: 'add-branch', values: { Client: findClient(client), Name: name, Branch: branch } }]),
    },
    {
        name: 'sign_in_azure_devops',
        description: 'Saves a separate Microsoft sign-in for this client and its branches. Tries the saved account silently first. Use only when the user is ready for a browser login. Never ask for credentials. Use status for silent checks.',
        input: {
            client: clientInput,
            switchAccount: flag('Use only when the user explicitly wants to replace the saved Microsoft account for this client. A failed sign-in keeps the previous profile.'),
        }, required: ['client'],
        run: ({ client, switchAccount }) => {
            const name = findClient(client);
            return startJob(`sign-in of ${name}`, [{ script: 'sign-in', values: { Client: name, SwitchAccount: switchAccount === true } }]);
        },
    },
    {
        name: 'browse_azure_devops', readOnly: true,
        description: 'Lists the folders under a TFVC path of the client\'s organization, to find the branch: the folder that contains Metadata.',
        input: { client: clientInput, path: text('TFVC path. Default $/') }, required: ['client'],
        run: ({ client, path: folder }) => startJob('browse', [{ script: 'browse-source', values: { Client: findClient(client), Path: folder || '$/' } }]),
    },
    {
        name: 'get_latest',
        description: 'Downloads Metadata from Azure DevOps while keeping local edits. The first preview registers a private TFVC workspace. Show the preview before downloading. No check-in. After download call prepare_client.',
        input: { client: clientInput, branch: text('Only the first time: TFVC folder that contains Metadata'), preview: flag('Only show what would change. The first time it also creates a private workspace on the server') }, required: ['client'],
        run: ({ client, branch, preview }) => {
            const name = findClient(client);
            return startJob('get latest', [{ script: 'get-latest', values: { Client: name, Branch: branch, Preview: preview === true } }, ...(preview === true ? [] : [() => refreshIndex(name)])]);
        },
    },
    {
        name: 'set_packages',
        description: 'Without packages: lists the packages found in the client\'s source, already in dependency order, with publisher and layer. With packages: saves the choice. Ask the user which ones are third-party, so read-only.',
        input: { client: clientInput, packages: list('Packages to use, in dependency order'), readOnly: list('The ones nobody may change here') }, required: ['client'],
        run: ({ client, packages, readOnly }) => startJob('packages', [{ script: 'set-packages', values: { Client: findClient(client), Packages: packages, ReadOnly: readOnly } }]),
    },
    {
        name: 'prepare_client',
        description: 'After downloading source, build this working copy and prepare its X++ index and local test database. On TFVC branches, only tests in the pending change run by default. Preparing another branch keeps the current branch active.',
        input: { client: clientInput }, required: ['client'],
        run: async ({ client }) => {
            const name = findClient(client);
            return startJob(`preparation of ${name}`, [
                async () => {
                    if (open === name) await disconnect();   // Only this copy's index must be closed.
                    return `${name} : starting`;
                },
                { script: 'prepare-client', values: { Client: name } },
                ...(!open ? [() => `Next: open_client ${name}.`] : []),
            ], async () => {
                if (open === name && !xpp) await connect(name);
                if (open && xpp) return `Active X++ client: ${open}`;
            });
        },
    },
    {
        name: 'refresh_references',
        description: 'Refreshes exact where-used results on demand for the open client. Reuses compiler output for unchanged packages. After a successful build, use this when find_references reports stale data, then repeat the lookup. No source edits, builds or check-ins.',
        run: () => {
            const Client = openClient();
            const state = () => referenceState(clientDir(Client));
            const current = state();
            if (current.state === 'ready') return { text: current.message };
            if (current.state !== 'stale') throw new Error(current.message);
            return startJob(`references of ${Client}`, [
                // The X++ process holds the SQLite file open on Windows.
                async () => { await disconnect(); return current.message; },
                { script: 'prepare-references', values: { Client } },
                () => {
                    const after = state();
                    if (after.state !== 'ready') throw new Error(after.message);
                    return after.message;
                },
            ], async () => {
                if (open === Client && !xpp) await connect(Client);
            });
        },
    },
    {
        name: 'open_client',
        description: 'Call first for X++ work. Selects one local working copy for X++ and local database queries. To compare DEV and UAT, open each branch of the same client in turn, confirm the branch in the reply and restore the original copy afterwards.',
        input: { client: clientInput }, required: ['client'],
        run: async ({ client }) => {
            const name = findClient(client);
            const missing = [
                ![].concat(readClient(name).packages ?? []).length && 'its packages are not chosen: get_latest, then set_packages',
                !indexReady(name) && 'it is not prepared: prepare_client',
            ].filter(Boolean);
            if (missing.length) throw new Error(`${name} is not ready. ${missing.join('. ')}.`);
            await connect(name);
            open = name;
            await server.sendToolListChanged();
            return { text: describe(name) };
        },
    },
    {
        name: 'model_naming',
        description: 'Select a writable model before prepare and inspect conventions learned from its own source. Pass only modelName to inspect. Save rules only when the user has chosen them. Ask about missing rules only when creating an object of that kind. A change of model or rules requires a fresh prepare.',
        input: {
            modelName: text('An exact writable model name from open_client'),
            prefix: text('Prefix for new objects, e.g. ABC. Use - for no prefix'),
            element: text('Metadata extension name, e.g. {0}.ABCExtension'),
            table: text('X++ extension class for a table, e.g. ABC{0}Tbl_Extension'),
            form: text('X++ extension class for a form, e.g. ABC{0}Form_Extension'),
            class: text('X++ extension class for a class, e.g. ABC{0}Class_Extension'),
            reset: list('Return these rules to source inference: prefix, element, table, form, class'),
        },
        required: ['modelName'],
        run: async ({ modelName, ...changes }) => {
            const name = openClient();
            if (!xpp) throw new Error('The X++ tools are being refreshed. Call progress, then try again.');
            const profile = selectNaming(clientDir(name), modelName, changes);
            await connect(name, profile);
            return { text: profile.description };
        },
    },
    {
        name: 'build_and_test',
        description: 'Builds what changed in the open client, checks best practices, updates its local database and runs the SysTest classes of the change. Stops at the first failure. Required for ordinary edits and Standard or Full merges. Skip for a Quick merge.',
        input: { tests: list('Only these test classes, while you fix one. Leave out to run all those of the change, which a finished change needs') },
        run: ({ tests: only }) => {
            const Client = openClient();
            const steps = [...(has(Client, 'build', 'needs-build') ? [() => refreshIndex(Client)] : []), { script: 'build', values: { Client, Changed: true } }];
            if (has(Client, 'run', 'packages')) steps.push({ script: 'sync-database', values: { Client, Changed: true } }, { script: 'run-tests', values: { Client, Tests: only } });
            else steps.push(() => `${Client} : NOT TESTED, it has no local database`);
            steps.push(() => referenceState(clientDir(Client)).message);
            return startJob('build and test', steps);
        },
    },
    {
        name: 'dynamics',
        description: 'Opens the web site of the open client on this PC, with its latest build, and returns the address. Call it again after a build, because the site loads the code when it starts. Close it when the work is done.',
        input: { action: { type: 'string', enum: ['open', 'close'] } }, required: ['action'],
        run: ({ action }) => {
            const Client = openClient();
            if (action === 'close') return startJob('close Dynamics', [{ script: 'start-dynamics', values: { Client, Stop: true } }]);
            return startJob('open Dynamics', [{ script: 'start-dynamics', values: { Client } }, () => waitForSite(Client)]);
        },
    },
    {
        name: 'work_items', readOnly: true,
        description: 'Lists the open Azure DevOps work items of the open client: the user\'s own, or anyone\'s with a text in the title.',
        input: { search: text('Text in the title') },
        run: ({ search }) => startJob('work items', [{ script: 'tasks', values: { Client: openClient(), Search: search } }]),
    },
    {
        name: 'merge',
        description: 'Merges locally into the open branch. Follow merge-branches. list: candidates, optionally filtered by work item. apply: merge the chosen changesets. resolved: close conflicts after editing. undo: discard every pending change, so ask first. ' + mergeChecks,
        input: {
            action: { type: 'string', enum: ['list', 'apply', 'resolved', 'undo'] }, workItem: { type: 'integer', minimum: 1, description: 'With list: only its changesets' },
            changesets: { type: 'array', items: { type: 'integer', minimum: 1 }, description: 'With apply: chosen by the user' }, files: list('With resolved: the files whose conflict is settled'),
            takeSource: flag('With resolved: take the file of the other branch as it is, instead of the one on this PC'), from: text('Another source branch, for example $/ERP/Trunk/UAT to bring a hotfix back. Default: the branch this one was made from'),
        },
        required: ['action'],
        run: ({ action, workItem, changesets, files, takeSource, from }) => {
            const Client = openClient();
            const steps = [{ script: 'merge', values: { Client, Action: action, WorkItem: workItem, Changesets: changesets, Files: files, TakeSource: takeSource === true, From: from } }];
            if (action !== 'list') steps.push(() => refreshIndex(Client));
            if (action === 'apply' || action === 'resolved') {
                // A previous Quick merge can leave this marker in place even for a no-op.
                const stamp = () => fs.statSync(path.join(clientDir(Client), 'build', 'needs-build'), { bigint: true, throwIfNoEntry: false })?.mtimeNs;
                const before = stamp();
                steps.push(() => stamp() !== before ? mergeChecks : '');
            }
            return startJob(`merge ${action}`, steps);
        },
    },
    {
        name: 'check_in',
        description: 'Check in ordinary changes on the primary copy or a complete TFVC merge on either copy. Preview without code. Read the diff and show the branch, files, work item, action, TFVC comment, Discussion entry, mode and checks run or skipped. Only after a clear yes call again with the same arguments and code. Call progress during gated validation. Never resubmit to repair a work item.',
        input: {
            files: list('Every file of an ordinary change, including labels and test classes. Omit for merges.'),
            mergeMode: { type: 'string', enum: mergeModes, description: 'Only for a complete TFVC merge. Use the same choice on preview and send. Quick requires explicit user choice and skips local checks. Standard requires build_and_test. Full also requires a local UI test before preview.' },
            workItem: { type: 'integer', minimum: 1, description: 'Chosen by the user' },
            action: { type: 'string', enum: ['associate', 'resolve'], description: 'Both actions link the verified changeset and post its comment to Discussion. associate keeps the work item state. resolve applies the check-in transition.' },
            comment: text('Approved TFVC comment. The Discussion entry includes the final server comment and changeset number.'),
            testsNotPassed: flag('Send although the tests did not pass. Only if the user was told which tests failed and asked to send anyway. Omit for Quick.'),
            code: text('From the preview, only after the user approves it'),
        },
        required: ['workItem', 'action', 'comment'],
        run: ({ files, workItem, action, comment, mergeMode, testsNotPassed, code }) => {
            const Client = openClient();
            const cfg = readClient(Client);
            if (mergeOnly(cfg) && files?.length) throw new Error(`${Client} is merge-only. Use open_client on ${cfg.branchOf} (${cfg.tfvc.mergeFrom}) for ordinary changes. Nothing was sent.`);
            if (mergeMode !== undefined && !mergeModes.includes(mergeMode)) throw new Error('Invalid mergeMode. Choose quick, standard or full.');
            if (mergeMode && files?.length) throw new Error('A merge must include every pending item. Omit files.');
            if (mergeMode === 'quick' && testsNotPassed) throw new Error('Quick skips checks. Omit testsNotPassed.');
            const values = { Client, Files: files, WorkItem: workItem, Action: action, Comment: comment, MergeMode: mergeMode, TestsNotPassed: testsNotPassed === true };
            if (code) requireAnswer(values);
            previewed = undefined;
            const send = { script: 'check-in', values: { ...values, Code: code } };
            if (code) return startJob('check-in', [send]);
            const steps = mergeMode === 'quick' ? [] : [{ script: 'build', values: { Client, Changed: true } }];
            return startJob('check-in', [...steps, send, () => {
                previewed = { request: JSON.stringify(values), at: Date.now() };
                return '';
            }]);
        },
    },
    {
        name: 'progress', readOnly: true,
        description: 'Waits up to 90 seconds for the running job. During client preparation, reports the current phase and package counts.',
        run: () => readJob(),
    },
];

const definition = (t) => ({
    name: t.name, description: t.description, annotations: { readOnlyHint: t.readOnly === true },
    inputSchema: { type: 'object', properties: t.input ?? {}, ...(t.required ? { required: t.required } : {}), additionalProperties: false },
});

const server = new Server(identity, {
    capabilities: { tools: { listChanged: true } },
    instructions: `Dynamics 365 F&O (X++) development for several clients on this PC. Clients now: ${clientNames().join(', ') || 'none'}.
When the user names a client and asks for a change, call open_client, then follow the xpp-change skill. The X++ tools, such as search, work only after open_client. To move changes between branches, such as development and UAT, follow the merge-branches skill.
For a branch comparison follow d365-setup. Compare local code and schemas without applying changes. A local build does not establish what is deployed.
Use the primary working copy for ordinary changes and check-ins. Copies created by add_branch accept only complete TFVC merges. Verify the destination before preview and before sending.
For a new PC, a new Dynamics version or a new client, follow the d365-setup skill and start from status.
Use check_client_version to compare local packages with Azure DevOps builds for a linked client.
A tool that says "still running" goes on by itself: tell the user and call progress.`,
});
server.setRequestHandler(ListToolsRequestSchema, async () => ({ tools: [...tools.map(definition), ...(open ? xppTools : await toolsBeforeOpening())] }));
server.setRequestHandler(CallToolRequestSchema, async ({ params }, { signal }) => {
    try {
        const own = tools.find((t) => t.name === params.name);
        if (own) {
            const given = Object.fromEntries(Object.entries(params.arguments ?? {}).filter(([, v]) => v !== null && v !== ''));
            const absent = (own.required ?? []).filter((k) => given[k] === undefined);
            if (absent.length) throw new Error(`Missing: ${absent.join(', ')}`);
            const { text: answer, failed } = await own.run(given);
            return { content: [{ type: 'text', text: answer }], ...(failed ? { isError: true } : {}) };
        }
        const name = openClient();
        if (!xppTools.some((t) => t.name === params.name)) throw new Error(`${name} has no tool ${params.name}. axdb_sql needs the local test database.`);
        if (!xpp) throw new Error(`The X++ tools for ${name} are disconnected. If a job is running, call progress. Otherwise call open_client with ${name}.`);
        if (writers.has(params.name)) {
            checkCreation(naming, params.name, params.arguments ?? {});
            markChanged(name);
        }
        const result = await xpp.callTool(params, undefined, { signal, timeout: 600_000 });
        if (params.name === 'find_references' && !result.isError) {
            const current = referenceState(clientDir(name));
            if (current.state !== 'ready') {
                const text = `Warning: ${current.message} The results below may be incomplete or out of date.\n\n`;
                return { ...result, content: [{ type: 'text', text }, ...result.content] };
            }
            return await withClientReferences(result, params.arguments ?? {}, path.join(clientDir(name), 'mcp'));
        }
        return result;
    } catch (e) {
        return { content: [{ type: 'text', text: e.message }], isError: true };
    }
});
await server.connect(new StdioServerTransport());
process.stdin.on('close', async () => { await disconnect(); process.exit(0); });
