<h1 align="center"><img src="docs/img/logo.svg" width="32" height="32" alt=""> D365FO Cockpit</h1>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-14213d" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/Dynamics_365_F%26O-X%2B%2B-14213d" alt="Dynamics 365 F&amp;O · X++">
  <img src="https://img.shields.io/badge/Windows-10_|_11-14213d" alt="Windows 10 or 11">
  <img src="https://img.shields.io/badge/Claude_Code_|_Codex-plugin-ff7a29" alt="Plugin for Claude Code and Codex">
</p>

**Build and test custom X++ for Dynamics 365 Finance & Operations.** Describe a feature to Claude Code or Codex. The assistant reads your client’s code, writes X++ and metadata in the client’s model and tests the change on your Windows PC. You review the diff and approve the TFVC check-in. No development VM required.

[See the demo](https://davidewastaken.github.io/d365fo-cockpit/#see) · [Try a prompt](#try-it-on-your-project) · [Install](#install-it) · [Upgrade](docs/setup.md#upgrade-an-existing-copy) · [How it works](docs/how-it-works.md) · [Roadmap](docs/roadmap.md)

## Develop custom features

> For DemoA, add a Risk notes field to the customer form. Require it only for high-risk customers.

Starting from [DemoA](examples/README.md), a fictitious client, Claude Code added the field to the customer form, wrote the X++ validation and added two SysTest methods. **All six tests passed.** A second conversation checked both outcomes in Chrome on the same customer.

| Empty notes · Save blocked | Notes entered · Customer saved |
|:---:|:---:|
| [![Dynamics shows a validation message for a high-risk customer with empty Risk notes](docs/img/dynamics-blocked.png)](docs/img/dynamics-blocked.png) | [![Dynamics shows the saved customer with Risk notes filled in](docs/img/dynamics-saved.png)](docs/img/dynamics-saved.png) |

To repeat the [exercise](docs/how-it-works.md#measured-results), [set up DemoA](#install-it) and ask for the change above. The starter includes the [risk class field](examples/DemoA/Metadata/DemoBase/DemoBase/AxTableExtension/CustTable.DemoBase.xml), a [customer form extension](examples/DemoA/Metadata/DemoBase/DemoBase/AxFormExtension/CustTable.DemoBase.xml), a [credit limit check](examples/DemoA/Metadata/DemoBase/DemoBase/AxClass/DemoBaseCustTable_Extension.xml) and [four tests](examples/DemoA/Metadata/DemoExt/DemoExt/AxClass/DemoRiskServiceTest.xml). Adding Risk notes is the task.

<a id="use-it"></a>

### Try it on your project

Replace Contoso and the work item number with your own. Describe what should happen and one case that should still work.

| Task | Ask Claude Code or Codex |
|---|---|
| **Extend a standard form** | For Contoso, add a Delivery priority field to customers and sales orders. Show it on both forms. Default new orders to the customer’s priority and let the order taker override it. |
| **Enforce a business rule** | For Contoso, block purchase order confirmation if the total exceeds our approved amount. Add English and Italian messages. Test totals below, at and above the limit. |
| **Build a custom module** | For Contoso, create a customer hold table, a maintenance form and a security privilege. Write a SysOperation batch job to release expired holds. Add a test for a hold with no end date. |
| **Implement a work item** | For Contoso, read work item 1234 and implement its acceptance criteria in the existing model. Build it, run the tests and show me the diff and TFVC check-in preview. Wait for my approval. |

### From a requirement to a check-in

1. **Find the right model.** The assistant checks existing extensions, callers and labels, then follows the model’s [naming conventions](docs/how-it-works.md#object-names). It reuses existing objects where possible.
2. **Write the customization.** The assistant can create tables, extended data types (EDTs), enums and X++ classes. It extends tables and forms through metadata extensions and adds behavior with Chain of Command or event handlers. Microsoft source stays unchanged.
3. **Build and test.** Cockpit [compiles affected packages](docs/development.md#build-and-test-a-change), checks best practices, synchronizes the local database and runs changed SysTest classes plus [approved regressions](docs/development.md#approved-regressions). The assistant investigates failures, fixes the code and repeats the checks.
4. **Verify the behavior.** With [browser access](docs/setup.md#dynamics-in-the-browser), try the form with synthetic data. Verify batch scheduling, reports and external integrations in the client’s test environment.
5. **Review the result.** On a connected primary copy, review the files, work item, changeset comment and proposed Discussion entry. Cockpit waits for your approval before submitting.

<a id="work-on-a-bug"></a>

## Investigate and fix bugs

> For Contoso, a purchase order just above the approved amount still confirms. Reproduce the issue, find the cause and add a failing test. Fix the custom code only if the evidence points to it.

Start with the [work item and comments](docs/development.md#review-the-request). Check configuration, permissions and [what reached UAT](docs/deployment.md) before editing. For an approved regression, `reproduce_bug` compares the failing method with the same test after a fix. On a detached task, `diagnose_xpp` can record whether a condition holds when a method starts.

## Understand existing customizations

> For Contoso, trace the sales order confirmation code. Show me which extensions check the credit limit and where they read it.

The assistant searches the client’s models and Microsoft code for that Dynamics version. Compiler references identify callers in indexed packages. [Name searches can miss callers](docs/roadmap.md#known-gaps). For a hidden button, [compare security metadata and observed behavior](docs/role-testing.md) across roles.

## Work on multiple tasks

> Create separate copies of DemoA for tasks 1234 and 1235. Show which files overlap. Save a checkpoint for each task so I can resume tomorrow.

Start from a clean parent so each task gets the same baseline. `task_workspace` creates [detached copies](docs/development.md#separate-tasks-on-the-same-branch) with independent source, indexes, build output and databases. Use `task_session` to [save and resume](docs/development.md#save-and-resume) a work item. Review the differences and [reapply the intended edits](docs/development.md#compare-and-hand-off) on a clean primary copy. Repeat the checks there before requesting a preview.

## Ask about Azure DevOps

Ask the assistant to review work items, run queries or compare changesets using Cockpit's tools and the Azure DevOps API. **The same account permissions apply in chat and in the portal.**

Cockpit keeps a [separate Azure CLI profile for each client](docs/setup.md#manage-the-azure-devops-connection). Branches of the same client share that profile. Cockpit verifies the account and renews the session silently when possible.

| Try asking | How it works |
|---|---|
| “For Contoso, which open work items are assigned to me?” | The built-in `work_items` tool lists up to 30, most recently updated first. Ask for a word in the title to search across assignees. |
| “Run our saved query ‘Order review’. Which tasks changed this week?” | The assistant can use the Azure DevOps REST API to run a saved query or write a [WIQL query](https://learn.microsoft.com/en-us/rest/api/azure/devops/wit/wiql/query-by-wiql?view=azure-devops-rest-7.1). |
| “Did changeset 1234 address the issue in task 567? Compare the code before and after.” | Through the API, the assistant can read the task and comments, check [TFVC changeset links](https://learn.microsoft.com/en-us/rest/api/azure/devops/tfvc/changesets/get?view=azure-devops-rest-7.1) and compare file revisions. |

These examples use fictitious names and IDs. Saved queries and arbitrary revision comparisons require access to Cockpit’s local PowerShell scripts and the API beyond the built-in MCP commands. Use `bug_evidence` to read a work item, comments and selected linked text files. Check-ins still require your approval.

## Merge branches and try upgrades

> For Contoso, check whether changeset 1234 depends on an earlier change before merging it from DEV to UAT. Show me the extra files each dependency would bring.

- **Compare branches.** [Repeat the same steps in DEV and UAT](docs/how-it-works.md#compare-dev-and-uat) using separate source, indexes and test databases. Ordinary check-ins go to the primary branch. A [secondary copy](docs/setup.md#add-a-second-branch) accepts TFVC merges.
- **Plan a merge.** [Inspect dependencies](docs/merge-planning.md), select the changesets and approve the merge. [Quick](docs/roadmap.md#branch-merges) skips local checks on explicit request. Standard builds and runs automated checks. Full adds a local UI test.
- **Review a check-in.** If unrelated edits are pending, isolate the intended change and repeat the checks. Failed tests block submission unless you approve an exception. A merge includes all its pending files. For a [gated check-in](docs/setup.md#gated-check-ins), Cockpit tracks the exact shelveset. After a successful direct or gated check-in, it verifies the changeset, links it to the work item and [posts in Discussion](docs/how-it-works.md#check-in-and-discussion). Only Resolve changes the work item’s state.
- **Try a Dynamics upgrade.** [Build a trial copy](docs/setup.md#update-a-client-to-a-new-dynamics-version), fix custom code and identify third-party packages that need a vendor update.

## What you get

- **For developers** · Write X++, extend forms and tables, run tests and review the exact files for check-in from one conversation.
- **For consultants** · Trace a rule from a form to the code behind it and reproduce a reported issue with synthetic data.
- **For teams working across clients** · Keep each client’s source, build, database and web address separate. Microsoft files are shared once per version. Use one conversation per client and follow the [isolation guidance](docs/roadmap.md#known-gaps).

Local development avoids the cost of a [cloud-hosted development VM](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/deployment/cloud-deployment-overview). See [measured build times](docs/validation.md#incremental-build-comparison) and [disk use per client](docs/how-it-works.md#measured-results).

## Install it

Run the command for your assistant in a terminal.

**Claude Code**

```powershell
claude plugin install d365fo-cockpit --marketplace DavideWasTaken/d365fo-cockpit
```

**Codex**

```powershell
codex plugin marketplace add DavideWasTaken/d365fo-cockpit
codex plugin add d365fo-cockpit@d365fo-cockpit
```

In Codex, review Cockpit’s four hooks in **Settings > Hooks** or with `/hooks` in the CLI. Trust each definition after reviewing it, including changes after an upgrade. These hooks guard direct edits and flag unfinished work. Check-in, merge apply or undo, regression enrollment, task removal and applying or removing a Dynamics trial require the exact `APPROVE` phrase shown with each preview. For existing installations see [upgrading safely](docs/setup.md#upgrade-an-existing-copy).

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

You download the Microsoft files from LCS, accept licenses, approve Windows prompts and sign in. For manual steps, see the [setup guide](docs/setup.md).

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

The local runtime links shared Microsoft programs to each client’s own build and database. Each test creates its own synthetic data. See [how the environments work](docs/how-it-works.md).

## Client code and confidentiality

This repository contains no client code, no Microsoft files and no credentials, and `.gitignore` helps keep them out. Before you copy a client's source to your PC, or let an AI assistant read it, get that client's written permission.

## Credits

- [d365fo-mcp-server](https://github.com/dynamics365ninja/d365fo-mcp-server) (MIT), the X++ tools used here, installed from npm and not modified
- [D365FinOps-DevOnDocker](https://github.com/celuxcwb/D365FinOps-DevOnDocker) (MIT), whose notes on running Dynamics outside a VM helped to build the local test environment

## License

[MIT](LICENSE). It covers the scripts and examples in this repository only. The Microsoft files you download from LCS stay under Microsoft's own license, and are never included here.

Not affiliated with Microsoft. Dynamics 365 and Finance and Operations are Microsoft trademarks.
