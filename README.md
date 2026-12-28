<p align="center"><img src="docs/img/banner.png" alt="D365FO Cockpit: all your Dynamics 365 F&O clients on one PC, no development VM" width="100%"></p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-14213d" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/Dynamics_365_F%26O-X%2B%2B-14213d" alt="Dynamics 365 F&amp;O · X++">
  <img src="https://img.shields.io/badge/Windows-10_|_11-14213d" alt="Windows 10 or 11">
  <img src="https://img.shields.io/badge/Claude_Code_|_Codex-plugin-ff7a29" alt="Plugin for Claude Code and Codex">
</p>

<p align="center"><a href="https://davidewastaken.github.io/d365fo-cockpit/">Overview</a> · <a href="#ask-about-azure-devops">Azure DevOps</a> · <a href="#install-it">Install</a> · <a href="docs/how-it-works.md">How it works</a> · <a href="docs/setup.md">Setup by hand</a> · <a href="docs/roadmap.md">Roadmap</a></p>

Name a client and say what you need, in Claude Code or Codex. The AI changes *that* client's X++, builds it, tests it in Dynamics on your PC, and asks you before anything is checked in.

> For Contoso, block sales orders above the credit limit.

![Customer form in Dynamics 365 on the PC: the new rule stops the save because the new Risk notes field is empty](docs/img/dynamics-blocked.png)

*"Add a Risk notes field, required for high-risk customers", asked on a fictitious client and tried in Dynamics on the PC.*

## What you get

- **For clients:** no development environments to prepare, update or pay for.
- **For consultants:** ask what a feature does or where an error comes from, in plain words. The answer comes from the real code of that client and version, without waiting for a developer.
- **For developers:** everything on your own machine, and the AI sets it up with you.

In detail:

