# Roadmap

The goal is a set of scripts that covers the daily work of a Dynamics 365 F&O developer across several clients: get the source, change it with an AI assistant, build it, test it, move it between branches and keep every environment up to date.

## Phases

| Phase | Result | Status |
|---|---|---|
| 0. Foundation | Scripts and fictitious clients | Done |
| 1. MCP | One MCP server per client, each limited to its own customizations plus the standard | Done |
| 2. Get latest | One Azure DevOps organization, account and workspace per client | In progress: tried on a simulated server, still to try on real test projects |
| 3. Local tests | Database and SysTest for each client, on the shared Dynamics programs, with no web site or sign-in | Done with a fictitious client |
| 3b. Dynamics in the browser | Open a client's forms in Chrome, with IIS Express and no Docker | Done with one fictitious client |
| 4. Branch merges | Move changes between the branches of a client | In progress: design |
| 5. Environment updates | Check custom code against a new Microsoft version and track every environment | In progress: design |
| 6. First real client | An authorized client | Only after written permission |

## How local tests run

Microsoft's own `SyncEngine` and `SysTestConsole` programs run the Dynamics kernel inside their process. No IIS, no Docker and no Microsoft Entra app are involved.

1. The build output of the client is linked into the client's `run\packages` folder, next to the shared programs.
2. The database is updated: only the changed tables, views and entities, when that is enough.
3. The SysTest classes of the client's own packages run against that database. A failure sends the change back to the code.

What this does not cover: batch jobs, reports and integrations. Forms can be checked by hand in the browser.

## In progress: branch merges

Each client lists its branches and their order, for example Dev, Main and Release.

- Show the changesets not merged yet between two branches, with author, comment and work item.
- Preview a merge and its conflicts before anything changes locally.
- Build the target branch after the merge, before the check-in.
- Check in only after a person has reviewed files and comment.
- Follow [Microsoft's guidance](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/migration-upgrade/update-guide): hotfixes are made in the release branch and then integrated back into main. Flag hotfixes that never came back.

## In progress: environment updates

Each client lists its environments (dev, test, UAT, production) with their version.

- Show which environments are behind, and which version each branch targets.
- Before an update, build all custom code against the new version and list what breaks. An update can stay compatible at runtime and still [stop custom code from compiling](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/migration-upgrade/update-guide).
- Prepare one deployable package with every custom package.
- Track the path of a release: sandbox first, sign-off, then production.
- Applying packages stays with the environment administrator, in Lifecycle Services.

## What a developer does, and where it goes

| Task | In the cockpit |
|---|---|
| Get latest, pending changes, check-in, work items | Written, and tried on a simulated server only |
| Write and review X++ | MCP server with Claude |
| Build and fix compile errors | Works today |
| Best practice checks | With builds |
| Unit tests (SysTest), database sync | Works today with a fictitious client |
| Merges and hotfixes | In progress |
| Service updates, ISV updates | In progress |
| Deployable packages | With environment updates. Microsoft [recommends a build environment](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/deployment/create-apply-deployable-package) for production packages, so the cockpit should start the client's pipeline |
| Performance traces, debugging | Later |
| Database refresh from production | Out of scope: client data stays in the client's environments |
| Applying updates to production | Out of scope: an administrator's task |

## Known gaps

- Read-only packages are refused by the MCP server and by Claude Code's edit tools. A shell command could still change them, so review the pending changes before a check-in.
- Never tried on a real Azure DevOps server: get latest, the work item list and the check-in.
- `open-client.ps1` was not tried from a full conversation yet. Opening Claude Code in the client's folder works.
- Two clients open in the browser at the same time were not tried. Both use `localhost`, so their sign-in cookies may collide in one browser profile.
- In the browser, saving a customer shows a standard message about the `DunsNumberRecId` field. The cause was not investigated, and it did not stop the custom rule from running.
- File storage is not simulated, so uploads, exports and Office documents may fail in the browser.
- Two Dynamics versions side by side were not tried.
- The MCP reference check accepted an invented field name in one test. The build remains the real proof.

## Design decisions

| Topic | Choice | Why |
|---|---|---|
| Interface | Scripts, run by hand or by Claude Code. No app | An app would only add buttons over the same scripts |
| Microsoft files | One copy per exact version, shared and never edited | Clients on the same version need the same files. Clients on different versions must not share them |
| AI assistant | Connected through MCP, not embedded | Claude Code and Claude Desktop already provide the chat |
| Test environment | Dynamics programs run directly on Windows, one database per client | A container would need the same settings, certificate and sign-in, plus Windows containers |
| Web site | IIS Express, one address per client, own database login | No server to install, and running the tests does not disconnect it |
| Sign-in | One Entra application in the developer's own company | Dynamics accepts only Entra sign-in. Nothing is created in a client's directory |
| Test database | A copy of Microsoft's empty database for that version | A database created from nothing has no license, so most of Dynamics stays switched off and tests cannot start |
| MCP server | Upstream npm package, pinned version | Updates keep coming, with no fork to maintain |
| Credentials | Encrypted by Windows, one per client | Never shared between clients |
| Check-in | Always confirmed by a person | After reviewing files and comment |
