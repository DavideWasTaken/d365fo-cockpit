# Roadmap

The goal is a set of scripts that covers the daily work of a Dynamics 365 F&O developer across several clients: get the source, change it with an AI assistant, build it, test it, move it between branches and keep every environment up to date.

## Features

"Real client" means the source and Azure DevOps organization of an authorized client. The table distinguishes those runs from tests with fictitious clients and offline simulations.

| Feature | What it does | Tried on |
|---|---|---|
| One plugin for Claude Code | Setup, clients, changes, tests and check-in from a conversation, which stays on one client | Real client |
| The same plugin for Codex | Same tools, method and rules, including a selective TFVC merge | Real client |
| Client setup | Client, sign-in, branch, packages in dependency order, database, tests and index, guided by Claude | Real client |
| Azure DevOps sign-in | Separate Azure CLI profiles, silent renewal and account checks for REST and TFVC | Simulated accounts and local TFVC transport tests |
| Get latest | One organization, account and workspace per client, with a preview | Real client |
| Local X++ build | Custom and third-party packages, with compiler errors and best practices | Real client |
| X++ index | Microsoft standard shared per version, plus every model of the client | Real client |
| Local database and SysTest | One database per client, on the shared Dynamics programs. No IIS, Docker or sign-in | Real client |
| Dynamics in the browser | The client's forms in Chrome, with IIS Express | Real client |
| Work items and check-in | Review the files, changeset comment, work item and proposed Discussion entry before approving | Real client |
| [Check-in automation](how-it-works.md#check-in-and-discussion) | Track gated validation by shelveset. For direct and gated check-ins, verify the final changeset, link it and post in Discussion | Offline tests with simulated Azure DevOps responses |
| [Branch merges](#branch-merges) | Merge selected TFVC changesets, build locally and choose whether to repeat the UI test | Real client |
| Exact "where is it used" | Every use of an object in code and metadata, from Microsoft's own compiler. Optional: without it the search is by name | Real client |
| Several clients open in Chrome | One site, sign-in and database per client, at the same time | Real client |
| [Dynamics version updates](#dynamics-version-updates) | A client's code on a new Microsoft version, first in a copy, then for good. The old version can be removed from one client or from all | Real client |

## Next

| Feature | Status |
|---|---|
| Verify automated updates on a real project | Confirm the changeset link, Discussion entry and work item state after an authorized gated check-in. |

## How local tests run

Microsoft's own `SyncEngine` and `SysTestConsole` programs run the Dynamics kernel inside their process. No IIS, no Docker and no Microsoft Entra app are involved.

1. The build output of the client is linked into the client's `run\packages` folder, next to the shared programs.
2. The database is updated: only the changed tables, views and entities, when that is enough.
3. The SysTest classes that the change adds or edits run against that database. The ones already in the client's Azure DevOps are not run: they expect its data, and may call its external systems. A failure sends the change back to the code.

What this does not cover: batch jobs, reports and integrations. Forms are tried in Chrome, by Claude or by hand.

## Branch merges

You can [add a second working copy](setup.md#add-a-second-branch), such as `Contoso-UAT`, to investigate a problem before deciding whether to merge. Each branch has its own source, workspace, index, build and local test database. [Compare DEV and UAT](how-it-works.md#compare-dev-and-uat) by repeating the same steps with matching test data.

- The rules belong to the client: the branches and what is not merged yet are read from the server.
- Start from a work item or a list of changesets. Choose the exact changesets to merge. Cockpit builds the receiving copy and runs the applicable automated checks.
- After those checks pass, choose whether to repeat the UI test locally or go straight to the preview. Both paths require approval of the preview before check-in.
- It warns when an older change of the same file stays behind, and stops when one sits between the chosen ones.
- Conflicts are never settled silently: Claude shows both sides and proposes, the user decides.
- Hotfixes go back the same way, as [Microsoft recommends](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/migration-upgrade/update-guide): made in the release branch, then integrated into main.

## Dynamics version updates

A new Microsoft version is tried on a copy of the client, before anyone updates its environments.

1. The user downloads the files of the new version from Lifecycle Services, once for all clients.
2. `try_version` appends the target version to the client's name and creates a copy with the same code, its own local database and no link to Azure DevOps.
3. The copy is built and its database synchronized. That lists what breaks, the best practice warnings that the new version adds, and the client's extensions of standard forms that Microsoft retired: they still compile, but the menu opens another form. An update can stay compatible at runtime and still [stop custom code from compiling](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/migration-upgrade/update-guide).
4. Claude fixes the client's own code in the copy and tries it in Chrome. Third-party packages need the vendor's version.
5. When the client is really updated, `apply` moves it to the new version. The fixes become pending changes, and the check-in stays the user's decision. The local database starts empty again.
6. `remove_version` removes the old version from one client or from all. Microsoft's files go when no client uses them.

Knowing which version each environment runs, making the deployable package and applying it stay in Lifecycle Services and in the client's pipeline.

## What a developer does, and where it goes

| Task | In the cockpit |
|---|---|
| Get latest, pending changes, check-in, work items | Works today |
| Write and review X++ | MCP server with Claude |
| Build and fix compile errors | Works today |
| Best practice checks | With builds |
| Unit tests (SysTest), database sync | Works today |
| Merges and hotfixes | Works today |
| Dynamics version updates | The code is tried and fixed here. Applying the update is an administrator's task |
| Deployable packages | Out of scope: Microsoft [recommends a build environment](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/deployment/create-apply-deployable-package) for production packages, so they come from the client's pipeline |
| Performance traces | Later |
| Database refresh from production | Out of scope: client data stays in the client's environments |
| Applying updates to production | Out of scope: an administrator's task |

## Known gaps

- Keeping clients apart is a guard against mistakes, not a security boundary. The MCP server works on one client, and the hooks refuse edits, reads, searches and commands that name another client's folder. Everything still runs as the same Windows user, so a command that hides the path can get through. If a contract asks for real isolation, use a separate Windows account or PC for that client.
- The hooks do not check shell commands that change read-only packages or Microsoft files. Review the pending changes before a check-in.
- Exact "where is it used" searches require `prepare_references` once per Dynamics version and an up-to-date client index. Before then, searching by name can miss uses. Microsoft's test packages are left out. After a build, follow the warning in `find_references` and call [`refresh_references`](setup.md#after-a-code-change) when needed.
- Microsoft's labels are indexed in en-US and it only, plus the languages of the client's own label files.
- A real gated TFVC merge passed validation and produced a UAT changeset. We added the work item link and Discussion entry manually. The automation added afterward has been tested offline. Local pending changes can remain after a [gated check-in](setup.md#gated-check-ins).
- New Azure DevOps organizations have the creation of TFVC repositories turned off: Organization settings, Repositories. Existing repositories are not affected.
- In Claude Code, hooks ask for approval before check-in. Without a person present, they stopped the check-in in both default mode and the mode that skips permissions.
- In Codex, review the plugin hooks with `/hooks` or in Settings > Hooks. If the hooks change, review them again. Open the receiving copy after approval. Codex requires a user message after the preview in that conversation. Both refusal and submission were verified with a real client.
- In the browser, saving a customer shows a standard message about the `DunsNumberRecId` field. The cause was not investigated, and it did not stop the custom rule from running.
- File storage is not simulated, so uploads, exports and Office documents may fail in the browser.
- Clients on two Dynamics versions share the PC. Their sites were not opened at the same moment.
- Microsoft sometimes publishes the empty database after the release. In our tests, the latest available earlier database worked after synchronization.
- The MCP reference check accepted an invented field name in one test. The build remains the real proof.

## Design decisions

| Topic | Choice | Why |
|---|---|---|
| Interface | One MCP server over plain scripts, which also work by hand. No app | An app would only add buttons over the same scripts |
| Microsoft files | One copy per exact version, shared and never edited | Clients on the same version need the same files. Clients on different versions must not share them |
| AI assistant | Connected through MCP, not embedded | Claude Code and Codex already provide the chat |
| Test environment | Dynamics programs run directly on Windows, one database per client | A container would need the same settings, certificate and sign-in, plus Windows containers |
| Web site | IIS Express, one address per client, own database login | No server to install, and running the tests does not disconnect it |
| Sign-in | One Entra application in the developer's own company | Dynamics accepts only Entra sign-in. Nothing is created in a client's directory |
| Test database | A copy of Microsoft's empty database for that version | A database created from nothing has no license, so most of Dynamics stays switched off and tests cannot start |
| X++ tools | Upstream npm package, pinned version, passed through by the cockpit server | Updates keep coming, with no fork to maintain |
| One client per conversation | Fixed at `open_client` | What Claude read about one client cannot end in the code of another |
| Test data | Each try creates its own records, and nothing is cleaned | No copies of the database, and no leftovers to depend on |
| Credentials | Encrypted by Windows, one per client | Never shared between clients |
| Check-in | Always confirmed by a person | After reviewing the files, work item, changeset comment and Discussion entry |
