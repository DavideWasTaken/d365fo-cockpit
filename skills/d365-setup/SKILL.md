---
name: d365-setup
description: Set up this Windows PC for Dynamics 365 F&O development without a VM, add a Dynamics version, or add, link and update a client, including its Azure DevOps sign-in. Use it to install D365FO Cockpit, prepare a working copy, compare local branches of one client, get the latest source, or when a dynamics-365 tool says something is missing.
---

# Set up the PC and its clients

Do only what is missing. Before each installation say what it is, its source and its license, and wait for a yes. Say it before Windows asks for administrator rights. Never ask for a password or a token in chat. Never work around a license check, a sign-in or a security setting. If a step fails, show the error and its cause.

## 1. The PC

The files of this plugin are in `${CLAUDE_PLUGIN_ROOT}`. If that is not a folder here, it is the folder two levels above this one.

If the `dynamics-365` MCP tools are not available, Node.js is not installed yet. Run `${CLAUDE_PLUGIN_ROOT}/scripts/install-tools.ps1` with `powershell -NoProfile -ExecutionPolicy Bypass -File`: it installs Node.js (MIT) and [d365fo-mcp](https://github.com/dynamics365ninja/d365fo-mcp-server) (MIT) in `C:\D365\tools`, and nothing in Windows. Then ask the user to restart Claude Code or Codex.

In Codex the checks around edits start only after the user approves them: ask the user to type `/hooks` once, and again after an update of the plugin.
For task removal, open the parent first. In Codex show the exact removal scope and the displayed `APPROVE` phrase. Wait for that reply in the same conversation before repeating the request. Never invent or relay approval on the user's behalf.

On upgrade, keep the old runtime and database readiness files intact. Verify outstanding submissions with `resume_check_in` before rebuilding. Use `prepare_client` for fresh build receipts and legacy database ownership checks. If the owner is unclear, stop that migration. Never copy a database identity file or remove readiness markers to work around an ownership failure.

Then call `status`, fix one missing item, and call it again.

`status` also checks each linked client's TFVC read access without prompting. Use `localOnly: true` if the user wants no network access. A `CHECK` result leaves local work available. Report the affected client and reason. A network failure does not show that the user signed out. For authentication failures, use `sign_in_azure_devops` only for the affected client when the user is ready for Microsoft's window. Then verify access with `status`.

| Missing | How to fix it |
|---|---|
| Git, Python, MSBuild | `winget install --exact --id` with `Git.Git`, `Python.Python.3.13`, `Microsoft.VisualStudio.2022.BuildTools`. Restart Claude Code or Codex afterwards, so it sees them |
| .NET SDK | Adding a version needs SDK 8 or later to build its bridge. Existing bridges work without it. Cockpit checks `PATH` first, then `DOTNET_ROOT`. For a portable SDK, point `DOTNET_ROOT` at the directory containing `dotnet.exe`. To install the SDK, use `winget install --exact --id Microsoft.DotNet.SDK.8` |
| TF.exe | Only for real clients: Visual Studio Team Explorer 2022, `https://aka.ms/vs/17/release/vs_TeamExplorer.exe` |
| Azure CLI | For Azure DevOps Services use `winget install --exact --id Microsoft.AzureCLI` or the portable Windows ZIP described in `docs/setup.md` |
| SQL Server and ODBC driver, test runner setting | `install_sql`, only after the user has read and accepted the licenses |
| A Dynamics version | The user downloads the files from LCS: `add_client` lists them when the version is missing. Then `add_version` with that folder |
| Exact references | `prepare_references`, once per version. It takes one to two hours in the background and 12 GB of free memory. If the client is about to move to another version, do it for that one. Work can start without it, but "where is it used" is then a search by name |
| IIS Express, sign-in settings | See "Dynamics in the browser" below |

To prove a new PC works, use `add_client` for the fictitious DemoA with packages `DemoBase` and `DemoExt`. Copy `${CLAUDE_PLUGIN_ROOT}/examples/DemoA/Metadata` into its `src\Metadata` and run `prepare_client`. This standalone copy has no changed-file baseline. Review the supplied fixture and run `build_and_test` with `tests: ["DemoRiskServiceTest"]`. Check that all four methods pass. For repeated runs, seek approval through `regression_tests`.

## 2. Dynamics in the browser

1. IIS Express 10, from the [Microsoft Download Center](https://www.microsoft.com/en-us/download/details.aspx?id=48264).
2. An app registration in the [Microsoft Entra admin center](https://entra.microsoft.com), in the user's own company and never in a client's: any name, accounts of this organization only, no secret. The user signs in and accepts the terms.
3. One redirect address of type *Web* for each working copy, including each branch, at `https://localhost:<port>/`, where the port is 41300 plus the `mcpPort` of `client.json`. Without it, that copy's sign-in fails.
4. `set_browser_sign_in` with the two ids and the user name.

The first `dynamics` call asks for administrator rights twice: for a local certificate and for the performance counters. Warn the user.

## 3. A new client

Ask in one message for what is missing: the name, the exact Dynamics version, the Azure DevOps organization, and whether the client allows its source on this PC and its use with an AI assistant. Without that permission, stop.

1. `add_client`. If the version is missing it lists the files to download.
2. `sign_in_azure_devops` saves a Microsoft sign-in for this client and its branches. Existing clients also need to sign in once after upgrading. Tell the user to choose this client's account in the browser if prompted. Normal operations try silent renewal. Only use `switchAccount: true` when the user explicitly requests a change of account. Never request credentials or read the Azure CLI cache.
3. If the user does not know the branch, find the folder that contains `Metadata` with `browse_azure_devops`. If several match, confirm which one is for development. Keep development as the default.
4. Tell the user that the first preview creates a private workspace named `cockpit-<client>` on the server, which the administrators can see. Call `get_latest` with the branch and `preview`. For a version check, call `check_client_version` once the branch is linked. Then call `get_latest` without preview.
5. `set_packages` without packages lists what is there, in order. Propose which ones are third-party from publisher and layer, and let the user confirm. Then call it again with the choice.
6. `prepare_client`. Call `progress` during long runs. Report the phase, current package and count when available. It follows `ModuleReferences` automatically, including references between binary-only packages. Keep binary-only packages out of `set_packages`. If it reports missing runtime packages, check the source download and package selection. Check the index report for any unresolved models.
7. Add another branch only when the user requests it for diagnosis or merges. Follow the working copy steps below.
8. `open_client`, when the user wants to start. It inspects the active writable model and reports naming conventions. Leave undecided rules for the first creation that needs them.

### Compare local branches of one client

Reuse existing copies. If the user asks to bring another branch to this PC, confirm the path with `browse_azure_devops` and use `add_branch` on the development client. Explain that the first preview registers a private TFVC workspace. On the new name, run `get_latest` with `preview`, show it, check `check_client_version`, then run `get_latest` and `prepare_client`. Preparation leaves the original working copy active.

For diagnosis alone, leave source and data unchanged. Remember the starting branch and report any unbuilt edits before switching. Use `open_client` on each copy and verify the returned branch. Compare the same objects and callers with `get_object_info` and `find_references`. For schema differences, call `axdb_sql` with `contract`, then `status` to confirm the local database, then `schema`. If requested, list candidate changesets using `merge` with `list` on the receiving branch. Restore the starting branch when done.

Distinguish local evidence from what is deployed. If asked to reproduce the issue, match the version, settings, role and synthetic data on both copies. Databases start empty. A clean TFVC branch can finish preparation with no tests run.

## Independent work items

Use `task_workspace` on a parent copy with an explicit work item number. Explain that create snapshots the current source, including pending files. Inspect these before starting unrelated tasks. Each task has a new database, port and index after `prepare_client`. Verify the task with `open_client`. Keep agents in separate conversations. The workspace manager does not launch agents. Review approved regressions separately per copy.

Use `task_session` to save requirements and remaining work without credentials or customer data. After interruption inspect status, processes, source and pending changes before acknowledging. Never repeat an uncertain submission. Reopen the parent before suspending or completing a task. Compare overlaps before transferring edits. Removal needs explicit confirmation, including specific consent to discard changes.

## 4. Update a client

For version questions use `check_client_version`. Report the configured branch, successful build date and package differences. Keep evidence for other branches separate. If the build is old or the evidence incomplete, say so. A build does not establish what is deployed. Only switch versions at the user's request.

For a work item on a target environment, use `trace_deployment`. Show the evidence for each link and the observation date. Keep UNKNOWN if a deployment, file match or actual version cannot be established. Never create an observation from a pipeline number.

`get_latest` with `preview`, show it, then without it, then `prepare_client`. If conflicts are reported, show them and stop: the user resolves them.

## 5. A new Dynamics version

Before a client is updated, try its code on the new version. Ask which version production will run: it is in Lifecycle Services, and only the user looks there.

1. `add_version`, if that version is not on this PC, and `prepare_references` for it.
2. `try_version` with `try`. It makes a copy of the client on this PC and prepares it. Report what breaks: compiler errors, new best practice warnings, database errors. Report also what disappears without an error: compare the "marked as obsolete" warnings of `Dynamics.AX.<package>.xppc.log` in the two `build\projects` folders. When Microsoft retires a form, its menu items open the new one, without the client's extensions. The user decides whether to fix it now.
3. `open_client` on the copy, and fix it with the `xpp-change` skill. Prefer code that builds on both versions. A third-party package that fails needs the vendor's version: tell the user which one.
4. Open the original copy before `try_version` with `apply`. Verify that the client was upgraded. Applying removes the verified local test database immediately. Confirm that any needed data was backed up and get approval for that reset before proceeding. In Codex show the exact approval phrase and wait for it. Then `prepare_client` and review any pending fixes as usual.
5. To delete the trial and its test database, open the original copy and request separate approval for `try_version` with `remove`. In Codex show the new approval phrase. A Cockpit plugin update by itself never requires applying or removing a Dynamics trial.
6. Offer `remove_version` for the old version: from one client, from all of them, or only Microsoft's files when no client uses it. Ask first.

For several clients, do them one at a time: each one can break in its own way.
