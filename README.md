# D365FO Cockpit

**Work on several Dynamics 365 Finance & Operations clients from one Windows PC, with no development VM.**

The Microsoft side of Dynamics is stored once per version and shared. On top of it, each client gets its own X++ source, its own local build, its own [MCP](https://modelcontextprotocol.io) server and its own test environment, so an AI assistant such as Claude Code reads, changes and tests *that* client's customizations, and never mixes two clients.

> [!NOTE]
> Early stage. Build, MCP, local database, X++ tests and Dynamics in the browser work with fictitious clients on 10.0.45. Azure DevOps was tried on a simulated server only: see the [roadmap](docs/roadmap.md).

## What you get

- **No development VM.** Nothing to start, stop, patch or wait for, and no Azure bill for it. A cloud-hosted development VM is [paid by whoever owns the Azure subscription](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/deployment/cloud-deployment-overview), and its disks [cost money even while it is off](https://learn.microsoft.com/en-us/azure/virtual-machines/states-billing).
- **Changes tried on your PC.** Build, tests and Dynamics itself run locally, with no deployment to a cloud environment in between.
- **One more client costs little.** Microsoft's files are stored once per version. Each client adds about 4.5 GB, plus its own code.
- **Clients never mix.** Source, build, database, web address and AI assistant are separate, even when two clients have a package with the same name.
- **The AI reads the real code.** It looks up fields and methods in the standard and in that client's customizations, instead of guessing.
- **The AI checks its own work.** It changes, builds, tests and corrects itself, then reports. See [the agent loop](#the-agent-loop).
- **You decide what is checked in**, after seeing the files, the work item and the comment.

**Limits today:** tried with fictitious clients on 10.0.45 only, never on a freshly installed PC. Source control is Azure DevOps with TFVC, not Git. The local database starts empty. Test and production environments, and Dynamics licenses, are still needed as before.

## Install it with your AI agent

Paste this into [Claude Code](https://claude.com/claude-code) on the PC you want to use. It installs what is missing, asks before each step that needs you, and ends with a working fictitious client.

```text
Set up D365FO Cockpit on this Windows PC, so I can build and test
Dynamics 365 F&O customizations without a development VM.

1. Clone https://github.com/DavideWasTaken/d365fo-cockpit into
   C:\D365\cockpit, then read AGENTS.md and follow "Set up a PC".
2. Run scripts\check-setup.ps1. It changes nothing and lists what is missing.
3. Fix one missing item at a time, then run the check again.
4. Finish with the fictitious client DemoA: build it and run its tests.

Rules:
- Before installing anything, tell me what it is, where it comes from and
  its license, and wait for my yes.
- I download the LCS files myself. Give me the exact names and where to
  find them, then ask me for the folder.
- Warn me before Windows asks for administrator rights.
- Never ask for passwords or tokens in chat. I type them myself.
- Ask if I want Dynamics in the browser. If so, guide me through the Entra
  app, in my own company and never in a client's.
- Do not connect to a real client until I confirm I have their permission.
- If a step fails, show me the error and its cause. Never work around
  licenses, sign-in or security settings.

At the end, tell me what works, what is missing, and what to ask you next.
```

What stays with you: downloading Microsoft's files from LCS, accepting licenses, confirming the Windows prompts and signing in.

Another agent can follow the same instructions. The automatic checks after a change are written for Claude Code only.

## Requirements

- Windows 10 or 11, about 45 GB free on an SSD for the first version and client, and 16 GB of memory or more
- Visual Studio Build Tools 2022 with MSBuild, and Team Explorer 2022 for real clients
- Claude Code and [Git for Windows](https://git-scm.com)
- Python 3.8 or later, and .NET SDK 8 or later to prepare a Dynamics version
- Access to LCS, to download the Microsoft files with your own account

Node.js, the MCP server, SQL Server Developer and the ODBC driver are installed by the scripts. Docker and the full IIS are not needed. IIS Express 10 and a Microsoft Entra app are needed only to open Dynamics in the browser.

Every step by hand, including adding a real client and opening Dynamics in the browser: [docs/setup.md](docs/setup.md).

## How it works

```mermaid
flowchart LR
    ms[("Microsoft files<br/>one copy per version")]
    subgraph A["Client A"]
        sa["X++ source"] --> ma["MCP server :3001"]
        sa --> ba["Local build"]
        ba --> ta["Test environment<br/>shared Dynamics + build of A<br/>+ database of A"]
    end
    subgraph B["Client B"]
        sb["X++ source"] --> mb["MCP server :3002"]
        sb --> bb["Local build"]
        bb --> tb["Test environment<br/>shared Dynamics + build of B<br/>+ database of B"]
    end
    ms --> A
    ms --> B
    ma --> ca["Claude session A"]
    mb --> cb["Claude session B"]
    ta -- "test results" --> ca
    tb -- "test results" --> cb
```

| | Shared by clients on the same version | Separate for each client |
|---|---|---|
| Code | Microsoft standard source, compiler | Custom and third-party X++ |
| AI assistant | Index of the standard | MCP server, index of the customizations |
| Test environment | The programs that run Dynamics, its web site | Compiled custom code, database, test results, web address |

The test environment is not a second copy of Dynamics. It is a folder of links to the shared Microsoft programs, plus the packages built from one client's code, running against that client's own database. That is how two clients can test different customizations at the same time on the same Microsoft files. A client on another version uses that version's copy.

Everything that belongs to a client stays in that client's folder. MCP servers listen on `127.0.0.1` only.

## What works today

Tried on 10.0.45 with two [fictitious clients](examples) that own a package with the same name and different code.

| Feature | Result |
|---|---|
| Local X++ build | Both clients build in parallel, 11 to 21 seconds per package |
| Separate MCP servers | Two servers side by side. Each finds only its own customizations, and both find the standard |
| Changes through MCP | A business rule was changed in one client, built, and the other client's files stayed untouched |
| Agent loop | Two Claude Code sessions at once. One built a new rule and its tests, extending a read-only package instead of changing it. The other read two real compiler errors, fixed them and built again |
| From one sentence to tested code | "Lower the limit for medium-risk customers to 5000": in 2 minutes Claude Code found the rule, changed it, added the boundary tests, built and passed all 6 tests |
| Indexing | Standard once per version, about 11 minutes. Then under a minute per client |
| Local database | A copy of Microsoft's empty database, synchronized with the client's code in about 7 minutes, once per client. Two clients can be prepared at the same time |
| X++ tests | SysTest classes run in about 25 seconds, including one that saves and reads a custom field. No browser, no sign-in |
| Dynamics in the browser | One fictitious client opened in Chrome, with its custom field on the customer form. Its custom rule stopped the save. Starts in about 20 seconds and uses about 1.8 GB of memory. Tests and builds run while it is open |
| Broken rule | A limit was changed on purpose: the right test failed, with file and line, and passed again after the fix |
| Azure DevOps | Get latest, work items and check-in, with a separate account, workspace and folder per client. **Tried on a simulated server only** |

Measured disk use: about 6 GB of reference packages, 2 GB of standard source before compression and 2.5 GB of index per version, plus 2.5 GB of index per client. For tests and the browser, add 12 GB of Dynamics programs per version and about 2 GB of database per client.

## Daily use

Open Claude Code in this folder and say what you need:

> I have to block sales orders above the credit limit for Contoso.

Claude opens a window in Contoso's folder, with Contoso's MCP server, and the work continues there: it changes the code, builds, tests, and corrects itself until everything is green. Then it asks which work item the change belongs to and which comment to use, shows the exact list of files, and checks in only after your yes.

For two clients, ask twice: each one has its own window. You can also open a client directly with `.\scripts\open-client.ps1 -Client Contoso`.

Claude Code asks once per client to trust the folder and its MCP server.

## The agent loop

`prepare-client.ps1` writes four things in each client's folder, so a request in plain words becomes a checked change:

| Piece | Role |
|---|---|
| `.mcp.json` | Starts the MCP server of this client only |
| `CLAUDE.md` | Facts about the client: version, writable packages, commands, limits |
| Skill [`xpp-change`](client-template/skills/xpp-change/SKILL.md) | The method, loaded when X++ has to change |
| `.claude/settings.json` | Hooks that send Claude back, once, if it tries to finish with a change that was not built and tested. Permissions that protect read-only packages and ask before a check-in |

```mermaid
flowchart LR
    r["Request"] --> l["Look up<br/>real metadata"] --> c["Change"] --> b["Build and<br/>best practices"]
    b -- "green" --> t["Update database,<br/>run SysTest"]
    b -- "error" --> l
    t -- "failed" --> l
    t -- "green" --> d["Report"] --> q{"Work item,<br/>comment, yes?"}
    q -- "yes" --> k["Check-in"]
```

The loop stops and asks a person after five failed builds or test runs, or when the same error survives two different fixes.

The check-in is always the user's decision. `check-in.ps1` first shows files, work item, comment and test result, and prints a code. It sends only with that code, which stops being valid if anything changes in between.

## Folder layout

```
C:\D365\                      change it with the D365_ROOT variable
  versions\<version>\         Microsoft files and the standard index, shared
  clients\<name>\
    client.json               version, packages, read-only packages, MCP port
    CLAUDE.md  .mcp.json  .claude\   generated for Claude Code
    src\                      X++ source
    build\  out\              build output
    mcp\                      MCP configuration and index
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

- [d365fo-mcp-server](https://github.com/dynamics365ninja/d365fo-mcp-server) (MIT), the MCP server used here, installed from npm and not modified
- [D365FinOps-DevOnDocker](https://github.com/celuxcwb/D365FinOps-DevOnDocker) (MIT), whose notes on running Dynamics outside a VM helped to build the local test environment

## License

[MIT](LICENSE). It covers the scripts and examples in this repository only. The Microsoft files you download from LCS stay under Microsoft's own license, and are never included here.

Not affiliated with Microsoft. Dynamics 365 and Finance and Operations are Microsoft trademarks.
