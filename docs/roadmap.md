# Roadmap

The goal is a set of scripts that covers the daily work of a Dynamics 365 F&O developer across several clients: get the source, change it with an AI assistant, build it, test it, move it between branches and keep every environment up to date.

## Features

All of these work today. "Real client" means the source and the Azure DevOps organization of an authorized client. The others were tried with fictitious clients, on a real Azure DevOps Server with TFVC.

| Feature | What it does | Tried on |
|---|---|---|
| One plugin for Claude Code | Setup, clients, changes, tests and check-in from a conversation, which stays on one client | Real client |
| Client setup | Client, sign-in, branch, packages in dependency order, database, tests and index, guided by Claude | Real client |
| Azure DevOps sign-in | Microsoft's own window, once per client. No password or token to handle | Real client |
| Get latest | One organization, account and workspace per client, with a preview | Real client |
| Local X++ build | Custom and third-party packages, with compiler errors and best practices | Real client |
| X++ index | Microsoft standard shared per version, plus every model of the client | Real client |
| Local database and SysTest | One database per client, on the shared Dynamics programs. No IIS, Docker or sign-in | Real client |
| Dynamics in the browser | The client's forms in Chrome, with IIS Express | Real client |
| Work items and check-in | Only the chosen files, associate or resolve, and always after a person's yes | Fictitious clients |
| Branch merges | Changesets or a work item from one branch to another, built and tested before the check-in | Fictitious clients |

## Next

| Feature | Status |
|---|---|
| Dynamics version updates | In progress: check a client's code against a new Microsoft version before the update, and track the version of every environment. See [the design](#design-dynamics-version-updates) |
| Branches with a build on check-in | To do: follow the build, and wait for a gated one |
| Exact "where is it used" | To do: the local compiler can build the cross-reference data, tried on one package |

## How local tests run

Microsoft's own `SyncEngine` and `SysTestConsole` programs run the Dynamics kernel inside their process. No IIS, no Docker and no Microsoft Entra app are involved.

1. The build output of the client is linked into the client's `run\packages` folder, next to the shared programs.
2. The database is updated: only the changed tables, views and entities, when that is enough.
3. The SysTest classes that the change adds or edits run against that database. The ones already in the client's Azure DevOps are not run: they expect its data, and may call its external systems. A failure sends the change back to the code.

What this does not cover: batch jobs, reports and integrations. Forms are tried in Chrome, by Claude or by hand.

## Branch merges

A client works with its development branch alone. Who also does the merges adds the other branch as a second working copy, such as `Contoso-UAT`, with its own source, workspace and local database.

- The rules belong to the client: the branches and what is not merged yet are read from the server.
- The user picks changesets or a work item. The merge happens on this PC, is built and tested there, and is sent with the usual check-in.
- It warns when an older change of the same file stays behind, and stops when one sits between the chosen ones.
- Conflicts are never settled silently: Claude shows both sides and proposes, the user decides.
- Hotfixes go back the same way, as [Microsoft recommends](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/migration-upgrade/update-guide): made in the release branch, then integrated into main.

## Design: Dynamics version updates

Each client lists its environments (dev, test, UAT, production) with their version.

- Show which environments are behind, and which version each branch targets.
- Before an update, build all custom code against the new version and list what breaks. An update can stay compatible at runtime and still [stop custom code from compiling](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/migration-upgrade/update-guide).
- Prepare one deployable package with every custom package.
- Track the path of a release: sandbox first, sign-off, then production.
- Applying packages stays with the environment administrator, in Lifecycle Services.

## What a developer does, and where it goes

| Task | In the cockpit |
|---|---|
| Get latest, pending changes, check-in, work items | Works today |
| Write and review X++ | MCP server with Claude |
| Build and fix compile errors | Works today |
| Best practice checks | With builds |
| Unit tests (SysTest), database sync | Works today |
| Merges and hotfixes | Works today |
| Dynamics version updates, ISV updates | In progress |
| Deployable packages | With version updates. Microsoft [recommends a build environment](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/deployment/create-apply-deployable-package) for production packages, so the cockpit should start the client's pipeline |
| Performance traces | Later |
| Database refresh from production | Out of scope: client data stays in the client's environments |
| Applying updates to production | Out of scope: an administrator's task |

## Known gaps

- Edits to read-only packages and to other clients are refused by the MCP server and by the hooks. A shell command could still change them, so review the pending changes before a check-in.
- "Where is it used" searches the X++ index by name. A development VM also has Microsoft's cross-reference database, which is exact and covers relations, entity mappings and form fields. The local compiler can build one: not done yet.
- Labels are indexed in en-US and it only.
- Reading from dev.azure.com was tried with a real organization. Check-ins and merges were tried only on a real Azure DevOps Server with TFVC.
- New Azure DevOps organizations have the creation of TFVC repositories turned off: Organization settings, Repositories. Existing repositories are not affected.
- Asking a person before a check-in depends on Claude Code's hooks. Tried without a person present: the check-in was stopped in the default mode and in the one that skips permissions.
- Only one client at a time can be open in the browser. Both would use `localhost`, so their sign-in cookies may collide.
- In the browser, saving a customer shows a standard message about the `DunsNumberRecId` field. The cause was not investigated, and it did not stop the custom rule from running.
- File storage is not simulated, so uploads, exports and Office documents may fail in the browser.
- Two Dynamics versions side by side were not tried.
- The MCP reference check accepted an invented field name in one test. The build remains the real proof.

## Design decisions

| Topic | Choice | Why |
|---|---|---|
| Interface | One MCP server over plain scripts, which also work by hand. No app | An app would only add buttons over the same scripts |
| Microsoft files | One copy per exact version, shared and never edited | Clients on the same version need the same files. Clients on different versions must not share them |
| AI assistant | Connected through MCP, not embedded | Claude Code and Claude Desktop already provide the chat |
| Test environment | Dynamics programs run directly on Windows, one database per client | A container would need the same settings, certificate and sign-in, plus Windows containers |
| Web site | IIS Express, one address per client, own database login | No server to install, and running the tests does not disconnect it |
| Sign-in | One Entra application in the developer's own company | Dynamics accepts only Entra sign-in. Nothing is created in a client's directory |
| Test database | A copy of Microsoft's empty database for that version | A database created from nothing has no license, so most of Dynamics stays switched off and tests cannot start |
| X++ tools | Upstream npm package, pinned version, passed through by the cockpit server | Updates keep coming, with no fork to maintain |
| One client per conversation | Fixed at `open_client` | What Claude read about one client cannot end in the code of another |
| Test data | Each try creates its own records, and nothing is cleaned | No copies of the database, and no leftovers to depend on |
| Credentials | Encrypted by Windows, one per client | Never shared between clients |
| Check-in | Always confirmed by a person | After reviewing files and comment |
