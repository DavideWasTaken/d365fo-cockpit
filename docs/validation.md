# Cockpit 1.7.0 test results

These results use [fictitious clients](../examples) on Windows. See the [development guide](development.md) for the workflow and the [release checklist](superpowers/plans/2027-01-02-lifecycle.md) for the changes covered.

## Automated checks

All **76 Node tests** passed on Node 24.24.0 and all **25 Windows PowerShell 5.1 scripts** passed. The separate SQL migration test also passed.

Run from the repository root on Windows with the installed Node 24, MCP SDK, .NET tools and Windows PowerShell 5.1.

```powershell
& C:\D365\tools\node24\node.exe --test tests/*.test.mjs
if ($LASTEXITCODE) { throw 'Node tests failed' }
foreach ($test in Get-ChildItem -LiteralPath tests -File -Filter *.ps1) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $test.FullName
    if ($LASTEXITCODE) { throw $test.Name }
}
git diff --check
claude plugin validate .
```

The Node suite exercises the stdio MCP server with a fixture X++ provider, input validation, concurrent leases, simulated hook events, stale evidence, recovery and read-only state. PowerShell fixtures cover compilation decisions, synchronization, test discovery and XML results, ownership checks, file locks, hard links, merge and submission safety, roles, bug intake and deployment evidence. Azure DevOps responses in these tests are fixtures. The real compiler and SQL runs below are separate. A passed script can contain many assertions.

## Upgrade checks for 1.7.0

- A saved Codex conversation used Cockpit 1.6.0 with 42 MCP tools. After updating the plugin in the same isolated profile and restarting the Codex app server, the same thread ID reported Cockpit 1.7.0 and 52 tools. A new conversation reported the same version and tool set.
- In separate temporary Codex and Claude profiles, both CLIs upgraded from 1.6.0 to 1.7.0. Launching the installed MCP entries with a fictitious copy returned 52 tools for the Codex client and 34 for Claude before opening a client. Claude discovers additional tools on open. Both answered `progress` and `task_session`. The provider's optional standalone TFVC tool was absent. Only the Cockpit submission flow should reach TFVC.
- On a local development SQL Server, `powershell.exe -NoProfile -File tests/integration/legacy-upgrade.ps1 -LocalSql` creates a disposable database with a sentinel row, two disabled logins and a temporary copy in the 1.6.0 configuration format. The test rejected a colliding name, interrupted adoption immediately before and after the ownership write, resumed, checked the same database ID, row, login SIDs and configuration bytes, and verified cleanup. It needs permission to create and drop its own test database and logins. The offline suite never runs it automatically.
- Both original gated and UAT fixtures passed on 1.6.0. An unrelated gate finishing before the expected one appeared reproduced an early monitoring exit on 1.6.0. The current monitor passed this case and the original monitor tests. Separate PowerShell processes simulated recovery after a lost response during validation or a work item update. The tests counted submissions and updates to verify that recovery did not repeat them.
- With simulated 32 GiB total and 2 GiB free, the old scheduler accepted a second job when slot one finished first. The current scheduler refuses the second job in either order. The approval tests exercise fixture changes, transitive calls, old receipts, an unchanged test with changed production code and the direct PowerShell path.

## Local Dynamics 10.0.45

| Experiment | Observation |
|---|---|
| Prepare a detached DemoA task | Two packages built, 163 runtime packages resolved. The first full synchronization with Microsoft's empty database took about 468 seconds. SQL ownership resolution succeeded. An unchanged inherited test was excluded. |
| Probe `DemoRiskService.isLineAllowed` | An approved synthetic class exercised `_amount > 1000`. The entry events were true, false, true in order. All four methods passed. The repeat took 64 s, including compilation. The original XML matched byte for byte. No new best practice warnings were added by the final probe. |
| Reproduce work item 1234 | The harness changed the high-risk limit from 1000 to 1001 in a detached copy. `DemoRiskServiceTest.highRiskAboveLimit` failed, the other three methods passed and SysTest returned exit 2. The record named that method and reported `REPRODUCED`. |
| Verify the correction | The harness restored the original threshold. With a different build ID and the same test, the ordinary run and full approved suite each passed 4 of 4 in 26 and 28 s. They exercised the same four methods. The follow-up report returned `VERIFIED`. The compiler reported zero errors and six existing best practice warnings across the two packages. |
| A second model in DemoBase | With the original `DoNotAllow` customization setting the compiler refused an additional model. In a separate fictitious copy allowing customization it detected an invalid identifier in the second model. After repair both packages built in 24.41 s. Standard descriptors were never edited. |
| Cleanup | Compared the two tasks with their parent. Removed both detached copies through the ownership-checked path. Verified that the generated SQL database and login were absent. Removed temporary files and detached the lab link to the installed version. SQL Server started for the test and stayed running because the Windows account lacked service stop rights. |

The probe recorded a Boolean condition at method entry. The reproduction used a known threshold change and the same regression method before and after the correction.

## Incremental build comparison

