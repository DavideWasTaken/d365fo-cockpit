---
name: xpp-change
description: Make, fix or extend X++ code or metadata in a Dynamics 365 F&O client, build it, test it on the local database and repeat until it is green, then propose the check-in. Use it for every request that changes X++ source, tables, forms, enums, labels, security or tests, to fix build errors or failing tests, and to check in.
---

# X++ change loop

Work through the steps in order. A change is finished only when step 6 is done. Step 7 needs the user's answer.

## 1. Understand

- Restate the expected behaviour as checks: input, action, expected result. Include one case that must keep working as before.
- If the request is a failing build, build first and start from the real error.
- Ask the user only when the business rule is unclear. Find technical facts yourself.

## 2. Look up

With the `d365fo` MCP server, read the objects you will touch: exact signatures, existing extensions of the same method, existing labels. If another extension already wraps the method, make sure both still work together.

## 3. Change

- Make the smallest change that satisfies the checks. Prefer Chain of Command and event handlers.
- Keep the naming already used in the package. Put every user text in a label.
- Keep the business rule in a class method that needs no database when you can, and cover it with SysTest methods, including the boundary values. Tests that need records create them: the local database holds no client data.
- When you fix a defect, write the test that shows it first.
- If the MCP server refuses a write, do not work around it. Read the reason: the package is probably read-only.

## 4. Build and fix

Run `build.ps1 -Changed` for this client. The MCP server's own check only proves that some names exist, so the build decides.

- **Build error:** read the message and the source at that line, look up the real name or signature, fix the cause, and build again.
- **Best practice warning on an object you changed:** fix it and build again. Leave warnings on other objects alone, and mention them only if they matter.
- **Never make a build pass** by removing a check, a test or someone else's code.

## 5. Test

1. Run `sync-database.ps1 -Changed` for this client. It does nothing when no table, view or type changed.
2. Run `run-tests.ps1` for this client. It runs every SysTest class in the writable packages.

- **A test fails:** find out whether the code or the test is wrong, against the checks from step 1. Fix it, and go back to step 4.
- **Never make a test pass** by weakening it or deleting it. If an existing test no longer matches the request, ask the user.
- If the client has no local database, say so in the report and go on.

Stop and report to the user, with the error, when:

- the same error survives two different fixes
- five builds or five test runs have failed
- the fix needs a business decision or a read-only package

## 6. Report

1. Go through the checks from step 1 against the final code, one by one. If one does not hold, go back to step 3.
2. Run `clean-source.ps1` for this client.
3. Tell the user, briefly:
   - what changed, with the files
   - build, best practice and test results, with the numbers the scripts printed
   - what was not tested. Forms, reports, services and batch jobs are not opened locally: list the checks to do in the client's development environment.

Never say something is tested when it was only built.

## 7. Check-in

Only for clients linked to Azure DevOps. Never start it by yourself, and never pick for the user.

1. Run `tasks.ps1` for this client, with `-Search` if the user named a topic. Then ask two things in one message: which work item, and which comment. Propose the work item that fits best, if there is one, and a comment of one line that says what changes for the business.
2. Run `check-in.ps1` with the answers, without `-Code`. It sends nothing. Show the user the files, the work item, the comment and the test result it prints.
3. Ask for a clear yes to that list. "Looks good" about the code is not a yes to the check-in.
4. After the yes, run the same command with the `-Code` it printed. If anything changed in between it refuses: show the new list and ask again.
5. Report the changeset number, and whether the work item is linked.

If the server refuses, because of a conflict, a policy or a gated build, report the message. Never bypass it.
