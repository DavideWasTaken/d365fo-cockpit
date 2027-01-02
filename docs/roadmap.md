# Roadmap

The goal is a set of scripts that covers the daily work of a Dynamics 365 F&O developer across several clients: get the source, change it with an AI assistant, build it, test it, move it between branches and keep every environment up to date.

## Features

Start with the workflows below or go directly to the [development guide](development.md) for examples. See [measurements and test results](validation.md) for the 1.7.0 release.

| Feature | What it does |
|---|---|
| One plugin for Claude Code | Setup, clients, changes, tests and check-in from a conversation, which stays on one client |
| The same plugin for Codex | Same tools, method and rules, including a selective TFVC merge |
| Client setup | Claude Code or Codex guides you through sign-in, branch selection, packages in dependency order, database, tests and indexing |
| Azure DevOps sign-in | Separate Azure CLI profiles, silent renewal and account checks for REST and TFVC |
| Get latest | One organization, account and workspace per client, with a preview |
| Local X++ build | Custom and third-party packages, with compiler errors and best practices |
| X++ index | Microsoft standard shared per version, plus every model of the client |
| Local database and SysTest | One database per client, on the shared Dynamics programs. No IIS, Docker or sign-in |
| Dynamics in the browser | The client's forms in Chrome, with IIS Express |
| Work items and check-in | Review the files, changeset comment, work item and proposed Discussion entry before approving |
| [Check-in automation](how-it-works.md#check-in-and-discussion) | Track gated validation by shelveset. For direct and gated check-ins, verify the final changeset, link it and post in Discussion |
| [Branch merges](#branch-merges) | Merge selected TFVC changesets and review all files together before check-in |
| Exact "where is it used" | Find references in the code and metadata of indexed packages using Microsoft's compiler. Without the index, Cockpit searches by name. |
| Several clients open in Chrome | One site, sign-in and database per client, at the same time |
| [Dynamics version updates](#dynamics-version-updates) | A client's code on a new Microsoft version, first in a copy, then for good. The old version can be removed from one client or from all |

## Development lifecycle

| I want to | How Cockpit handles it |
|---|---|
| Work on two tasks for one client | [Create a copy per task](development.md). Compare overlaps and bring the reviewed changes back to the primary copy for a fresh build and check-in preview. |
| Continue after restarting | [Resume a saved task](development.md#save-and-resume) and check what changed. Reconcile interrupted jobs before restarting them. |
| Understand a rebuild | Inspect the changed, rebuilt and skipped packages, including transitive ISV dependencies. Each package has a reason and a duration. |
| Keep a regression test | [Approve a synthetic test and its helpers](development.md#approved-regressions) for the current copy. Review them again after changes. |
| Investigate a bug | [Read the work item](development.md#review-the-request), reproduce a failing SysTest and repeat it after a fix. A local probe can report a condition at method entry. |
| Check a merge selection | [Compare proposed changesets](merge-planning.md) with the receiving branch and identify excluded prerequisites before applying anything. |
| Recover a submission | [Check the original submission](development.md#recover-an-interrupted-operation) by its recorded identifiers without sending it again. |
| Find out what reached UAT | [Trace a fix](deployment.md) through TFVC, the build and a Classic release. Confirm the running version independently. |
| Explain a missing button | [Compare security metadata](role-testing.md) with observations from two configured local accounts. |

## How local tests run

Microsoft's own `SyncEngine` and `SysTestConsole` programs run the Dynamics kernel inside their process. No IIS, no Docker and no Microsoft Entra app are involved.

1. The build output of the client is linked into the client's `run\packages` folder, next to the shared programs.
2. The database is updated: only the changed tables, views and entities, when that is enough.
3. Cockpit runs changed SysTest classes and any explicitly approved synthetic regressions. Unchanged client tests stay excluded by default. A failure sends the change back for investigation.

Check batch jobs, reports and integrations in the client's test environment. You can try forms in the browser with Claude Code, Codex or by hand.

## Branch merges

You can [add a second working copy](setup.md#add-a-second-branch), such as `Contoso-UAT`, to investigate a problem before deciding whether to merge. Each branch has its own source, workspace, index, build and local test database. [Compare DEV and UAT](how-it-works.md#compare-dev-and-uat) by repeating the same steps with matching test data.

Start from a work item or a list of changesets. Cockpit reads the candidates from Azure DevOps. Choose the exact changesets to merge. Cockpit warns about earlier changes to the same file and stops if an unselected changeset falls between two selected ones on that file. The assistant checks dependencies and asks you how to resolve conflicts.

Before any local build, the assistant asks once which mode to use for this merge, unless you already chose one. If a conflict required a manual fix or a dependency is uncertain, it recommends Standard.

| Mode | Checks on the receiving copy |
|---|---|
| Quick | Only on explicit request. Skip the local build, database sync, SysTest and UI test and go straight to the preview. |
| Standard | Build locally, check best practices, sync the database and run applicable SysTest classes. Skip the UI test. |
| Full | Run the Standard checks and repeat the UI test locally. |

Every mode requires your approval of the whole merge preview and respects [Azure DevOps validation](setup.md#gated-check-ins). Our [real client merges](how-it-works.md#measured-results) included a local build. We tested Quick offline.

Hotfixes go back the same way, as [Microsoft recommends](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/migration-upgrade/update-guide). Make the fix in the release branch, then integrate it into main.

## Dynamics version updates

A new Microsoft version is tried on a copy of the client, before anyone updates its environments.

1. The user downloads the files of the new version from Lifecycle Services, once for all clients.
2. `try_version` appends the target version to the client's name and creates a copy with the same code, its own local database and no link to Azure DevOps.
3. The copy is built and its database synchronized. That lists what breaks, the best practice warnings that the new version adds, and the client's extensions of standard forms that Microsoft retired: they still compile, but the menu opens another form. An update can stay compatible at runtime and still [stop custom code from compiling](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/migration-upgrade/update-guide).
4. The assistant fixes the client's own code in the copy and tries it in the browser. Third-party packages need the vendor's version.
5. When the client is really updated, `apply` moves it to the new version. The fixes become pending changes, and the check-in stays the user's decision. The local database starts empty again.
6. `remove_version` removes the old version from one client or from all. Microsoft's files go when no client uses them.

Knowing which version each environment runs, making the deployable package and applying it stay in Lifecycle Services and in the client's pipeline.

## What a developer does, and where it goes

| Task | In the cockpit |
|---|---|
| Get latest, pending changes, check-in, work items | Works today |
| Write and review X++ | MCP server with Claude Code or Codex |
| Build and fix compile errors | Works today |
| Best practice checks | With builds |
| Unit tests (SysTest), database sync | Works today |
| Merges and hotfixes | Works today |
| Dynamics version updates | The code is tried and fixed here. Applying the update is an administrator's task |
| Deployable packages | Out of scope: Microsoft [recommends a build environment](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/deployment/create-apply-deployable-package) for production packages, so they come from the client's pipeline |
| Performance traces | Use Microsoft's Trace Parser separately. Local probes record only a predicate |
| Database refresh from production | Out of scope: client data stays in the client's environments |
| Applying updates to production | Out of scope: an administrator's task |

## Known gaps

- **Client isolation.** Hooks catch many edits to protected files and explicit paths into other clients. Shell commands can still modify Microsoft files, read-only packages or another client's files under the same Windows account. Use separate Windows accounts or PCs when isolation is required.
- **Reference searches.** The compiler index excludes some standard packages, including test packages and form adapters. Name searches can miss callers. If `find_references` warns that the index is stale, [refresh it after the build](setup.md#after-a-code-change).
- **X++ validation.** `validate_code` can miss a nonexistent field in a `select` field list or after a call such as `CustTable::find(...)`. [Build the change](how-it-works.md#the-agent-loop) to catch these errors.
- **Label languages.** The standard index includes Microsoft labels in `en-US` and `it` only. Cockpit also discovers label languages in the client's writable packages.
- **Local file storage.** The local site runs without a storage emulator. Verify uploads, exports and Office integration in the client's test environment.
- **Gated check-ins.** TFVC can leave local pending changes after a successful [gated check-in](setup.md#gated-check-ins). Compare them with the final changeset before updating the working copy.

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
| One client per conversation | `open_client` allows switching between branches of the same client | Helps prevent accidental changes to another client's code |
| Test data | Each try creates its own records, and nothing is cleaned | No copies of the database, and no leftovers to depend on |
| Credentials | Encrypted by Windows, one per client | Never shared between clients |
| Check-in | Always confirmed by a person | After reviewing the files, work item, changeset comment and Discussion entry |
