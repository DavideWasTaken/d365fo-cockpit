# Roadmap

The goal is one local web app that covers the daily work of a Dynamics 365 F&O developer across several clients: get the source, change it with an AI assistant, build it, test it, move it between branches and keep every environment up to date.

## Phases

| Phase | Result | Status |
|---|---|---|
| 0. Foundation | Scripts and fictitious clients | Done |
| 1. MCP | One MCP server per client, each limited to its own customizations plus the standard | Done |
| 2. Get latest | One Azure DevOps organization, account and workspace per client | In progress: tried on a simulated server, still to try on real test projects |
| 3. Local runtime | A Dynamics environment with a fictitious client, opened in Chrome | Next |
| 4. Branch merges | Move changes between the branches of a client | In progress: design |
| 5. Environment updates | Check custom code against a new Microsoft version and track every environment | In progress: design |
| 6. App | All of the above from the browser, without scripts | Planned |
| 7. First real client | An authorized client | Only after written permission |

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
| Get latest, pending changes, check-in, work items | Get latest is written. The rest comes with branch merges |
| Write and review X++ | MCP server with Claude |
| Build and fix compile errors | Works today |
| Best practice checks | With builds |
| Unit tests (SysTest), database sync | Needs the local runtime |
| Merges and hotfixes | In progress |
| Service updates, ISV updates | In progress |
| Deployable packages | With environment updates. Microsoft [recommends a build environment](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/deployment/create-apply-deployable-package) for production packages, so the cockpit should start the client's pipeline |
| Performance traces, debugging | Later, needs the local runtime |
| Database refresh from production | Out of scope: client data stays in the client's environments |
| Applying updates to production | Out of scope: an administrator's task |

## Known gaps

- When the MCP server writes a change, it leaves backup files, an `XppMetadata` folder and empty folders in the source. Check-in has to filter them out.
- Every package in `client.json` can be written to. ISV packages need a read-only mark.
- The MCP reference check accepted an invented field name in one test. The build remains the real proof.

## Design decisions

| Topic | Choice | Why |
|---|---|---|
| App | Local Windows service opened in Chrome | It has to start `TF.exe`, the X++ compiler and Docker, which live on Windows |
| Electron | Not now | It would only add the window, and can wrap the same app later |
| AI assistant | Connected through MCP, not embedded | Claude Code and Claude Desktop already provide the chat |
| Docker | Only to run Dynamics | One container and one database per client |
| MCP server | Upstream npm package, pinned version | Updates keep coming, with no fork to maintain |
| Credentials | Encrypted by Windows, one per client | Never shared between clients |
| Check-in | Always confirmed by a person | After reviewing files and comment |

## Open question: the local runtime

The Docker project expects the Microsoft files of a Unified Developer Experience (UDE) environment. The plan is to rebuild that folder from the LCS application package instead. This is not proven yet, so it comes before the app.

It also needs SQL Server Developer, an empty database from LCS, Azure CLI, Docker with Windows containers and a Microsoft Entra app registration for sign-in. Expect about 60 GB of free SSD space.
