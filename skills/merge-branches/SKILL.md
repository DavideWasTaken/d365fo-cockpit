---
name: merge-branches
description: Move X++ changes between the Azure DevOps branches of a Dynamics 365 F&O client, for example from development to UAT, or bring a hotfix back. Use it when the user wants to merge, promote or port a work item or changeset to another branch, or asks what is not in UAT yet.
---

# Merge between branches

A merge runs on a separate local working copy of the receiving branch, for example `Contoso-UAT` for `Contoso`. Always build and run the applicable automated checks. The user decides whether to repeat the UI test, then approves the check-in separately.

For a comparison alone, follow the local branch comparison in `d365-setup`. A request to diagnose a difference or list candidates authorizes no merge or check-in. Only add a working copy when the user asks for it or confirms that they handle merges into that branch.

## 1. Open the receiving branch

1. If the receiving branch is missing, follow the working copy steps in `d365-setup`. If the user has not said who handles these merges, ask before adding a branch for that purpose.
2. `open_client` with the receiving branch. A conversation can move between the branches of the same client. Finish or tell the user about unbuilt changes before leaving one.

To bring a hotfix back from UAT to development, open the development branch and give `from` with the UAT branch.

## 2. Choose

1. `merge` with `list`, and with `workItem` if the user named one. Show changeset, author, comment and work item.
2. The user chooses the changesets. Never add one by yourself, not even one that looks needed: say why it looks needed and ask.

## 3. Merge

1. `merge` with `apply` and the chosen changesets. If it says that others sit between them on the same file, explain it and ask: include those too, or go one check-in at a time.
2. For each `CHECK` line, tell the user that an older change of the same file stays behind, and look at whether the merged code depends on it.
3. For each `CONFLICT`:
   - read the file here, the file of the other branch and what changed there
   - if both intentions fit together, propose the combined code. If they exclude each other, show both in plain words and ask which one wins
   - after the user's answer, edit the file here so it holds the final code, then `merge` with `resolved` and the file. Use `takeSource` only when the user wants the file of the other branch as it is, which drops what this branch had
   - never keep one side silently

`undo` discards the merge and every other pending change of this branch: ask first.

## 4. Build, test, check in

Only the primary profile accepts ordinary check-ins. On a secondary copy all pending items must carry the TFVC `Merge` flag. If there are unrelated edits, report them and stop. Never discard changes to make the check pass.

1. `build_and_test`. A failure often means that a changeset left behind is needed: name it, and ask. Do not write new code into this branch to make it compile, unless the user agrees.
2. After a successful build and automated checks, ask once per merge in the user's language, unless they already chose for this merge. “Would you like to retest the UI on the local copy of the receiving branch or go straight to the check-in preview?” Wait for the answer before starting Dynamics. This applies in both directions, including a hotfix merged back to the primary branch.
   - **Retest the UI.** Follow steps 5–7 of `xpp-change` on the receiving copy. Report any failure or blocker before proceeding.
   - **Go to the preview.** Leave Dynamics closed. Report that the local UI test was skipped and mention earlier testing only if confirmed by the user.
3. Follow step 8 of `xpp-change` without `files`. The files of a merge always go together. Confirm the receiving branch, work item, action and changeset comment. Follow the team's comment convention. Show the proposed Discussion entry, one line per file, resolved conflicts, changes left behind and test results. Both paths require separate approval of the preview before sending.

If TFVC queues a gated shelveset, report validation as pending and call `progress` while Cockpit follows the matching build. Verify the final changeset on the receiving branch, work item link, Discussion entry and state. If the server refuses or the outcome is unclear, report the message and any unverified steps. Stop without resubmitting or bypassing a policy. Leave local pending changes for review. Deployment is separate. After a successful merge check-in, reopen the primary working copy for development.
