# D365FO Cockpit

**Work on several Dynamics 365 Finance & Operations clients from one Windows PC, with no development VM.**

The Microsoft side of Dynamics is stored once per version and shared. On top of it, each client gets its own X++ source, its own local build and its own test environment. One plugin for [Claude Code](https://claude.com/claude-code) connects them: name a client and say what you need, from any folder, and Claude changes, builds and tests *that* client's code.

> [!NOTE]
> Early stage. Build, MCP, local database, X++ tests, Dynamics in the browser and Azure DevOps (TFVC) work on 10.0.45 and 10.0.50. The [roadmap](docs/roadmap.md) lists every feature, where it was tried and what comes next.

## What you get

- **No development VM.** Nothing to start, stop, patch or wait for, and no Azure bill for it. A cloud-hosted development VM is [paid by whoever owns the Azure subscription](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/deployment/cloud-deployment-overview), and its disks [cost money even while it is off](https://learn.microsoft.com/en-us/azure/virtual-machines/states-billing).
- **Changes tried on your PC.** Build, tests and Dynamics itself run locally, with no deployment to a cloud environment in between.
- **One more client costs little.** Microsoft's files are stored once per version. Each client adds about 4.5 GB, plus its own code.
- **Each client stays apart.** Source, build, database, web address and AI assistant are separate, even when two clients have a package with the same name. A conversation works on one client, and what names the folder of another is refused. This prevents mistakes, it is [not a security boundary](docs/roadmap.md#known-gaps).
- **The AI reads the real code.** It looks up fields and methods in the standard and in that client's customizations, instead of guessing.
- **The AI checks its own work.** It changes, builds, tests and corrects itself, then reports. See [the agent loop](#the-agent-loop).
- **You decide what is checked in**, after seeing the files, the work item and the comment. When the tests fail, nothing is sent unless you ask for it.
- **Updates hold fewer surprises.** Try a new Microsoft version on a copy of the client, and fix the code before the update.

**Limits today:** tried on 10.0.45 only, with fictitious clients and one real one, never on a freshly installed PC. Source control is Azure DevOps with TFVC, not Git. The local database starts empty. Test and production environments, and Dynamics licenses, are still needed as before.

## Install it

In a terminal, on the PC you want to use:

```powershell
claude plugin install d365fo-cockpit --marketplace DavideWasTaken/d365fo-cockpit
```

Inside Claude Code the same command starts with `/plugin install`.

Restart Claude Code, then paste this. It installs what is missing, asks before each step that needs you, and ends with a working fictitious client.

```text
Set up this PC with the d365-setup skill of D365FO Cockpit, so I can build
and test Dynamics 365 F&O customizations without a development VM.
Finish with the fictitious client DemoA: build it and run its tests.

- Before installing anything, tell me what it is, where it comes from and
  its license, and wait for my yes.
- I download the LCS files myself. Give me the exact names and where to
  find them, then ask me for the folder.
- Never ask for passwords in chat. I type them myself.
- Ask if I want Dynamics in the browser too.
- If a step fails, show me the error and its cause.

At the end, tell me what works, what is missing, and what to ask you next.
```

What stays with you: downloading Microsoft's files from LCS, accepting licenses, confirming the Windows prompts and signing in.

After that there is nothing to start by hand. Claude Code starts the MCP server with each conversation and stops it at the end. The database and Dynamics start only when a test needs them. After a restart of the PC, Windows asks once for your confirmation to start SQL Server.

## Use it

Say it in your own words, in any conversation:

> Add Contoso as a new client, Dynamics 10.0.45, on dev.azure.com/contoso.

> For Contoso, block sales orders above the credit limit.

> Get the latest source of Contoso and tell me what changed.

Claude connects the conversation to that client, changes the code, builds, tests and corrects itself until everything passes. If forms are involved it also tries the change in Chrome, as a user would. Then it asks which work item the change belongs to, whether to associate or resolve it, and which comment to use, shows the exact list of files with what changes in each one, and checks in only after your yes. Only the files of that change are sent: anything else you have pending stays on the PC.

One conversation works on one client. For two clients, open two conversations.

## Requirements

- Windows 10 or 11, about 45 GB free on an SSD for the first version and client, and 16 GB of memory or more
- Visual Studio Build Tools 2022 with MSBuild, and Team Explorer 2022 for real clients
- Claude Code 2.1.275 or later and [Git for Windows](https://git-scm.com)
- [Claude in Chrome](https://claude.com/chrome), to let Claude try changes in the browser. In a terminal, start it with `claude --chrome`
- Python 3.8 or later, and .NET SDK 8 or later to prepare a Dynamics version
- Access to LCS, to download the Microsoft files with your own account

Node.js, the MCP server, SQL Server Developer and the ODBC driver are installed by the scripts. Docker and the full IIS are not needed. IIS Express 10 and a Microsoft Entra app are needed only to open Dynamics in the browser.

Every step by hand, without the plugin: [docs/setup.md](docs/setup.md).

## How it works

```mermaid
flowchart LR
    you["You, in Claude Code"] --> mcp["Cockpit MCP server<br/>one client per conversation"]
    mcp --> A
    mcp --> B
    subgraph A["Client A"]
        sa["X++ source<br/>and its index"] --> ba["Local build"] --> ta["Test environment<br/>shared Dynamics + build of A<br/>+ database of A"]
    end
    subgraph B["Client B"]
        sb["X++ source<br/>and its index"] --> bb["Local build"] --> tb["Test environment<br/>shared Dynamics + build of B<br/>+ database of B"]
    end
    ms[("Microsoft files<br/>one copy per version")] --> A
    ms --> B
```

| | Shared by clients on the same version | Separate for each client |
|---|---|---|
| Code | Microsoft standard source, compiler | Custom and third-party X++ |
| AI assistant | Index of the standard | Index of the customizations, X++ tools |
| Test environment | The programs that run Dynamics, its web site | Compiled custom code, database, test results, web address |

The test environment is not a second copy of Dynamics. It is a folder of links to the shared Microsoft programs, plus the packages built from one client's code, running against that client's own database. That is how two clients can test different customizations at the same time on the same Microsoft files. A client on another version uses that version's copy.

Everything that belongs to a client stays in that client's folder.

## What works today

Measured on 10.0.45 with [fictitious clients](examples), two of which own a package with the same name and different code. Setup, get latest, build, database, index and the browser also ran on a real client.

| Feature | Result |
|---|---|
| Local X++ build | Both clients build in parallel, 11 to 21 seconds per package |
| Separate conversations | Each one finds only its client's customizations and the standard. A second client in the same conversation is refused |
| Changes through MCP | A business rule was changed in one client, built, and the other client's files stayed untouched |
| Agent loop | Two Claude Code sessions at once. One built a new rule and its tests, extending a read-only package instead of changing it. The other read two real compiler errors, fixed them and built again |
| From one sentence to tested code | "Lower the limit for medium-risk customers to 5000": in 2 minutes Claude Code found the rule, changed it, added the boundary tests, built and passed all 6 tests |
| Indexing | Standard once per version, about 11 minutes. Then under a minute per client |
| Local database | A copy of Microsoft's empty database, synchronized with the client's code in about 7 minutes, once per client. Two clients can be prepared at the same time |
| X++ tests | SysTest classes run in about 25 seconds, including one that saves and reads a custom field. No browser, no sign-in |
| Dynamics in the browser | One fictitious client opened in Chrome, with its custom field on the customer form. Its custom rule stopped the save. Starts in about 20 seconds and uses about 1.8 GB of memory. Tests and builds run while it is open |
| Two clients in the browser | Both open in the same Chrome, each with its own sign-in, forms and data. Using one does not disconnect the other |
| New client from a conversation | A fictitious client from nothing to ready in 9 minutes: packages, build, database, tests, index |
| A field, from sentence to browser | "Add a Risk notes field, required for high-risk customers", said from an unrelated folder. Claude Code added field, rule and two tests, and all 6 passed. In Chrome the save was blocked without notes and worked with them. The browser steps were driven from a second conversation |
| Broken rule | A limit was changed on purpose: the right test failed, with file and line, and passed again after the fix |
| A real client | 7,000 files and six packages, third-party ones included: download 1.5 minutes, build 7 minutes with no errors, database 9 minutes, index 1 minute. Nothing in the index was missing |
| Azure DevOps | Get latest, work items and check-in, with a separate account, workspace and folder per client. The check-in can associate the work item or resolve it. |
| Merges | Optional, for who does them: move chosen changesets or a work item between branches, such as development and UAT. The merge is built and tested on the PC before the check-in, and you decide every conflict. |

Measured disk use: about 6 GB of reference packages, 2 GB of standard source before compression and 2.5 GB of index per version, plus 2.5 GB of index per client. For tests and the browser, add 12 GB of Dynamics programs per version and about 2 GB of database per client. The exact "where is it used" search is optional, and adds about 1.5 GB per version and as much per client.

## The agent loop

The plugin has three parts, so a request in plain words becomes a checked change:

| Piece | Role |
|---|---|
| MCP server [`dynamics-365`](mcp/server.mjs) | Sets up the PC and the clients, builds, tests, opens Dynamics, talks to Azure DevOps. Once a client is open, it adds the X++ tools of [d365fo-mcp-server](https://github.com/dynamics365ninja/d365fo-mcp-server) for that client only |
| Skills [`xpp-change`](skills/xpp-change/SKILL.md), [`merge-branches`](skills/merge-branches/SKILL.md) and [`d365-setup`](skills/d365-setup/SKILL.md) | The method, loaded when it is needed |
| [Hooks](hooks/guard.mjs) | Send Claude back, once, if it tries to finish with a change that was not built and tested. Refuse edits to Microsoft files, read-only packages and other clients. Ask a person before a check-in. When you let Claude Code accept edits, that covers the source of the open client too |

```mermaid
flowchart LR
    r["Request"] --> l["Look up<br/>real metadata"] --> c["Change"] --> b["Build and<br/>best practices"]
    b -- "green" --> t["Update database,<br/>run SysTest"]
    b -- "error" --> l
    t -- "failed" --> l
    t -- "green" --> w["Try it in Chrome<br/>when forms change"]
    w -- "wrong" --> l
    w -- "right" --> d["Report"] --> q{"Work item,<br/>comment, yes?"}
    q -- "yes" --> k["Check-in"]
```

The loop stops and asks a person after five failed builds or test runs, or when the same error survives two different fixes.

The check-in is always the user's decision. The first call shows files, work item and its new state, comment and test result, and gives a code. Only that code sends them, and it stops being valid if anything changes in between. Other pending files are listed as not included.

## Folder layout

```
C:\D365\                      change it with the D365_ROOT variable
  versions\<version>\         Microsoft files, the standard index and its exact references, shared
  clients\<name>\
    client.json               version, packages, read-only packages, Azure DevOps branch
    src\                      X++ source
    build\  out\              build output
    mcp\                      X++ index
    PackagesLocalDirectory\   junctions to the standard and custom packages
    run\                      test environment: links to the runtime, the web site and the build, logs
  sign-in.json                Entra identifiers for the browser, no secrets
  tools\                      Node.js, MCP server, bridge
```

> [!WARNING]
> `PackagesLocalDirectory` and `run\packages` inside a client contain junctions to shared files. Remove them one by one with `cmd /c rmdir`, never with a recursive delete.

## Client code and confidentiality

This repository contains no client code, no Microsoft files and no credentials, and `.gitignore` helps keep them out. Before you copy a client's source to your PC, or let an AI assistant read it, get that client's written permission.

## Credits

- [d365fo-mcp-server](https://github.com/dynamics365ninja/d365fo-mcp-server) (MIT), the X++ tools used here, installed from npm and not modified
- [D365FinOps-DevOnDocker](https://github.com/celuxcwb/D365FinOps-DevOnDocker) (MIT), whose notes on running Dynamics outside a VM helped to build the local test environment

## License

[MIT](LICENSE). It covers the scripts and examples in this repository only. The Microsoft files you download from LCS stay under Microsoft's own license, and are never included here.

Not affiliated with Microsoft. Dynamics 365 and Finance and Operations are Microsoft trademarks.
