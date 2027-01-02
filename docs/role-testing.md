# Comparing a form control across local roles

Use **role_diagnostics** to follow a menu item through the local security metadata and compare outcomes reported by two testers. The tool reads the selected client packages and the installed version's standard metadata. It does not sign in, impersonate a user, write to SQL, assign roles or change administrator access.

## Find the entry point

Open the working copy. Give the tool AOT names. Look up the button's menu item with the X++ tools first. An action button can point at a different menu item from the display menu item used to open the form.

~~~json
{
  "menuItem": "OpenOrders",
  "role": "OrderClerk",
  "otherRole": "WarehouseWorker",
  "form": "Orders",
  "control": "ShowDetails"
}
~~~

These are fictitious names. For a display menu item the tool can infer the target form from its Object property. For an action or output, supply the form explicitly. The PowerShell equivalent takes the working copy as an extra argument.

~~~powershell
.\scripts\role-diagnostics.ps1 -Client DemoA -MenuItem OpenOrders -Role OrderClerk -OtherRole WarehouseWorker -Form Orders -Control ShowDetails
~~~

- **STATIC** shows paths through roles, duties, extensions, privileges and typed entry points. A path can include an explicit deny. Forms and their extensions can also contribute properties such as Visible, NeededPermission or ConfigurationKey. Method names are leads from a text search in the form and selected client classes. A lead does not establish that the method ran.
- **UNKNOWN** applies when a reference is missing, unrecognized or ambiguous. Missing metadata alone cannot prove denial. [Microsoft's role-based security model](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/dev-itpro/sysadmin/role-based-security) allows multiple roles, inherited duties and privileges assigned directly to a role. Effective access can also depend on changes published through Security configuration and organization assignments.
- **REPORTED** compares the supplied local observations. The script does not read the user's browser or verify which account produced the observation.

## Reproduce locally

1. Use **task_workspace** to create a detached task. Run **prepare_client**, open that copy, and verify its version and branch of origin. Register the copy's own localhost redirect as described in [setup](setup.md#dynamics-in-the-browser). Use **dynamics** to start its site. Check that the address belongs to the task.
2. Keep the existing administrator signed in. Use a separate browser profile for each preconfigured non-administrator account in the development tenant. The test accounts must already be authorized for the app, present in the isolated local database and assigned the intended roles and organizations. See [Microsoft's user prerequisites](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/fin-ops/sysadmin/create-new-users). If a test identity or access is unavailable, report the missing prerequisite. Never substitute a production user, change the administrator mapping or edit permissions to force an outcome.
3. Have each tester sign in through Microsoft. Compare the same synthetic record, company, transaction state, navigation path, form and control. Align feature flags, configuration keys, saved views and personalization. Verify the complete effective role sets. An administrator supplies a useful baseline but has exceptional permissions.
4. Call **role_diagnostics** again on the active task with the same arguments plus **observed** and **otherObserved**. Each takes **Visible**, **Hidden** or **Disabled**. Visible means shown and enabled for this comparison. Supply no user names, credentials or business data.
5. For a difference, inspect the effective permissions before proposing a role change. Where available, [Security diagnostics for task recordings](https://learn.microsoft.com/en-us/dynamics365/fin-ops-core/fin-ops/sysadmin/security-diagstics-task-recordings) can show missing display menu item permissions. Action and output menu items are excluded from that report. Leave role assignment and permission controls unchanged.
6. If entry point permissions agree, compare feature and configuration settings and inspect the indicated X++ conditions with runtime evidence. A matched permission path does not guarantee visibility. If the context differs or evidence is incomplete, report the cause as unknown.

The automated tests use fictitious XML and reported outcomes. Real multi-user sign-in, runtime permission evaluation and control behavior require validation on an isolated local site.
