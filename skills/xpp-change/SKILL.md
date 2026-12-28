---
name: xpp-change
description: Make, fix or extend X++ code or metadata of a Dynamics 365 F&O client, build it, test it with SysTest and in the browser, repeat until everything passes, then propose the check-in. Use it for every request that names a client and changes X++ source, tables, forms, enums, labels, security or tests, to fix build errors or failing tests, to try a change by hand in Dynamics, and to check in.
---

# X++ change loop

The tools come from the `dynamics-365` MCP server. Work through the steps in order. A change is finished only when step 7 is done. Step 8 needs the user's answer.

For a branch merge, including edits to resolve conflicts, follow `merge-branches` first. Choose the merge mode before any local build. Ordinary development changes always require a successful build.

## 1. Open the client and understand

- Call `open_client` with the client the user named. If it says the client is not ready, follow the `d365-setup` skill first.
- Check the active branch and ordinary check-in destination in the reply. Before ordinary edits, open the primary working copy, even if the last investigation was on a secondary branch. Keep merge conflict resolution on the receiving copy.
- Restate the expected behaviour as checks: input, action, expected result. Include one case that must keep working as before. Show them to the user in a few lines and go on.
- If the request is a failing build, build first and start from the real error.
- Resolve technical questions from the source. Ask about unclear business rules and, only when creating an object, naming choices the model does not settle.

## 2. Look up

Read the objects you will touch with the X++ tools (`search`, `get_object_info`, `find_references`, `extension_info`): exact signatures, existing extensions of the same method, existing labels. Before you change something that exists, read all its uses with `find_references`: they are what the change can break. Before you write something new, `search` the client's own models for a class, method or label that already does it, and reuse it. If another extension already wraps the method, make sure both still work together.

If `find_references` reports stale results after a successful build, call `refresh_references` for the open client, wait for it to finish and repeat the lookup. If a build is pending, follow the build step first. If exact references are unavailable, tell the user what remains unverified. Do not treat a missing match in a stale or name-based search as proof there are no callers.

### Choose the target and its naming rules

Select the writable model that already owns this feature or extends the same object. Otherwise choose the one whose dependencies fit. Tell the user which model you chose. If it differs from the active model in `open_client`, call `model_naming` with its exact `modelName` before `prepare`.

- Read the examples in the naming report and inspect similar objects in the selected model. Reuse an existing extension when it fits. Respect saved user choices and leave existing names alone.
- For a new object use the model's `prefix`. For metadata extensions use `element`. For X++ extension classes use the rule for the target type (`table`, `form` or `class`). For data sources and controls look up matching examples separately.
- If the needed rule is undecided, show a concrete example using the intended object and ask the user which convention to use. For an empty model, ask only for what the first creation needs. Never prompt for naming on a read, a build or an edit to an existing object.
- Save only the user's explicit choices with `model_naming`. Use `{0}` for the base name in formats. After a change of model or rules, run `prepare` again for a fresh token. Give the same `modelName` to the writer. Use `model` for `labels`.

## 3. Change

- Make the smallest change that satisfies the checks. Prefer Chain of Command and event handlers.
- Call `prepare` first, with the object you extend: it returns the existing extensions, the tests that cover it and the `groundingToken` that writing an extension requires.
- Write with `d365fo_file`, `generate_object` and `labels`. A direct edit works only below the client's `src` folder: call `update_symbol_index` with the `model` after it, and never change source with a shell command: only edits are checked and remembered for the build.
- Put every user text in a label. Reuse labels and follow the label files of the feature you are changing.
- Keep the business rule in a class method that needs no database when you can, and cover it with SysTest methods, including the boundary values.
- When you fix a defect, write the test that shows it first.
- If a write is refused, do not work around it. Read the reason: the package is probably read-only.

## 4. Build and test

Call `build_and_test`. It builds what changed, updates the local database and runs the SysTest classes that this change adds or edits. The ones already in the client's Azure DevOps are left alone, because they expect the client's data. The check inside `d365fo_file` only proves that some names exist, so the build decides.

- **Build error:** read the message and the source at that line, look up the real name or signature, fix the cause, and run it again.
- **Best practice warning on an object you changed:** fix it. Leave warnings on other objects alone, and mention them only if they matter.
- **A test fails:** find out whether the code or the test is wrong, against the checks from step 1.
- **Never make it pass** by removing a check, weakening a test or deleting someone else's code. If an existing test no longer matches the request, ask the user.

## 5. Try it in the browser

For a branch merge, only Full includes this step. Follow the mode already chosen in `merge-branches` without asking a second UI question.