On one PC, the same fictitious three-package setup contained DemoBase, its dependent DemoExt and independent DemoSeparate. After a successful build, a whitespace edit to DemoExt triggered the following incremental runs with Microsoft's 10.0.45 compiler.

| Implementation | Packages compiled | Elapsed |
|---|---:|---:|
| Sequential fingerprint propagation | 2 of 3 | 23.7447 s |
| Dependency graph | 1 of 3 | 14.0041 s |

The measured reduction was 9.7406 s, about **41% in one comparison**. A graph run without edits reported 0.39 s internally, excluding process startup. Cache warmth, project size and CPU contention can change these times. This is not a prediction for a customer project. A change to DemoBase also rebuilt DemoExt in the live replay. Removed dependencies, incomplete declarations, cycles, reordered packages and binary-only dependencies were exercised in fixtures. Real cyclic packages can still be rejected by the compiler.

Packages in a single working copy compile serially. Parallel compiler processes would share mutable outputs and metadata. Independent tasks can use separate MCP job slots.

## Defect assessment

Scores are engineering judgments on a scale from 1 to 10. Frequency includes ease of deliberate triggering at trust boundaries. Severity reflects likely impact. The table covers defects found in the baseline and during implementation review. Each row describes the prior failure mode.

| Failure mode | Frequency and reason | Severity and reason |
|---|---|---|
| Legacy SQL names or site login collide | 7 — a dash, underscore or suffix suffices | 10 — another copy's database or account could be replaced |
| Test pass survives failure, interruption or partial run | 7 — retries are routine | 8 — a false pass could authorize defective code |
| Stale validation after undo, get, resolution or outside edit | 8 — multiple ordinary edit paths | 7 — out-of-date binaries and references mislead a review |
| Transitive binary package update missed | 5 — common during ISV updates | 8 — runtime metadata and SQL schema can diverge |
| Sequential invalidation or timestamp-only input | 8 — normal incremental edit | 6 — unnecessary compilation or missed edit |
| Absent DLL or incomplete runtime still looks ready | 5 — interrupted builds or missing packages | 7 — a different or incomplete installation may be tested |
| Incomplete first synchronization treated as ready | 4 — interrupted installation | 7 — later checks can use a partial database |
| Selective check-in includes a merge | 6 — mixed pending work | 8 — unintended changes can reach TFVC |
| Preview validates with unrelated pending files | 7 — parallel tasks often leave local edits | 7 — the submitted subset may fail in isolation |
| Undo includes unrelated pending work | 4 — edits accumulate after a merge | 9 — pending source can be lost |
| Monitor stops before a delayed gate appears | 3 — an unrelated validation from the same user finishes first | 6 — tracking ends while the submission can still succeed |
| Retrying an interrupted submission | 5 — network disconnects leave uncertain results | 8 — duplicate submission or unintended work item updates |
| Site preparation writes through a shared hard link | 4 — refresh of an existing local site | 9 — another copy's dependencies may change |
| Two sessions race for an index, copy or port | 6 — parallel setup and builds | 8 — cross-task interference or partial state |
| A surviving child or open index escapes version cleanup checks | 5 — restart or a second idle session | 8 — partial removal before a lock failure |
| Trial manifest or version path is unsafe | 6 — local input can be changed directly | 9 — an unrelated path could be modified or removed |
| Generic or unrelated prompt unlocks a preview | 8 — any later message could suffice | 9 — a submission or destructive action may run without approval |
| Inherited SysTest runs without review | 8 — explicit names and imported source bypassed discovery | 8 — tests can contact real services or use business data |
| XML declaration in CDATA is missed | 9 — normal X++ metadata | 6 — valid test classes can be overlooked |
| A different assertion or obsolete registry certifies a fix | 6 — multiple methods and subset runs are common | 7 — an unrelated fix can appear verified |
| Credentials in free text or configuration fragments | 8 — common keys are easy to paste | 8 — sensitive text can enter evidence or prompts |
| Slot one becomes available under memory pressure | 5 — independent tasks finish in either order | 7 — a second heavy process can exhaust available memory |
| Reviewed fixture or helper changes after approval | 7 — helpers routinely change during development | 8 — unreviewed side effects could run automatically |
| Missing synchronization receipt could trigger a database reset | 4 — provisioning interrupted before the first full sync | 9 — local data could be lost |
| Login mapping changes during interrupted adoption | 5 — a SQL login can be replaced while the operation is paused | 8 — resuming could bind a different owner |
| Copied or inconsistent legacy runtime settings | 5 — a copied configuration can look plausible | 8 — the wrong database could be adopted |
| SQL verification fails with unchanged schema | 4 — local service unavailable or reassigned | 7 — stale synchronization evidence could survive |
| Optional provider submission bypasses Cockpit | 4 — requires explicitly enabling a second TFVC interface | 9 — a direct submission could skip the approval and recovery journal |
| Applying a Dynamics trial without a bound preview | 5 — a single MCP request could start the upgrade | 9 — the old local database could be removed without a fresh reply |
