# Inspect merge dependencies

Open the receiving working copy. Use `merge` with `list` to choose candidates, then call `plan_merge` before applying anything. Supply the entire proposed selection together so that one selected changeset can satisfy another. Here is a fictitious example.

```json
{"changesets":[501,507],"excluded":[492,500],"mode":"standard"}
```

The equivalent Windows PowerShell command is

```powershell
.\scripts\plan-merge.ps1 -Client Demo-UAT -Changesets 501,507 -Excluded 492,500 -Mode Standard
```

`from` defaults to the configured source branch. Both branches must be in the same Azure DevOps project. Omit `excluded` to inspect up to 40 recent unselected [TFVC merge candidates](https://learn.microsoft.com/en-us/azure/devops/repos/tfvc/merge-command?view=azure-devops) no later than the last selected changeset. Supply explicit IDs for other candidates. The tool lists the candidate files and operations so you can assess what else a prerequisite would bring.

## How to read the report

Cockpit reads the [changeset files](https://learn.microsoft.com/en-us/rest/api/azure/devops/tfvc/changesets/get-changeset-changes?view=azure-devops-rest-7.1) and compares the [selected revisions](https://learn.microsoft.com/en-us/rest/api/azure/devops/tfvc/items/get?view=azure-devops-rest-7.1) against their predecessors. An earlier definition on the same file does not count as an addition by a later edit. Cockpit combines selected additions and removals, then checks matching files in the [receiving metadata](https://learn.microsoft.com/en-us/rest/api/azure/devops/tfvc/items/list?view=azure-devops-rest-7.1) at one recorded target changeset. Local pending edits are excluded.

| Result | Meaning |
|---|---|
| CONFIRMED | An explicit reference has no matching definition in the selected changes or inspected receiving metadata. An earlier excluded candidate introduces the matching symbol. This confirms a static relationship within the inspected files. |
| POTENTIAL | A candidate could supply the symbol, but a partial merge, alias, incomplete selection, timing or similar ambiguity needs review. A selected deletion can also conflict with a new reference. |
| UNKNOWN | A version, mapping, declaration or candidate could not be established. Check the source, compiler references and runtime dependencies. |

The scanner recognizes explicit X++ static calls and object macros, class and method names, table fields, table and form extensions, controls, EDTs, enum literals, label resources, security references and model descriptors. It does not check compatible signatures, every data source alias, generated code, all language translations, dynamically chosen objects or every extension. Microsoft standard and binary-only definitions may be absent from TFVC. A report without findings cannot prove a successful merge.

The mode only supplies guidance. Standard is the default guidance and includes automated checks. Full adds UI testing. Quick skips local validation only on explicit request. Obtain approval for the exact selection before applying it. The planner never changes the selection, runs a build or approves a check-in. Repeat the plan if the receiving branch changes.

Run `tests/merge-planning.ps1` with Windows PowerShell 5.1 to check the revision comparison against an offline fixture. Verify candidate output, permissions and item content responses against an authorized TFVC project before relying on live results.
