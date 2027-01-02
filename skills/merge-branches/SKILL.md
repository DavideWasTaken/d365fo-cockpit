---
name: merge-branches
description: Move X++ changes between the Azure DevOps branches of a Dynamics 365 F&O client, for example from development to UAT, or bring a hotfix back. Use it when the user wants to merge, promote or port a work item or changeset to another branch, or asks what is not in UAT yet.
---

# Merge between branches

A merge runs on the receiving working copy, for example `Contoso-UAT` for `Contoso`. The user chooses the local checks for each merge before any build and approves the check-in separately.

In Codex, apply, undo and check-in each require a separate reply. Show the proposed changes, impact and exact `APPROVE` phrase returned with that preview. Wait for the user to send the phrase in this conversation. Repeat the same operation only after approval. Include the check-in code only on the final send.

For a comparison alone, follow the local branch comparison in `d365-setup`. A request to diagnose a difference or list candidates authorizes no merge or check-in. Only add a working copy when the user asks for it or confirms that they handle merges into that branch.

## 1. Open the receiving branch

1. If the receiving branch is missing, follow the working copy steps in `d365-setup`. If the user has not said who handles these merges, ask before adding a branch for that purpose.
2. `open_client` with the receiving branch. A conversation can move between the branches of the same client. Finish or tell the user about unbuilt changes before leaving one.

To bring a hotfix back from UAT to development, open the development branch and give `from` with the UAT branch.

## 2. Choose

1. `merge` with `list`, and with `workItem` if the user named one. Show changeset, author, comment and work item.
2. The user chooses the changesets. Never add one by yourself, not even one that looks needed: say why it looks needed and ask.
3. Use `plan_merge` on the receiving copy with the complete selection and the same source branch. Inspect the pinned target and excluded candidates. Distinguish confirmed symbol dependencies, possible matches and unknowns. Explain additional files and repeat the plan if the user changes the selection. Get approval for the exact selection before apply, in every mode.

## 3. Merge

1. `merge` with `apply` and the chosen changesets. If it says that others sit between them on the same file, explain it and ask: include those too, or go one check-in at a time.
2. For each `CHECK` line, tell the user that an older change of the same file stays behind, and look at whether the merged code depends on it.
3. For each `CONFLICT`:
   - read the file here, the file of the other branch and what changed there
   - if both intentions fit together, propose the combined code. If they exclude each other, show both in plain words and ask which one wins
   - after the user's answer, edit the file here so it holds the final code, then `merge` with `resolved` and the file. Use `takeSource` only when the user wants the file of the other branch as it is, which drops what this branch had
   - never keep one side silently

`undo` discards the merge after explicit approval. It refuses unrelated pending edits. Preserve those files and report them.

## 4. Choose the local checks once per merge

All pending items must carry the TFVC `Merge` flag, including when merging a hotfix back to the primary branch. Report unrelated edits and stop. Never discard changes to make the check pass.

After reviewing dependencies and resolving conflicts, **before building**, ask one question in the user's language. “Which checks do you want for this merge? Quick skips local checks, Standard builds and runs automated checks, Full also repeats the UI test.” Wait for the choice. If the user already chose for this merge, follow it without asking again. Translate the options naturally, for example Rapido, Standard and Completo in Italian.

- **Quick** (`quick`). Only on explicit request, including a request to skip the local build. Go straight to the preview. Skip `build_and_test`, database sync, SysTest, compiler reference refresh and UI testing. Leave the local build and test markers intact. Never use `testsNotPassed` for Quick.
- **Standard** (`standard`). Run `build_and_test` on the receiving copy. Leave Dynamics closed.
- **Full** (`full`). Run the Standard checks. Once green, follow steps 5–7 of `xpp-change` on the receiving copy for the UI test. Report any blocker or failure before proceeding.

If conflicts required manual edits or a dependency is uncertain, explain the risk and recommend Standard. Prior testing elsewhere or a request to skip just the UI does not authorize skipping the build. Never switch to Quick to get past a failed check. Report failures, identify any missing changesets and ask before adding code or changesets. Do not carry a choice into another merge.

For Standard and Full, report approved regressions separately from changed tests. Confirm that stale references are refreshed before relying on them. After interruption inspect `task_session` and pending conflicts. Never repeat apply to discover whether it succeeded.

## 5. Preview and check in

Follow step 8 of `xpp-change` without `files`. Pass the selected `mergeMode` to `check_in` **both** for the preview and for the approved submission. Use the team's comment convention. Show the branch, work item, action, changeset comment, proposed Discussion entry, one line per file, resolved conflicts and changes left behind. Report the mode, actual results and every skipped check. Only mention earlier testing confirmed by the user.

Obtain separate approval of the preview in every mode. A different mode requires a new preview and approval. Quick leaves local binaries, database and compiler references potentially stale. Report this when relevant. Do not rebuild as part of cleanup. Before later local testing or debugging, update the working copy, run `build_and_test` and refresh references if needed.

If TFVC queues a gated shelveset, report validation as pending and call `progress` while Cockpit follows the matching build. Verify the final changeset on the receiving branch, work item link, Discussion entry and state. If the server refuses or the outcome is unclear, report the message and any unverified steps. Stop without resubmitting or bypassing a policy. Leave local pending changes for review. Deployment is separate. After a successful merge check-in, reopen the primary working copy for development.

For an interrupted submission, use `resume_check_in` on that receiving copy. Report unresolved evidence instead of replaying writes. Use `trace_deployment` only for a separate deployment question.
