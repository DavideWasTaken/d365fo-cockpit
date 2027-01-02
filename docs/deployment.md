# Trace a fix to a deployment

Open the development or receiving copy, then ask `trace_deployment` about a work item. Supply the exact Classic release environment name and TFVC target branch. The branch defaults to the open copy. For example, use the following arguments for a fictitious release.

```json
{
  "workItem": 123,
  "environment": "Test Area",
  "targetBranch": "$/ERP/UAT",
  "definition": 12,
  "releaseDefinition": 6
}
```

The optional IDs select the build and Classic release definitions separately. The equivalent command is

```powershell
.\scripts\trace-deployment.ps1 -Client Demo -WorkItem 123 -Environment 'Test Area' -TargetBranch '$/ERP/UAT' -Definition 12 -ReleaseDefinition 6
```

## What the evidence establishes

1. Cockpit reads changesets explicitly linked to this work item in the configured project. It follows the last linked revision of each source file.
2. The latest matching [Classic deployment](https://learn.microsoft.com/en-us/rest/api/azure/devops/release/deployments/list?view=azure-devops-rest-7.1) must have succeeded. Its [release](https://learn.microsoft.com/en-us/rest/api/azure/devops/release/releases/get-release?view=azure-devops-rest-7.1) must reference a single matching TFVC build in the project. Without this link, Cockpit can still show recent build evidence.
3. Cockpit checks the build definition revision and TFVC mappings. It lists [published artifacts](https://learn.microsoft.com/en-us/rest/api/azure/devops/build/artifacts/list?view=azure-devops-rest-7.1) by name. It never follows artifact URLs, downloads packages, queues builds or deploys anything.
4. For each file, Cockpit compares the [target revision](https://learn.microsoft.com/en-us/rest/api/azure/devops/tfvc/items/get?view=azure-devops-rest-7.1) at the build changeset with the source version. It requires the same server content hash and either the original changeset or a matching [merge source and version range](https://learn.microsoft.com/en-us/rest/api/azure/devops/tfvc/changesets/get-changeset-changes?view=azure-devops-rest-7.1). Partial matches, changed content and rollback flags need review. Later changes on the branch are reported separately. If no build can be verified, the comparison uses the latest target files.
5. **UNKNOWN** means at least one link is missing or ambiguous. A successful build, a release stage or matching source alone cannot establish what runs in Dynamics.

## Report an independently observed version

Optionally place a trusted operator's or monitoring system's observation at `clients\<copy>\deployment-evidence.json`, outside `src`. Supply it only after checking the actual target environment. Do not copy the version from the build result. This example uses fictitious data.

```json
{
  "client": "Demo",
  "collection": "https://dev.azure.com/Example",
  "branch": "$/ERP/UAT",
  "environment": "Test Area",
  "deploymentId": 4,
  "releaseId": 5,
  "buildId": 88,
  "artifactName": "Package",
  "installedVersion": "1.2.3.4",
  "observedUtc": "2025-01-02T11:00:00Z"
}
```

**DEPLOYED_AS_REPORTED** is a conclusion as of `observedUtc`. The observation must follow the deployment, match the exact client, collection, branch, environment, IDs and artifact, and give the same three- or four-part version as the Azure build number. Cockpit trusts the local report. It cannot authenticate the file's author, inspect package contents, verify the live environment or rule out an out-of-band rollback after the observation.

## Limits

Azure DevOps Services needs read permissions for work items, TFVC, builds and Classic releases. The tool uses the existing account and Microsoft's release host for that organization. YAML-only deployments, external artifacts, cloaked paths, renamed or deleted files, unrecorded merge sources, cross-project changes, and builds using other numbering schemes can leave the result unknown. The report covers linked files, so it cannot establish that the work item listed every required change or that the deployed behavior is correct.

The scan stops short of a positive result at 100 returned deployment attempts, 1,000 changes per changeset, over 30 linked changesets or over 100 source files. The fallback scans the ten most recent successful builds. A missing history entry or lack of access cannot prove a fix is absent. The automated tests use offline Azure DevOps responses. Verify the pipeline's mappings, merge metadata, artifact name and version convention on an authorized test project before relying on the report.
