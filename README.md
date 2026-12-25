# D365FO Cockpit

**Work on several Dynamics 365 Finance & Operations clients from one Windows PC, with no development VM.**

The Microsoft side of Dynamics is stored once per version and shared. On top of it, each client gets its own X++ source, its own local build, its own [MCP](https://modelcontextprotocol.io) server and its own test environment, so an AI assistant such as Claude Code reads, changes and tests *that* client's customizations, and never mixes two clients.

> [!NOTE]
> Early stage. Source, build and MCP work today. The local test environment is **in progress**: see the [roadmap](docs/roadmap.md).

## Why

- A development VM per client is slow to start, expensive to keep and awkward to switch between.
- Building X++ needs only the compiler and the reference packages, which Microsoft ships as NuGet packages in LCS.
- AI assistants guess X++ method names and fields unless they can read the real metadata.

## How it works

```mermaid
flowchart TB
    ms[("Shared Microsoft Dynamics, one copy per version<br/>compiler, standard source, programs that run Dynamics")]
    subgraph A["Client A"]
        direction TB
        ca["Claude session A"] <--> ma["MCP server A"]
        ma <--> sa["Custom X++ of A"]
        sa --> ba["Local build"]
        ba -.-> ta["Test environment A<br/>shared Dynamics + custom code of A"]
        da[("Database A")] -.- ta
        ta -. "test results" .-> ca
    end
    subgraph B["Client B"]
        direction TB
        cb["Claude session B"] <--> mb["MCP server B"]
        mb <--> sb["Custom X++ of B"]
        sb --> bb["Local build"]
        bb -.-> tb["Test environment B<br/>shared Dynamics + custom code of B"]
        db[("Database B")] -.- tb
        tb -. "test results" .-> cb
    end
    ms --> A
    ms --> B
```

Dotted lines are in progress.

| | Shared by clients on the same version | Separate for each client |
|---|---|---|
| Code | Microsoft standard source, compiler | Custom and third-party X++ |
| AI assistant | Index of the standard | MCP server, index of the customizations |
| Test environment *(in progress)* | The programs that run Dynamics | Compiled custom code, database, test results |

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
| Indexing | Standard once per version, about 11 minutes. Then under a minute per client |
| Get latest from TFVC | Separate account, workspace and folder per client. **Tried on a simulated server only** |

Measured disk use: about 6 GB of reference packages, 2 GB of standard source before compression and 2.5 GB of index per version, plus 2.5 GB of index per client.

## Requirements

- Windows 10 or 11, about 25 GB free on an SSD for the first version and client
- Visual Studio Build Tools 2022, with MSBuild
- Claude Code and [Git for Windows](https://git-scm.com), for the agent loop
- Python 3.8 or later, to extract the standard source
- .NET SDK 8 or later, to build the bridge the MCP server writes through
- Access to LCS, to download the Microsoft files with your own account

## Quick start

**1. Get the Microsoft files from LCS** (Shared asset library), for the version your client uses:

| Files | Used for | Destination |
|---|---|---|
| Five NuGet packages: `Platform.CompilerPackage`, `Platform.DevALM.BuildXpp`, and `Application1`, `Application2`, `ApplicationSuite` (each `.DevALM.BuildXpp`) | Building | Extract each to `C:\D365\versions\<version>\<package id>` |
| Application package, `FinanceAndOperations_*_Application.zip` | Standard X++ source | Next step |

**2. Extract the standard source.** Compressing the folder first saves disk space.

```powershell
mkdir C:\D365\versions\10.0.45\PackagesLocalDirectory
compact /c C:\D365\versions\10.0.45\PackagesLocalDirectory
python -I .\scripts\extract_standard.py <package.zip> C:\D365\versions\10.0.45\PackagesLocalDirectory
```

**3. Install the MCP server.** Unzip [Node.js 24](https://nodejs.org) to `C:\D365\tools\node24`, then:

```powershell
$env:Path = "C:\D365\tools\node24;$env:Path"
npm install --prefix C:\D365\tools\mcp d365fo-mcp@1.28.0
.\scripts\build-bridge.ps1 -Version 10.0.45
```

**4. Add a client and build it.** Try it with the [fictitious clients](examples) first.

```powershell
.\scripts\new-client.ps1 -Name DemoA -Version 10.0.45 -Packages DemoBase,DemoExt
Copy-Item .\examples\DemoA\Metadata\* C:\D365\clients\DemoA\src\Metadata -Recurse
.\scripts\build.ps1 -Client DemoA
```

**5. Open Claude Code in the client's folder.**

```powershell
.\scripts\prepare-mcp.ps1 -Client DemoA
cd C:\D365\clients\DemoA
claude
```

Claude Code asks once to trust the folder and its MCP server, which it then starts by itself. For another MCP client, run `start-mcp.ps1` and connect to `http://127.0.0.1:<mcpPort>/mcp`, with the port from `client.json`.

**6. Get the latest source of a real client**, once it is authorized. It never checks in, and never overwrites local edits.

```powershell
.\scripts\get-latest.ps1 -Client Contoso -SignIn    # optional: a token for this client only
.\scripts\get-latest.ps1 -Client Contoso -Collection https://dev.azure.com/contoso -Branch '$/ERP/Trunk/Main' -Preview
.\scripts\get-latest.ps1 -Client Contoso
```

It needs Visual Studio Team Explorer 2022.

Third-party packages go in `-Packages` too, and are named in `-ReadOnly` when you create the client. They are built, but the MCP server and Claude Code's edit tools refuse to change them.

## The agent loop

`prepare-mcp.ps1` writes four things in each client's folder, so a request in plain words becomes a checked change:

| Piece | Role |
|---|---|
| `.mcp.json` | Starts the MCP server of this client only |
| `CLAUDE.md` | Facts about the client: version, writable packages, commands, limits |
| Skill [`xpp-change`](client-template/skills/xpp-change/SKILL.md) | The method, loaded when X++ has to change |
| Hooks in `.claude/settings.json` | Send Claude back, once, if it tries to finish with a change that was not built |

```mermaid
flowchart LR
    r["Request"] --> l["Look up<br/>real metadata"] --> c["Change"] --> b["Build and<br/>best practices"]
    b -- "error" --> l
    b -- "green" --> v["Check against<br/>the request"] --> d["Report"]
    b -. "planned" .-> s["Database sync,<br/>start the AOS, SysTest"] -.-> v
```

The loop stops and asks a person after five failed builds, or when the same error survives two different fixes. It never checks in.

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
  tools\                      Node.js, MCP server, bridge
```

> [!WARNING]
> `PackagesLocalDirectory` inside a client contains junctions to shared files. Remove them one by one with `cmd /c rmdir`, never with a recursive delete.

## Client code and confidentiality

This repository contains no client code, no Microsoft files and no credentials, and `.gitignore` helps keep them out. Before you copy a client's source to your PC, or let an AI assistant read it, get that client's written permission.

## Credits

- [d365fo-mcp-server](https://github.com/dynamics365ninja/d365fo-mcp-server) (MIT), the MCP server used here, installed from npm and not modified
- [D365FinOps-DevOnDocker](https://github.com/celuxcwb/D365FinOps-DevOnDocker) (MIT), the basis for the planned local runtime

Not affiliated with Microsoft. Dynamics 365 and Finance and Operations are Microsoft trademarks.
