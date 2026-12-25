---
name: d365-setup
description: Set up this Windows PC for Dynamics 365 F&O development without a VM, add a Dynamics version, or add, link and update a client, including its Azure DevOps sign-in. Use it when the user wants to install D365FO Cockpit, prepare the environment, add a client, get the latest source, or when a dynamics-365 tool says something is missing.
---

# Set up the PC and its clients

Do only what is missing. Before each installation say what it is, its source and its license, and wait for a yes. Say it before Windows asks for administrator rights. Never ask for a password or a token in chat. Never work around a license check, a sign-in or a security setting. If a step fails, show the error and its cause.

## 1. The PC

If the `dynamics-365` MCP tools are not available, Node.js is not installed yet. Run `${CLAUDE_PLUGIN_ROOT}/scripts/install-tools.ps1` with `powershell -NoProfile -ExecutionPolicy Bypass -File`: it installs Node.js (MIT) and [d365fo-mcp](https://github.com/dynamics365ninja/d365fo-mcp-server) (MIT) in `C:\D365\tools`, and nothing in Windows. Then ask the user to restart Claude Code, or to reconnect the server with `/mcp`.

Then call `status`, fix one missing item, and call it again.

| Missing | How to fix it |
|---|---|
| Git, Claude Code, Python, .NET SDK, MSBuild | `winget install --exact --id` with `Git.Git`, `Anthropic.ClaudeCode`, `Python.Python.3.13`, `Microsoft.DotNet.SDK.8`, `Microsoft.VisualStudio.2022.BuildTools`. Restart Claude Code afterwards, so it sees them |
| TF.exe | Only for real clients: Visual Studio Team Explorer 2022, `https://aka.ms/vs/17/release/vs_TeamExplorer.exe` |
| SQL Server and ODBC driver, test runner setting | `install_sql`, only after the user has read and accepted the licenses |
| A Dynamics version | The user downloads the files from LCS: `add_client` lists them when the version is missing. Then `add_version` with that folder |
| IIS Express, sign-in settings | See "Dynamics in the browser" below |

To prove a new PC works, add the fictitious client DemoA: `add_client` with packages `DemoBase` and `DemoExt`, copy `${CLAUDE_PLUGIN_ROOT}/examples/DemoA/Metadata` into the client's `src\Metadata`, then `prepare_client`. It is proven when all its tests pass.

## 2. Dynamics in the browser

1. IIS Express 10, from the [Microsoft Download Center](https://www.microsoft.com/en-us/download/details.aspx?id=48264).
2. An app registration in the [Microsoft Entra admin center](https://entra.microsoft.com), in the user's own company and never in a client's: any name, accounts of this organization only, no secret. The user signs in and accepts the terms.
3. One redirect address of type *Web* for each client: `https://localhost:<port>/`, where the port is 41300 plus the `mcpPort` of `client.json`. Without it, that client's sign-in fails.
4. `set_browser_sign_in` with the two ids and the user name.

The first `dynamics` call asks for administrator rights twice: for a local certificate and for the performance counters. Warn the user.

## 3. A new client

Ask in one message for what is missing: the name, the exact Dynamics version, the Azure DevOps organization, and whether the client allows its source on this PC and its use with an AI assistant. Without that permission, stop.

1. `add_client`. If the version is missing it lists the files to download.
2. `sign_in_azure_devops`. Tell the user first: Microsoft's sign-in window opens, and they use the account this client gave them. Never ask for a token.
3. If the user does not know the branch, find it with `browse_azure_devops`: it is the folder that contains `Metadata`. If there are several, ask which one is for development, and whether the user also does the merges into the next one, such as UAT. Development alone is the normal case.
4. `get_latest` with the branch and `preview`. Tell the user that it creates a private workspace named `cockpit-<client>` on the server, which the administrators can see. Then `get_latest` without preview.
5. `set_packages` without packages lists what is there, in order. Propose which ones are third-party from publisher and layer, and let the user confirm. Then call it again with the choice.
6. Read the test classes of the writable packages (`extends SysTestCase`). The local database is empty: a test that needs the client's company or records, or that calls an external system such as storage, mail or a web service, must not run here. List these classes in `skipTests` of the client's `client.json` and tell the user which ones and why.
7. `prepare_client`, 10 to 20 minutes the first time.
8. Only if the user does the merges: `add_branch` for the other branch, then `get_latest` and `prepare_client` on the new name. It can also be added later. It takes its own folder and local database.
9. `open_client`, when the user wants to start.

## 4. Update a client

`get_latest` with `preview`, show it, then without it, then `prepare_client`. If conflicts are reported, show them and stop: the user resolves them.
