# Windows Admin Center on Arc-enabled Servers PoC Kit

Created: 2026-04-27

This kit automates **Windows Admin Center (WAC) enablement** for **Azure Arc-enabled Windows servers** using **Azure Policy**. A custom `DeployIfNotExists` policy ensures every Arc-enabled Windows server in the target resource group — current and future — gets the AdminCenter extension and a HybridConnectivity endpoint, with no per-server manual setup.

It uses:
- A custom Azure Policy definition (DINE) that deploys the WAC extension + endpoint
- Azure CLI **Bash** scripts (run from Azure Cloud Shell or the Azure CLI on your workstation) to assign the policy and check status

> ⚠️ **PoC only.** Review before running. Do not run in production without change control.

## What this automates

When you open an Arc-enabled server in the Azure Portal and select **Windows Admin Center** in the left nav, the portal prompts you to attest the server's license type and to run a one-time setup before you can connect:

![Azure Portal showing the Setup button for Windows Admin Center on an Arc-enabled server](images/wac.png)

Clicking **attest to your license type** walks you through a manual attestation of your license. Clicking **Setup** walks through a manual wizard that registers providers, creates a connectivity endpoint, and installs the AdminCenter extension on that single machine. This repo automates that exact process at scale via Azure Policy — every Arc-enabled Windows server in the target resource group is remediated automatically.

## High-level flow

1. Configure environment variables in `config/poc.env`.
2. Run `assign-policy.sh` — it registers the provider, creates the custom DINE policy, assigns it to the resource group with a managed identity, and triggers an initial remediation task to enroll existing servers.
3. Azure Policy deploys the connectivity endpoint and AdminCenter extension on each server (and on every future Arc onboarding into the RG).
4. Check extension status with `status.sh`.
5. Cleanup: remove the policy, then optionally remove extensions and endpoints.

## Repo structure

```
config/
  poc.env.template              # Environment variables template
policy/
  wac-dine-rules.json           # Custom Azure Policy rule (DeployIfNotExists) for WAC
  wac-dine-params.json          # Parameters for the policy definition
scripts/
  assign-policy.sh              # Assign the DINE policy to a resource group
  evaluate-policy.sh            # Trigger a compliance scan + show per-machine state
  remediate-policy.sh           # Trigger an on-demand remediation task (re-scan)
  status.sh                     # Check WAC extension status across servers
  verify-wac-eligibility.sh     # Verify each server is configured to receive WAC updates
  cleanup-policy.sh             # Remove the policy assignment and definition
README.md
```

## Quick start

### 0) Prereqs

- Azure CLI logged in (`az login`)
- Arc-enabled Windows servers onboarded to Azure Arc
- Permissions on the target subscription / resource group:
  - **Owner** or **User Access Administrator** — needed to create the policy assignment's role assignments
  - **Resource Policy Contributor** — to create the policy definition and assignment
