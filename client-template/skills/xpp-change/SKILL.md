---
name: xpp-change
description: Make, fix or extend X++ code or metadata in a Dynamics 365 F&O client, then build it and repeat until it is green. Use it for every request that changes X++ source, tables, forms, enums, labels, security or tests, and to fix build errors.
---

# X++ change loop

Work through the steps in order. A change is finished only when step 5 is done.

## 1. Understand

- Restate the expected behaviour as checks: input, action, expected result. Include one case that must keep working as before.
- If the request is a failing build, build first and start from the real error.
- Ask the user only when the business rule is unclear. Find technical facts yourself.

## 2. Look up

With the `d365fo` MCP server, read the objects you will touch: exact signatures, existing extensions of the same method, existing labels. If another extension already wraps the method, make sure both still work together.

## 3. Change

- Make the smallest change that satisfies the checks. Prefer Chain of Command and event handlers.
- Keep the naming already used in the package. Put every user text in a label.
- Keep the business rule in a class method that needs no database, and cover it with SysTest methods, including the boundary values.
- If the MCP server refuses a write, do not work around it. Read the reason: the package is probably read-only.

## 4. Build and fix

Run `build.ps1 -Changed` for this client. The MCP server's own check only proves that some names exist, so the build decides.

- **Build error:** read the message and the source at that line, look up the real name or signature, fix the cause, and build again.
- **Best practice warning on an object you changed:** fix it and build again. Leave warnings on other objects alone, and mention them only if they matter.
- **Never make a build pass** by removing a check, a test or someone else's code.

Stop and report to the user, with the error, when:

- the same error survives two different fixes
- five builds have failed
- the fix needs a business decision or a read-only package

## 5. Close

1. Go through the checks from step 1 against the final code, one by one. If one does not hold, go back to step 3.
2. Run `clean-source.ps1` for this client.
3. Report to the user:
   - what changed, with the files
   - build and best practice result
   - **what was not run.** There is no local Dynamics environment (AOS) yet, so SysTest methods, database sync and forms have not been executed. Say so plainly, and list the checks to do in the client's development environment.

Never say a change is tested when it was only built.