For ordinary development, create the records the change needs and use it as a user would. Skip this step only for logic that no form shows or starts, and say so in the report. Only after step 4 is green. Without a change there is nothing to try: do not create test classes or records just to set up or open a client.

1. Call `dynamics` with `open`. It returns the address. After every new build call it again.
2. Use the browser tools you have, in a new tab: Claude in Chrome (`mcp__claude-in-chrome__*`, in a terminal it needs `claude --chrome`), or the browser of Codex. If there are none, give the user the steps to do by hand, and go on without claiming the result.
3. If a sign-in page appears, stop and ask the user to sign in. Never type a password, and never accept a consent for them.
4. Create the records the checks need (see step 6), then go through the checks from step 1 as a user would: open the form, type, press the buttons, read the message, save, reopen the record. Take a screenshot at each result.
5. If something is wrong, go back to step 3.

If another client's site is open, `dynamics` says so: ask the user before closing it.

A missing currency, group or similar on the empty database is setup, not a defect: create what the form asks for and go on.

## 6. Test data

Each client has one local database, for SysTest and for the browser. It holds no client data, and nobody cleans it. So every try creates its own records, with new codes, for example `T` and the time (`T1542`), and never relies on records left by an earlier one. Create them through the forms or X++. `axdb_sql` only reads: use it to check what the code really saved. Never copy real customer data into it.

## When to stop

Stop and report to the user, with the error, when:

- the same error survives two different fixes
- five builds or five test runs have failed, or the same browser check failed three times
- the fix needs a business decision or a read-only package

## 7. Report

Go through the checks from step 1 against the final code, one by one. If one does not hold, go back to step 3. Then tell the user, briefly:

- what changed, with the files
- build, best practice and SysTest results, with the numbers the tools printed
- the browser checks, each with its result and screenshot
- what was not tested. Reports, batch jobs, integrations, file upload and export are not checked locally: list what to try in the client's test environment

Never say something is tested when it was only built.

## 8. Check-in

Only for clients linked to Azure DevOps. Never start it by yourself, and never pick for the user. Confirm the active working copy before preview and again before sending. If the branch changes, stop and get a new preview and approval for the intended target. Secondary copies accept only whole TFVC merges through the `merge-branches` workflow.

For merges in either direction, omit `files` and use the same `mergeMode` (`quick`, `standard` or `full`) on both calls. Show the mode and skipped checks in the preview. All merge files go together. For ordinary edits omit `mergeMode` and supply the files as described below.

1. Call `work_items`, with `search` if the user named a topic. Confirm the work item, action and changeset comment together. Both actions link the changeset and post in Discussion. Associate keeps the current state. Resolve changes it according to the work item process. Propose the best matching item and a one-line comment that says what changes for the business.
2. Call `check_in` with the answers, without `code`. It sends nothing.
   - For ordinary edits, list every file of this change in `files`, including labels and tests. Report any excluded files. They stay pending and were part of the local checks. If an excluded file belongs to this change, include it and preview again.
   - If tests failed, investigate first. If they cannot pass here, explain why. Use `testsNotPassed` only on explicit request. Quick skips local checks and never takes that flag.
3. Read `check-in.diff`, whose path is in the answer, then show the user this summary, written from the differences and not from memory:
   - the exact destination branch from the preview
   - one line per file: its name, new, changed or deleted, and what changes in it in plain words
   - the work item, action, effect on its state, changeset comment and test result
   - the proposed Discussion entry, `Associated with changeset <id>: <comment>` or `Resolved with changeset <id>: <comment>`. Cockpit uses the final ID and server comment, including `***NO_CI***` if present.
   - which files are test classes. Only ordinary check-ins allow a file selection.

   If every line differs, check for unwanted line ending changes. After correcting them, repeat the checks for the chosen workflow and generate a new preview.
4. Ask for a clear yes to that list. "Looks good" about the code is not a yes to the check-in.
5. After the yes, call `check_in` again with the same answers and the `code`. If anything changed in between it refuses: show the new summary and ask again.
6. If TFVC queues a gated shelveset, report that validation is pending. Call `progress` while the job runs. Cockpit matches the build to the shelveset and waits for success. For both direct and gated check-ins, it verifies the final changeset before linking it, commenting on the link and posting in Discussion.
7. Report the final changeset number, files sent, work item link, Discussion entry and work item state. If any step fails or is unclear, stop and say what still needs verification in Azure DevOps. Never resubmit the check-in to repair a missing link or comment.

If the server refuses because of a conflict or policy, report the message and stop. Never bypass the policy or run `tf` yourself. Leave any local pending changes for review. Move changes between branches only when the user asks, following `merge-branches`.

When the user has finished looking at the site, call `dynamics` with `close`.