- Permissions for end users who will connect to WAC after deployment:
  - **Windows Admin Center Administrator Login** — required on each Arc machine (or its RG/subscription) for any user who clicks **Connect** to open a WAC session. See [step 4 — Validate](#4-validate) for the assignment command.

> **Note:** The connectivity agent must be installed on the Arc-enabled server. This is included by default with the Azure Connected Machine agent.

The policy assignment's managed identity is granted the runtime roles it needs (*Azure Connected Machine Resource Administrator* + *Contributor*) automatically by `assign-policy.sh`.

### 1) Configure

Copy the env template and fill in values:

```bash
cp config/poc.env.template config/poc.env
```

Edit `config/poc.env` and fill in your subscription, location, and Arc resource group. The file is self-documented with comments.

### 2) Assign the policy

```bash
chmod +x scripts/assign-policy.sh
./scripts/assign-policy.sh
```

Or point to a specific env file:

```bash
./scripts/assign-policy.sh config/my-other.env
```

The script:
1. Creates the custom policy definition (`deploy-wac-on-arc-windows`) at the subscription level
2. Assigns it to `ARC_RESOURCE_GROUP` with a system-assigned managed identity
3. Grants the identity *Azure Connected Machine Resource Administrator* and *Contributor* on the RG

New Arc onboardings into the RG are evaluated and remediated automatically (typically within ~30 minutes) — no further action needed. To remediate **existing** servers immediately, run `scripts/remediate-policy.sh` (see step 3 below).

What the policy does:
- Targets `Microsoft.HybridCompute/machines` where `osName == "windows"`
- Checks for an existing `AdminCenter` extension (publisher `Microsoft.AdminCenter`)
- If missing, deploys the default `Microsoft.HybridConnectivity/endpoints`, attests **Software Assurance** on the machine's `licenseProfile`, and installs the `AdminCenter` extension

> ⚠️ **Legal attestation:** This policy sets `softwareAssurance.softwareAssuranceCustomer = true` on every targeted machine — a legal assertion to Microsoft that the server is covered by Software Assurance or a qualifying Windows Server license. **By running `assign-policy.sh` you are making that attestation on behalf of your organization.** Do not assign this policy to servers that lack the entitlement.

See [policy/wac-dine-rules.json](policy/wac-dine-rules.json) and [policy/wac-dine-params.json](policy/wac-dine-params.json) for the full definition.

### 3) Check status

```bash
chmod +x scripts/status.sh
./scripts/status.sh
```

This shows the provisioning state and status of the AdminCenter extension on each Windows Arc server in the resource group. Remediation is asynchronous — it may take several minutes after the remediation task starts before extensions show as `Succeeded`.

To **verify each server is actually configured to receive WAC updates** (extension installed, SA attestation written, auto-upgrade enabled), run:

```bash
chmod +x scripts/verify-wac-eligibility.sh
./scripts/verify-wac-eligibility.sh
```

Use this when the Azure Portal WAC blade shows a "license type is not configured" or "preview without updates" banner. The banner is cosmetic on KMS-licensed (`Volume:GVLK`) Windows Server machines even when SA is attested correctly — this script reports the source-of-truth values so you can confirm your servers are eligible for updates regardless of the banner.

You can also watch the remediation task directly:

```bash
az policy remediation list --resource-group <ARC_RESOURCE_GROUP> -o table
```

To see Azure Policy's view of compliance (which servers it considers compliant vs non-compliant):

```bash
chmod +x scripts/evaluate-policy.sh
./scripts/evaluate-policy.sh                 # trigger a scan + show last results
./scripts/evaluate-policy.sh --wait          # block until the new scan finishes
./scripts/evaluate-policy.sh --no-scan       # skip the scan, show cached state only
```

Or, to **re-trigger remediation on demand** (e.g. after deleting an extension or onboarding new servers you don't want to wait ~30 minutes for):

```bash
chmod +x scripts/remediate-policy.sh
./scripts/remediate-policy.sh                # fire and forget
./scripts/remediate-policy.sh --wait         # block until the task completes
./scripts/remediate-policy.sh --status       # show recent remediation tasks
```

The script triggers a fresh compliance scan and creates a new remediation task with `--resource-discovery-mode ReEvaluateCompliance` so it picks up newly non-compliant resources.

### 4) Validate

- Open the Azure Portal → Arc server → Windows Admin Center
- Confirm the **Connected** status appears
- Click **Connect** to open a WAC session to the server

> **RBAC required to connect:** To actually open a WAC session to an Arc-enabled server, your Entra ID user must be assigned the **Windows Admin Center Administrator Login** role on the Arc machine (or its resource group / subscription). Without it, the **Connect** button will fail to authenticate even though the extension is installed. Assign it with:
>
> ```bash
> az role assignment create \
>   --assignee <user-or-group-object-id> \
>   --role "Windows Admin Center Administrator Login" \
>   --scope /subscriptions/<sub>/resourceGroups/<ARC_RESOURCE_GROUP>
> ```

> **Optional — banner says "license type not configured" or "preview without updates"?** This banner is cosmetic on KMS-licensed (`Volume:GVLK`) Windows Server machines and persists even after the extension is installed and Software Assurance is attested. To confirm your servers are actually configured to receive WAC updates regardless of what the portal shows, run:
>
> ```bash
> ./scripts/verify-wac-eligibility.sh
> ```
>
> The script reports the source-of-truth values (extension state, version, auto-upgrade flags, license status, SA attestation, last update timestamp) and compares each server against the latest published AdminCenter version.

### 5) Cleanup (when done)

Remove the policy assignment, definition, and associated role assignments:

```bash
chmod +x scripts/cleanup-policy.sh
./scripts/cleanup-policy.sh
```

> **Note:** This does not uninstall the AdminCenter extension or remove connectivity endpoints from servers that have already been remediated. To remove those, delete the `AdminCenter` extension and `default` HybridConnectivity endpoint per machine via the portal or `az` CLI.

## Notes / constraints

- WAC on Arc uses the **Microsoft.HybridConnectivity** resource provider for reverse-proxy connectivity — no inbound firewall rules are needed.
- The default port is **6516**. Change `WAC_PORT` in the env file if needed (it is passed as a policy parameter).
- The policy applies to **all Windows Arc machines in the assigned resource group**. To scope more narrowly, edit the `if` block in [policy/wac-dine-rules.json](policy/wac-dine-rules.json) (e.g. add a tag filter).
- Remediation is asynchronous and managed by Azure Policy. Use `scripts/status.sh` or `az policy remediation` to monitor progress.
- Reference: [Manage Windows Admin Center in the Azure portal](https://learn.microsoft.com/en-us/windows-server/manage/windows-admin-center/azure/manage-arc-hybrid-machines)