- **No development VM.** Nothing to start, patch or wait for, and no Azure bill for it. A cloud-hosted development VM is [paid by whoever owns the Azure subscription](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/deployment/cloud-deployment-overview), and its disks [cost money even while it is off](https://learn.microsoft.com/en-us/azure/virtual-machines/states-billing).
- **Several clients at the same time.** Each one has its own Dynamics version, source, build, database and web address. A conversation works on one client. This prevents mistakes, it is [not a security boundary](docs/roadmap.md#known-gaps).
- **Works in DEV but fails in UAT?** Keep both branches on one PC, each with its own source, index, build and test database. [Repeat the same steps on both copies](docs/how-it-works.md#compare-dev-and-uat) to see where their behavior differs.
- **One more client costs little.** Microsoft's code is installed and indexed once per version, then shared. A client adds about 4.5 GB, plus its own code.
- **The AI reads the real code** of the standard and of that client, instead of guessing. It finds where each object is used before changing it, and [checks its own work](docs/how-it-works.md#the-agent-loop): build, best practices, tests, then Dynamics in the browser.
- **You decide what is checked in** after reviewing the files, work item, changeset comment and proposed Discussion entry. Once Azure DevOps confirms the changeset, Cockpit [links it and posts the entry](docs/how-it-works.md#check-in-and-discussion). Only Resolve changes the work item's state. Failed tests stop the check-in unless you say otherwise.
- **Already tested the change in TEST?** For each [branch merge](docs/roadmap.md#branch-merges), Cockpit builds the receiving copy and runs the applicable automated checks. You can repeat the UI test locally or go straight to the preview. Sending still needs your approval.
- **Know what a new version breaks, before anyone updates.** It builds a copy of the client's code on that version, next to the current one. In minutes you have the exact errors, with a proposed fix for each. Then move one client, or all of them.

## Ask about Azure DevOps

You can ask the assistant to do the same work you do in the Azure DevOps web portal when Cockpit or the Azure DevOps API supports the action. It works from your PC using the account you linked to that client. **The same account permissions apply in chat and in the portal.** For example, if you cannot see a task in the portal, the assistant cannot read it with that account either.

| Try asking | How it works |
|---|---|
| “For Contoso, which open work items are assigned to me?” | The built-in `work_items` tool lists up to 30, most recently updated first. Ask for a word in the title to search across assignees. |
| “Run our saved query ‘Order review’. Which tasks changed this week?” | The assistant can use the Azure DevOps REST API to run a saved query or write a [WIQL query](https://learn.microsoft.com/en-us/rest/api/azure/devops/wit/wiql/query-by-wiql?view=azure-devops-rest-7.1). |
| “Did changeset 1234 address the issue in task 567? Compare the code before and after.” | Through the API, the assistant can read the task and comments, check [TFVC changeset links](https://learn.microsoft.com/en-us/rest/api/azure/devops/tfvc/changesets/get?view=azure-devops-rest-7.1) and compare file revisions. |

These examples use fictitious names and IDs. The last two require access to Cockpit’s local PowerShell scripts and the API beyond the built-in MCP commands. Check-ins still require your approval.

## Install it

In a terminal:

```powershell
claude plugin install d365fo-cockpit --marketplace DavideWasTaken/d365fo-cockpit
```

For Codex:

```powershell
codex plugin marketplace add DavideWasTaken/d365fo-cockpit
codex plugin add d365fo-cockpit@d365fo-cockpit
```

In Codex, also type `/hooks` and approve the hooks of this plugin: they keep clients apart and send unfinished work back. Without them a check-in is refused.

Restart Claude Code or Codex, then paste this. It installs what is missing, asks before each step that needs you, and ends with a working fictitious client.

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

What stays with you: downloading Microsoft's files from LCS, accepting licenses, confirming the Windows prompts and signing in. After that there is nothing to start by hand.

## Use it

Say it in your own words, in any conversation:

> Check whether Contoso's local Dynamics packages match the last successful build of its development branch. Show me the date and how UAT compares.

> For Contoso, saving a customer works in DEV but fails in UAT. Compare the validation code on both local branches and show me which changesets could explain the difference. Leave both branches unchanged.

> On Contoso, what happens when a sales order is confirmed? Which part is custom?

> On Contoso, users see "Enter the risk notes" when they save a customer. Where does it come from, and why?

> Get the latest source of Contoso and tell me what changed.

> Which package is compiling, and how many steps are left?

> Try the next Dynamics release on a copy of Contoso and tell me what breaks.

Use the primary working copy for everyday changes. Its configured TFVC branch is the destination for ordinary check-ins. Opening another branch for diagnosis leaves that choice in place. Cockpit accepts only complete TFVC merges on secondary copies and blocks a merge mixed with unrelated edits. For two clients, open two conversations.

## Requirements

- Windows 10 or 11, about 45 GB free on an SSD for the first version and client, and 16 GB of memory or more. 32 GB for several clients at once
- Visual Studio Build Tools 2022 with MSBuild, Team Explorer 2022 for TFVC and [Azure CLI](docs/setup.md) for Azure DevOps Services
- Claude Code 2.1.275 or later, or Codex 0.164 or later, and [Git for Windows](https://git-scm.com)
- To let the AI try changes in the browser: [Claude in Chrome](https://claude.com/chrome), in a terminal with `claude --chrome`. In Codex, its own browser
- Python 3.8 or later, and .NET SDK 8 or later to add a Dynamics version
- Access to LCS, to download the Microsoft files with your own account
- For real clients, the source in Azure DevOps with TFVC, and [their permission](#client-code-and-confidentiality) to keep it on your PC
- Your Dynamics licenses, and the client's test and production environments, as today

The scripts install Node.js, the MCP server, SQL Server Developer and the ODBC driver. Docker and the full IIS are not needed. IIS Express 10 and a Microsoft Entra app are needed only to open Dynamics in the browser.

## How it works

```mermaid
flowchart LR
    you["You, in Claude Code or Codex"] --> mcp["Cockpit MCP server<br/>one client per conversation"]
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

The test environment is not a second copy of Dynamics: it links the shared Microsoft programs to one client's build and database. The database starts empty, and the AI creates the data a test needs. That is how two clients can be tested at the same time. More, with the measured times: [docs/how-it-works.md](docs/how-it-works.md).

## Client code and confidentiality

This repository contains no client code, no Microsoft files and no credentials, and `.gitignore` helps keep them out. Before you copy a client's source to your PC, or let an AI assistant read it, get that client's written permission.

## Credits

- [d365fo-mcp-server](https://github.com/dynamics365ninja/d365fo-mcp-server) (MIT), the X++ tools used here, installed from npm and not modified
- [D365FinOps-DevOnDocker](https://github.com/celuxcwb/D365FinOps-DevOnDocker) (MIT), whose notes on running Dynamics outside a VM helped to build the local test environment

## License

[MIT](LICENSE). It covers the scripts and examples in this repository only. The Microsoft files you download from LCS stay under Microsoft's own license, and are never included here.

Not affiliated with Microsoft. Dynamics 365 and Finance and Operations are Microsoft trademarks.
