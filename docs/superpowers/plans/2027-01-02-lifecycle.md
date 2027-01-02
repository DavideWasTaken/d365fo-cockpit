# Cockpit 1.7.0 release checklist

Changes since [1.6.0](https://github.com/DavideWasTaken/d365fo-cockpit/commit/0cb2237d552d009403bfed4bbd2267f058de2177). Follow the [development guide](../../development.md) to use the tools or see the [test results](../../validation.md) for reproducible examples.

## 1 — Correctness and recovery

- [x] Review both plugin manifests, hooks, examples and tests against the implementation.
- [x] In scripts/local-database.ps1 and mcp/server.mjs, separate database identity from the display name. Prove ownership before use, replacement or removal. Test collisions, foreign logins and legacy migration.
- [x] In scripts/build.ps1, scripts/run-tests.ps1, scripts/sync-database.ps1 and mcp/reference-state.mjs, bind current results to source content and the build. Include transitive binaries. Simulate interruption, partial output, missing results, same-time edits and invalidated references.
- [x] In scripts/check-in.ps1, merge.ps1, get-latest.ps1 and gated-check-in.ps1, isolate ordinary selection from merges, guard undo, journal submission before TF, recover by reading only. Test disagreement, delays, duplicates and a lost response.
- [x] In mcp/jobs.mjs and mcp/lifecycle.mjs, coordinate sessions, save progress and requirements, compare revisions on resume. Test process interruption, stale state, concurrent use and isolation. Never store authorization.

## 2 — Build, tests and workspaces

- [x] Compare graph selection with sequential invalidation in scripts/build-state.ps1 and build.ps1. Test branches, removals, multiple models, cycles and incomplete edges. Benchmark with fictitious packages. Evaluate shared compiler output before allowing parallel compilation.
- [x] Add scripts/task-workspace.ps1 and MCP lifecycle commands. Test concurrent task copies, independent mutable data, comparison, suspension and cleanup without following junctions.
- [x] Add mcp/regression.mjs. Register only reviewed test sources, bind to exact code and local copy, plan using build dependencies and current references, run selected classes through run-tests.ps1. Verify revoke, source changes, empty sets, scope and failures.

## 3 — Investigation and review

- [x] Collect scoped runtime evidence and inspect extensions. Test static versus observed results, data minimization, cleanup and interruption. Check the Microsoft debugging boundary.
- [x] Read selected TFVC revisions and identify excluded prerequisites without mutating the receiving branch. Test deleted, supplied and ambiguous symbols.
- [x] Trace work items through TFVC changes, builds, artifacts and deployment evidence. Test incomplete, rolled back and unconfirmed chains.
- [x] Trace entry points through privileges, duties and roles. Compare isolated test-user observations without changing accounts. Verify configuration and X++ alternatives.
- [x] Read work item evidence safely, record reproduction steps, distinguish causes and verify regression before proposing a preview. Test missing evidence and non-code causes.

## Validation

- [x] Run `C:\D365\tools\node24\node.exe --test tests/*.test.mjs` and each tests/*.ps1 with Windows PowerShell -NoProfile -ExecutionPolicy Bypass -File. All 76 Node tests and all 25 PowerShell scripts passed. Checked git diff --check and both manifests. Claude validation passed with warnings.
- [x] Update README.md, docs/index.html, docs/setup.md, docs/roadmap.md, docs/how-it-works.md and all three shared SKILL.md files. Record measurements and operational guidance.

## Local runs

- [x] On Dynamics 10.0.45, compile two custom packages, create a new isolated SQL database, synchronize and run the approved synthetic fixture.
- [x] Record an entry predicate, verify exact source restoration, reproduce a named failure, restore the rule and require a successful full suite on a different build.
- [x] Compile a second model in an allowed package and verify that an error in the second model is detected. Clean up the two temporary task copies and check that SQL objects are gone.
- [x] Validate adoption of a 1.6.0 database with a disposable SQL Server database. Simulate loss of the local process before and after the ownership write. Verify the data, SID mapping and original configuration.
- [x] Exercise helper changes, memory pressure with either slot still occupied, delayed gated visibility and restart in a separate PowerShell process. Recheck the standard gated case against the original version.
- [x] Upgrade isolated Codex and Claude installations to 1.7.0. Start the installed MCP entries and verify tool discovery and read-only calls.
- [x] Resume a saved Codex thread after upgrading and compare its MCP server version and tools with a new thread.
