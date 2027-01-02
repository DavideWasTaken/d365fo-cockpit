# How it works

This guide expands on the [README](../README.md). It covers what clients share, how Claude Code and Codex check their work, what we measured and where files live on disk.

## Shared and separate

| | Shared by clients on the same version | Separate for each client |
|---|---|---|
| Code | Microsoft standard source, compiler | Custom and third-party X++ |
| AI assistant | Index of the standard | Index of the customizations, X++ tools |
| Test environment | The programs that run Dynamics, its web site | Compiled custom code, database, test results, web address |

The test environment is not a second copy of Dynamics. It is a folder of links to the shared Microsoft programs, plus the packages built from one client's code, running against that client's own database. That is how two clients can test different customizations at the same time on the same Microsoft files. A client on another version uses that version's copy.

For each package selected for the build, `prepare-runtime.ps1` reads the model descriptors. When a referenced module ships only as binaries, it links the package from the client's build copy. This leaves the set of writable packages unchanged.

For database synchronization, `sync-database.ps1` runs the Microsoft engine in a temporary .NET Framework host. The engine and its worker threads use a decimal point in SQL even when Windows uses a decimal comma. The host reads the client's existing engine configuration and exits with the engine's result.

Each working copy keeps its source, build output, mutable index and task notes in its own folder. SQL Server hosts the test databases. Cockpit keeps [Azure DevOps profiles](setup.md#manage-the-azure-devops-connection) under `%LOCALAPPDATA%\D365FO-Cockpit\AzureDevOps` and coordinates sessions through locks in `tools\cockpit-locks` under the Cockpit root.

For a work item, `task_workspace` can take a detached snapshot of a working copy. A task has its own client directory, mutable index, build output, local runtime, database identity and session records. MCP uses per-copy locks and separate limits on memory-intensive jobs. A second session can work on another task. See [parallel tasks and recovery](development.md).

## Compare DEV and UAT

Suppose you can save a high-risk customer with blank risk notes in DEV, but UAT blocks the save. With both branches [prepared locally](setup.md#add-a-second-branch), you can investigate without deploying a build or merging a changeset.

1. Check which build and changeset each environment runs. `check_client_version` compares package versions with successful builds. A local branch can be ahead of the deployed code.
2. Open `Contoso` and `Contoso-UAT` in separate conversations, or switch between them with `open_client`. Each conversation uses one working copy at a time. Preparing UAT leaves DEV active if that is where you started.
3. Use `get_object_info` and `find_references` on each copy to compare the validation method and its callers. For table changes, call `axdb_sql` with `contract`, then `status` to confirm the local database, then `schema`. On the receiving branch, `merge` with `list` shows candidate changesets in Azure DevOps without applying them.
4. To reproduce the issue, create the same synthetic customer in both local databases. Match the company, user role, settings and feature flags. Each database starts from Microsoft's empty database. Downloading source brings over no business data.
5. Repeat the save on each [local site](setup.md#dynamics-in-the-browser). If only one copy blocks the save, trace the condition that raises the message. If both behave alike, check the deployed versions, configuration, permissions and external dependencies. Switch back to the original branch when you finish.

Cockpit supports investigation through source, references, logs, tests and local forms. A [diagnostic probe](development.md#diagnostic-evidence) records a restricted predicate during an approved test. Interactive X++ breakpoints remain in Visual Studio. A clean TFVC branch without approved regressions can finish preparation without running a functional test.

## Object names

`open_client` reads the selected writable model in the local branch. It counts distinct names for the object prefix, metadata extensions and X++ extension classes targeting tables, forms and classes. The target comes from the `ExtensionOf` attribute. A rule needs at least three matching names and 70% agreement. Otherwise the agent sees up to two examples and asks when it first needs that rule to create something.

`model_naming` with just a `modelName` selects that model and shows the evidence. A choice supplied by the user overrides the examples. For instance, the following arguments set a prefix and a table extension class format in one model.

```json
{
  "modelName": "Contoso",
  "prefix": "CT",
  "table": "CT{0}Tbl_Extension"
}
```

Here `{0}` stands for the object being extended. Use `element` for metadata extensions such as `{0}.CTExtension`, and `form` or `class` for the other X++ targets. Use `-` as the prefix for unprefixed objects. Pass `"reset": ["table"]` with the model name to learn the table rule from source again.

The local `naming.json` holds only explicit preferences, grouped by model. It stays outside the TFVC workspace and survives a rebuild. The agent selects the model before `prepare` so naming checks and writes use the same X++ process and grounding token.

## The agent loop

The plugin has three parts, so a request in plain words becomes a checked change:

| Piece | Role |
|---|---|
| MCP server [`dynamics-365`](../mcp/server.mjs) | Sets up the PC and the clients, builds, tests, opens Dynamics, talks to Azure DevOps. Once a client is open, it adds the X++ tools of [d365fo-mcp-server](https://github.com/dynamics365ninja/d365fo-mcp-server) for that client only |
| Skills [`xpp-change`](../skills/xpp-change/SKILL.md), [`merge-branches`](../skills/merge-branches/SKILL.md) and [`d365-setup`](../skills/d365-setup/SKILL.md) | The method, loaded when it is needed |
| [Hooks](../hooks/guard.mjs) | Flag unfinished builds and tests. Guard Microsoft files, read-only packages and other clients against edits. Claude Code asks for approval before check-in, merge apply or undo, regression enrollment, task removal and applying or removing a Dynamics trial. Codex requires the exact approval phrase in the session that received the preview. |

The following diagram covers ordinary development. For a branch merge, [choose the checks before building](#merge-modes).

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

The assistant stops after five failed builds, five failed test runs, three failures of the same browser check or two different fixes that leave the same error. It also asks for help when the fix requires a business decision or a change to a read-only package.

### Merge modes

For each [branch merge](roadmap.md#branch-merges), name a mode in your request or choose one when asked. The assistant checks dependencies and helps you resolve conflicts before asking, so you can factor them into your choice.

- **Quick** goes straight to the preview when you explicitly request it. This skips the local build, database synchronization, SysTest and UI test. A test on another branch may miss a difference in the receiving branch.
- **Standard** runs `build_and_test` on the receiving copy and leaves the UI closed. The assistant recommends this mode after a manual conflict resolution or when a dependency is uncertain.
- **Full** runs the Standard checks, then tests the change in the local Dynamics UI.

The report identifies skipped checks. You still approve the preview, and Azure DevOps still enforces the branch's check-in policies. Ordinary development changes require a successful local build.

## Check-in and Discussion

The preview shows the files, work item, state change, changeset comment, proposed Discussion entry and test status. With unrelated pending files, the diff is for review only. Isolate the intended change and repeat the checks. A file selection cannot include a pending merge. The user approves the preview before Cockpit sends the change. Changing branches, merge modes, build identity or file contents requires fresh approval.

The local submission journal is written before invoking TFVC. Use `resume_check_in` to verify a pending submission without repeating the request. When the original process received no trustworthy server identifier, manual verification is required. Recovery does not send comments, alter work items or issue another check-in.

For a direct check-in, Cockpit verifies the new changeset on the server. For a [gated check-in](setup.md#gated-check-ins), it first matches the validation build to the shelveset and waits for success. In both cases, Cockpit links the confirmed changeset to the work item, comments on the link and posts in Discussion. The preview uses a placeholder for the changeset ID.

| Action | Work item state | Discussion |
|---|---|---|
| Associate | Unchanged | `Associated with changeset <id>: <comment>` |
| Resolve | Changes according to the work item process | `Resolved with changeset <id>: <comment>` |

The message preserves the final server comment, including `***NO_CI***` if the server added it.

## Measured results

We measured these times across several Dynamics releases with [fictitious clients](../examples). Two clients have a package with the same name and different code. We also verified setup, source download, build, database synchronization, indexing and browser access on a real client.

| Feature | Result |
|---|---|
| Local X++ build | Both clients build in parallel, 11 to 21 seconds per package |
| Separate conversations | Each one finds only its client's customizations and the standard. A second client in the same conversation is refused |
| Changes through MCP | A business rule was changed in one client, built, and the other client's files stayed untouched |
| Agent loop | Two Claude Code sessions at once. One built a new rule and its tests, extending a read-only package instead of changing it. The other read two real compiler errors, fixed them and built again |
| From one sentence to tested code | "Lower the limit for medium-risk customers to 5000": in 2 minutes Claude Code found the rule, changed it, added the boundary tests, built and passed all 6 tests |
| The same in Codex | "Raise the maximum order line amount for medium-risk customers by 500": in 4 minutes Codex wrote the test, saw it fail, changed the rule, built and passed all 7 tests. It was refused another client's files, Microsoft's files and a check-in without an answer |
| Indexing | Standard once per version, about 11 minutes. Then under a minute per client |
| Local database | A copy of Microsoft's empty database, synchronized with the client's code in about 7 minutes, once per client. Two clients can be prepared at the same time |
| X++ tests | SysTest classes run in about 25 seconds, including one that saves and reads a custom field. No browser, no sign-in |
| Dynamics in the browser | On a fictitious client's customer form, the custom rule blocked the save. A standard message about `DunsNumberRecId` also appeared in that test. Its cause is unknown. The site started in about 20 seconds and used about 1.8 GB of memory. Tests and builds ran while it was open. |
| Two clients in the browser | Both sites ran in Chrome with separate sign-ins, forms and data. Using one left the other connected. |
| New client from a conversation | A fictitious client from nothing to ready in 9 minutes: packages, build, database, tests, index |
| A field, from sentence to browser | "Add a Risk notes field, required for high-risk customers", said from an unrelated folder. Claude Code added field, rule and two tests, and all 6 passed. In Chrome the save was blocked without notes and worked with them. The browser steps were driven from a second conversation |
| Broken rule | A limit was changed on purpose: the right test failed, with file and line, and passed again after the fix |
| A real client | 7,000 files and six packages, third-party ones included: download 1.5 minutes, build 7 minutes with no errors, database 9 minutes, index 1 minute. Nothing in the index was missing |
| Exact "where is it used" | On a real client, three of its methods: 97 uses in the code, 97 found, on the same objects. Each answer in under two seconds. Microsoft's 161 packages take about an hour and a half, once per version, then a client takes 6 minutes |
| Azure DevOps sign-in | On a real client, Cockpit reused the saved Azure CLI profile for DEV and UAT without prompting. It verified the account, read a work item and its linked changeset over REST, and retrieved TFVC history on both branches. We tested account isolation and renewal during a long operation with simulated accounts. |
| Azure DevOps | Get latest, work items and check-in, with a separate account, workspace and folder per client. The check-in can associate the work item or resolve it. |
| Merges | On an authorized client's TFVC project, we selected one changeset, built the receiving copy and completed a gated UAT check-in. Both files matched the selected source revision. We added the link and Discussion entry manually and verified that the work item's state stayed unchanged. |
| Merge modes | In offline tests, Quick skipped the local build and left the working copy marked for a later build. Standard and Full kept the build requirement. We checked that unresolved conflicts, unrelated edits and a change of mode after preview blocked submission. |
| Check-in approval | Claude Code stopped unattended check-ins in both default and skip-permissions modes. On a real project, Codex blocked submission when the hook had no record of a reply and allowed it after the hooks were approved and the user confirmed the preview. |
| Check-in automation | On a real client's gated UAT check-in, Cockpit matched the shelveset to the validation build, verified the final changeset, linked it to the work item and posted in Discussion. We confirmed that the comment appeared once and the work item kept its state. We also tested direct and gated check-ins offline. |

Measured disk use: about 6 GB of reference packages, 2 GB of standard source before compression and 2.5 GB of index per version, plus 2.5 GB of index per client. For tests and the browser, add 12 GB of Dynamics programs per version and about 2 GB of database per client. The exact "where is it used" search is optional, and adds about 1.5 GB per version and as much per client.

## Folder layout

```
C:\D365\                      change it with the D365_ROOT variable
  versions\<version>\         Microsoft files, the standard index and its exact references, shared
  clients\<name>\
    client.json               version, packages, read-only packages, Azure DevOps branch
    naming.json               optional user choices for object names, by model
    database.json             local SQL identity, owner and login SIDs
    regressions.json          reviewed scenarios on this copy
    sessions\                 local work notes, source digests and reproduction reports
    last-job.json             last tracked job and process status
    check-in-pending.json     outstanding TFVC verification, when present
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
