# Setup, step by step

The plugin does all this from a conversation: see the [README](../README.md#install-it). These are the same steps by hand.

In Codex, open **Settings > Hooks** or use `/hooks` in the CLI. Review the four [Cockpit hooks](https://developers.openai.com/codex/hooks/#review-and-trust-hooks) after installation or an upgrade. Codex skips a changed hook until you trust its new definition. Check the source and command for each entry before trusting it.

Open the receiving copy with `open_client` before requesting a preview. Check the exact request for check-in, merge apply or undo, task removal, regression enrollment and trial apply or removal. To proceed, reply in that conversation with only the displayed `APPROVE` phrase and its eight digits or letters. The assistant repeats the same request, including the check-in code when sending. A refusal, another session or a new server process cannot unlock it. If the hook cannot read the response, the operation stays blocked.

### Upgrade an existing copy

Installing Cockpit 1.7.0 leaves Dynamics source, configuration and databases in place. Finish running jobs before switching plugin versions. Use the same plugin version in every host working on a copy so that they share the same locks and ownership checks.

In Codex, restart the app after the update. You can reopen an existing conversation for that client. Check that `task_workspace` and `task_session` are available, then call `open_client` for the intended copy. For a [saved task](development.md#save-and-resume), resume its checkpoint and compare the current files before editing. Request a fresh preview for any operation that requires approval.

1. Finish or verify outstanding TFVC operations first. Back up any local test database you need to keep. Preserve `run\database-ready` and the existing runtime configuration.
2. Run `prepare_client` on each working copy. A new complete build establishes source digests, output checks and a build ID. Legacy stamps alone no longer qualify. On a working database the first synchronization checks the previous name, runtime paths, unique client and login mapping before adopting it. A collision, foreign marker or ambiguous login stops migration. Have a database administrator establish ownership before proceeding. Never resolve a collision by deleting a database or copying an identity file.
3. Keep `database.json` in its original client directory. New databases have independent UUID names. The SQL extended property and login SIDs must match. A moved or copied folder needs manual verification. Check `open_client` again after synchronization to refresh SQL access.
4. See [development tasks](development.md) to create a detached workspace, review a regression for that copy and save progress. There is no new service to install.

If synchronization stops, keep `database.json` and the runtime folder in place. A missing `database-ready` file cannot authorize database recreation. A verified database is reused. If the database was restored but its ownership marker was never written, stop for manual ownership verification. If a reviewed test uses local helpers, review the [dependency list](development.md#approved-regressions) and approve again when prompted.

Run the commands in PowerShell, from the repository folder. At any point, `.\scripts\check-setup.ps1` lists what is ready and what is missing. Use `-LocalOnly` to skip Azure DevOps requests.

**1. Install the tools.** SQL Server hosts the local test databases. It listens on this PC only and starts on demand. The installer sets `max server memory` to 4096 MB and enables the Dynamics test runner to use one database per client. Read the licenses of SQL Server 2022 Developer and ODBC Driver 17 first.

```powershell
.\scripts\install-tools.ps1
.\scripts\install-sql.ps1 -AcceptLicenses
```

Cockpit first tries to start `MSSQLSERVER` as the current Windows user. If Windows denies access, Cockpit requests administrator approval. For unattended development, an administrator can grant the developer [SERVICE_START](https://learn.microsoft.com/en-us/windows/win32/services/service-security-and-access-rights) on that service alone. Cockpit leaves service permissions and the startup mode unchanged.

**2. Add a Dynamics version, once.** Match the exact release used by the client's build. Download the following files from the LCS Shared asset library into one folder. Keep the same PowerShell session for the steps that reuse `$version`.

| Files | Used for |
|---|---|
| Five NuGet packages: `Platform.CompilerPackage`, `Platform.DevALM.BuildXpp`, and `Application1`, `Application2`, `ApplicationSuite` (each `.DevALM.BuildXpp`) | Building |
| Application package, `FinanceAndOperations_*_Application.zip` | Standard X++ source, and the programs that run Dynamics |
| `Microsoft Dynamics 365 Finance + Operations (on-premises), Version <version> Empty Data.zip`, asset type **Model** | Each test database starts with the license, configuration and roles, without business data. Supply a single matching archive. If it is unavailable, supply only the latest earlier one and verify database synchronization. |

```powershell
$version = Read-Host 'Dynamics release number'
$folder = Read-Host 'Folder containing the downloaded files'
.\scripts\add-version.ps1 -Version $version -From $folder
```

For exact "where is it used" results, build the compiler's cross-reference index once per release. This takes one to two hours in the background and about 12 GB of free memory. You can interrupt it and resume later. Until it finishes, name-based searches can miss callers or include unrelated methods. If a client was prepared before the index finished, open it and call `refresh_references` or run `prepare-references.ps1 -Client Contoso` with that client's name.

```powershell
.\scripts\prepare-references.ps1 -Version $version
```

**3. Try it with a fictitious client.** [DemoA](../examples) runs locally without an Azure DevOps connection.

```powershell
.\scripts\new-client.ps1 -Name DemoA -Version $version -Packages DemoBase,DemoExt
Copy-Item .\examples\DemoA\Metadata\* C:\D365\clients\DemoA\src\Metadata -Recurse
.\scripts\prepare-client.ps1 -Client DemoA
```

`prepare-client.ps1` builds the packages, creates and synchronizes the local database and prepares the X++ index. The first synchronization checks every table and view. Later runs can update just the affected objects.

This standalone copy has no TFVC history or task baseline from which to select changed tests. Review the [DemoA fixture](../examples/DemoA/Metadata/DemoExt/DemoExt/AxClass/DemoRiskFixture.xml) and [test class](../examples/DemoA/Metadata/DemoExt/DemoExt/AxClass/DemoRiskServiceTest.xml), then run the class explicitly.

```powershell
.\scripts\run-tests.ps1 -Client DemoA -Tests DemoRiskServiceTest
```

Check that all four test methods pass. To include this class in future checks, [approve it as a regression](development.md#approved-regressions) on this copy.

**4. Add a real client**, once it is authorized. Third-party packages are built too, but nobody can change them from here.

Use an existing TFVC repository. If the project needs a new one, ask the administrator to check the [TFVC repository creation setting](https://learn.microsoft.com/en-us/azure/devops/release-notes/roadmap/2024/no-tfvc-in-new-projects) at organization and project level. Existing repositories are unaffected by this setting.

For Azure DevOps Services, install [Azure CLI for Windows](https://learn.microsoft.com/cli/azure/install-azure-cli-windows) with `winget install --exact --id Microsoft.AzureCLI` or extract Microsoft's x64 ZIP under `C:\D365\tools\azure-cli` so it contains `bin\az.cmd`. Use a current release that supports `az login --skip-subscription-discovery`. The organization must allow Microsoft Entra sign-in through Azure CLI in a browser. No Azure subscription is required.

```powershell
.\scripts\new-client.ps1 -Name Contoso -Version $version -Collection https://dev.azure.com/contoso
.\scripts\sign-in.ps1 -Client Contoso
.\scripts\browse-source.ps1 -Client Contoso -Path '$/ERP'
.\scripts\get-latest.ps1 -Client Contoso -Branch '$/ERP/Trunk/Main' -Preview
.\scripts\check-client-version.ps1 -Client Contoso
.\scripts\get-latest.ps1 -Client Contoso
.\scripts\set-packages.ps1 -Client Contoso
.\scripts\set-packages.ps1 -Client Contoso -Packages ContosoBase,ContosoExt,IsvTool -ReadOnly IsvTool
.\scripts\prepare-client.ps1 -Client Contoso
```

The first `get-latest.ps1` creates a private workspace named `cockpit-Contoso` on the server, which its administrators can see. `set-packages.ps1` without packages lists what the source contains.

### Verify the build before choosing a version

After the branch is linked, run `check_client_version` or the PowerShell command above. Compare the date and branch of the last successful build with the intended development target. The check reads the versions of the compiler, platform and three application packages from NuGet logs and compares them with the local packages. It leaves the client configuration unchanged.

A branch can have several pipelines. A recent UAT build may use a different release from the scheduled development build. If the branch is missing, the log is unavailable or the last run is old, confirm the intended target with the team. A successful build alone cannot establish the version deployed to production.

### Follow preparation

Use `progress` while `prepare_client` runs. The phase count reflects whether a runtime is installed. The package count covers the current build, so an incremental run can have fewer packages than the client configuration.

During indexing, Cockpit checks the package descriptors against the index. It retries missing models individually, including those that contain only extensions. It also checks tiles, label file definitions and assembly references in models that were only partly indexed. This includes read-only packages and leaves the translation files alone.

If indexing stops before verification finishes, Cockpit marks that copy's index as incomplete. Correct the reported error and run `prepare_client` again. The copy becomes available after verification succeeds. Preparing another branch keeps your current X++ session open, even if preparation fails.

With the compiler index installed, `find_references` shows matching client references before the general results. The extra section counts uses in the configured packages, including read-only ones, before limiting the sample to the requested number of rows (default 50, maximum 500). Code and metadata uses can appear in both sections. Do not add the two counts together. The original search still works when the compiler index is unavailable.

### After a code change

Ordinary builds leave the cross-reference database in place. Before reporting current results, Cockpit checks source content, selected packages, the Dynamics version, nonempty package DLLs, fingerprints, reference exports and the combined database. This includes external edits that preserve file size and modification time. Rebuild and prepare the runtime before sync when running the scripts by hand.

If `find_references` warns that results are out of date, finish the build first if requested. Run `refresh_references` for the open client, wait for `progress` if needed and repeat the lookup. The compiler processes only packages whose fingerprints changed or whose exports are missing. Each fingerprint includes its reachable dependencies. Missing dependency information expands the comparison to all inputs. The tool combines client exports with the existing standard database.

For best practice checks, the build copies missing static metadata from the matching Dynamics runtime into the client's build output. Runtime preparation also follows dependencies between binary packages. It reads `ModuleReferences` from the source descriptors and from `*_ModelInfo.md` files in the build copy. Keep binary-only packages out of the list of packages to compile.

### Manage the Azure DevOps connection

Sign in once per client, including clients set up before this feature. Use the account for that organization in Microsoft's browser window. Cockpit verifies the Azure DevOps identity and TFVC read access before saving the association. Only use `.\scripts\sign-in.ps1 -Client Contoso -SwitchAccount` or `switchAccount: true` in the MCP to deliberately change accounts. A failed attempt leaves the previous profile active.

The profile lives under `%LOCALAPPDATA%\D365FO-Cockpit\AzureDevOps` for the current Windows user. Each client has its own Azure CLI configuration directory, even when two clients share an organization. Branches of the same client share the profile. The local `account.json` identifies the organization, tenant, account and active profile. Azure CLI manages its [encrypted MSAL cache on Windows](https://learn.microsoft.com/cli/azure/msal-based-azure-cli). Keep this directory private. Cockpit leaves your default Azure CLI configuration alone.

The MCP `status` tool attempts silent renewal, checks the saved identity and reads the configured TFVC branch, or the root until you choose a branch. It never prompts. Read access alone does not establish check-in rights. Use `localOnly: true` to check just the PC. If Microsoft requires another sign-in or MFA, only the affected client needs attention.

If you see `CHECK`, you can still work locally. For an authentication error, use `sign_in_azure_devops` for the affected client and repeat `status`. For a permissions error, verify the account and its access to the branch. A network failure leaves access unverified.

### Add a second branch

Keep just the development branch unless you want to [compare DEV and UAT](how-it-works.md#compare-dev-and-uat) or merge changes. A second working copy shares the client's sign-in and starts with the same Dynamics version and packages. It has its own source, build, X++ index and local test database.

The primary client's `tfvc.branch` in `client.json` sets the ordinary check-in destination. `add_branch` records the primary profile in `branchOf` and its TFVC path in `tfvc.mergeFrom`. Cockpit uses the saved relationship regardless of branch names. Switching copies changes the active workspace and leaves the ordinary check-in destination in place.

The first preview registers the private TFVC workspace `cockpit-Contoso-UAT` on Azure DevOps. Administrators can see it. Review the preview and [check the build](#verify-the-build-before-choosing-a-version) before downloading the source.

```powershell
.\scripts\add-branch.ps1 -Client Contoso -Name UAT -Branch '$/ERP/Trunk/UAT'
.\scripts\get-latest.ps1 -Client Contoso-UAT -Preview
.\scripts\check-client-version.ps1 -Client Contoso-UAT
.\scripts\get-latest.ps1 -Client Contoso-UAT
.\scripts\prepare-client.ps1 -Client Contoso-UAT
```

These steps leave both branches unchanged on the server. To see which changesets could explain a difference, run `.\scripts\merge.ps1 -Client Contoso-UAT -Action List`. This only lists candidates. It applies no changes and performs no check-in.

### Choose the checks for a merge

Choose a [merge mode](how-it-works.md#merge-modes) once per merge, before the local build. Ask for Quick to skip the local build, database sync, SysTest and UI test. Standard runs the local build and automated checks. Full adds a local UI test.

When using the tools directly, complete the checks for your mode before requesting the preview. Pass `mergeMode` (`quick`, `standard` or `full`) to `check_in`, or use `-MergeMode Quick`, `-MergeMode Standard` or `-MergeMode Full` with `check-in.ps1`. Use the same mode for preview and submission. Changing modes requires a new preview and approval. Omit the option for ordinary edits. Without it, the usual local build and test requirements apply.

Select the changesets and submit all files of the resulting merge together. Omit `files` or `-Files`. During preview and again before sending, Cockpit checks that every pending item carries the TFVC `Merge` flag. This applies to all secondary copies and to all three modes on the primary branch, including hotfixes. Unrelated edits and unresolved conflicts block submission. A resolved file can carry both `Merge` and `Edit`, so review its diff too. Azure DevOps still enforces its permissions and [gated check-in](#gated-check-ins) policies.

Quick marks the local checks as skipped. You cannot combine it with `testsNotPassed` or `-TestsNotPassed`. The local build, database and compiler references may still reflect the previous code. Before testing or debugging locally, bring the receiving copy up to date, run `build_and_test` and [refresh references if needed](#after-a-code-change).

## Gated check-ins

If TFVC submits a shelveset for validation, the check-in is pending. Cockpit matches the build to that shelveset and waits. Call `progress` while the job is running. After validation succeeds, Cockpit verifies the changeset on the receiving branch before updating the [work item and Discussion](how-it-works.md#check-in-and-discussion).

After interruption use `resume_check_in` on that copy, or `.\scripts\resume-check-in.ps1 -Client Contoso`. If no identifier can be verified, do not resubmit. Check the build, final changeset, work item link, Discussion and state separately in Azure DevOps. Preserve the journal until the outcome has been established. A confirmed manual resolution may require archiving `check-in-pending.json` outside the working copy. Cockpit leaves local pending changes in place for review.

## Dynamics in the browser

Optional: builds and tests do not need it. Microsoft's own web site runs in IIS Express, with the client's build and the client's database, and refuses connections from any other computer.

**Once per PC**, register an application in Microsoft Entra, in *your own* company and never in a client's:

1. In the [Entra admin center](https://entra.microsoft.com), App registrations, New registration: any name, accounts of this organization only.
2. Add a *Web* redirect address of the form `https://localhost:<port>/` for each working copy, including each branch you open in the browser. Add 41300 to the copy's MCP port, so 3002 becomes 44302. `start-dynamics.ps1` prints the address.
3. Write the identifiers and your user in `C:\D365\sign-in.json`. There is no secret to create.

```json
{ "tenant": "<directory id>", "application": "<application id>", "user": "you@company.com" }
```

Then, for any client:

```powershell
.\scripts\start-dynamics.ps1 -Client DemoA
.\scripts\start-dynamics.ps1 -Client DemoA -Stop
```

The first time, Windows asks for administrator rights twice: for a local certificate and for the performance counters Dynamics expects. Your user becomes the administrator of the client's local database. Run the command again after a build, because the site loads the code when it starts. Several clients can be open at the same time, with about 1.5 to 2 GB of memory each.

The database starts empty, so a form may ask for basic data, such as a currency, before it saves.

## Update a client to a new Dynamics version

Repeat step 2 for the new version. Use the resulting `$version` to try the update on a copy of the client. The copy shares the original client's browser address, so open only one at a time.

```powershell
.\scripts\try-version.ps1 -Client Contoso -Version $version
$copy = "Contoso-$($version.Replace('.', '-'))"
.\scripts\prepare-client.ps1 -Client $copy
```

Fix any build or test failures in the trial. When the client moves to the new Dynamics release, open the original client, preserve any local test data you need and obtain approval. **Applying a Dynamics trial removes the original local test database at apply time.** Cockpit checks the owner, current version and presence of the target version's empty database backup. This backup contains no local test data. After applying, prepare the client again.

```powershell
.\scripts\try-version.ps1 -Client Contoso -Version $version -Apply
.\scripts\prepare-client.ps1 -Client Contoso
```

Once you are done with the trial, remove its copy. You can also remove the old version if no client needs it.

```powershell
.\scripts\try-version.ps1 -Client Contoso -Version $version -Remove
$oldVersion = Read-Host 'Old Dynamics release number to remove'
.\scripts\remove-version.ps1 -Version $oldVersion
```

`remove-version.ps1` refuses while a client uses the version. `-Client Contoso` removes it from one client only, and `-AllClients` from all of them. The source is never touched.
