# Windows Admin Center on Arc-enabled Servers PoC Kit

Created: 2026-04-27

This kit automates **Windows Admin Center (WAC) enablement** for **Azure Arc-enabled Windows servers**. It registers the required resource providers, creates connectivity endpoints, and installs the AdminCenter extension across all targeted servers in a resource group.

It uses:
- Azure CLI **Bash** scripts (run from Azure Cloud Shell or the Azure CLI on your workstation)
- The **Microsoft.HybridConnectivity** and **Microsoft.HybridCompute** REST APIs

> ⚠️ **PoC only.** Review before running. Do not run in production without change control.

## What this automates

When you open an Arc-enabled server in the Azure Portal and navigate to **Windows Admin Center**, you'll see a prompt to set up and connect:

![Azure Portal showing the Setup button for Windows Admin Center on an Arc-enabled server](images/arc_wac_setup.png)

Clicking **Setup** walks through a manual wizard that registers providers, creates a connectivity endpoint, and installs the AdminCenter extension on that single machine. This repo automates that exact process — enabling WAC across all (or a targeted set of) Arc-enabled Windows servers in a resource group with a single command.

## High-level flow

1. Configure environment variables in `config/poc.env`.
2. Run the deploy script — it registers providers, discovers Arc-enabled Windows servers, creates connectivity endpoints, and installs the AdminCenter extension.
3. Check extension status with the status script.
4. Cleanup: remove extensions and connectivity endpoints.

## Repo structure

```
config/
  poc.env.template              # Environment variables template
scripts/
  deploy.sh                     # Register providers + enable WAC on Arc servers
  status.sh                     # Check WAC extension status across servers
  cleanup.sh                    # Remove WAC extensions + connectivity endpoints
README.md
```

## Quick start

### 0) Prereqs

- Azure CLI logged in (`az login`)
- Arc-enabled Windows servers onboarded to Azure Arc
- Permissions:
  - **Azure Connected Machine Resource Administrator** on the Arc server resource group (for extension install)
  - **Contributor** or equivalent on the resource group (for connectivity endpoint creation)

> **Note:** The connectivity agent must be installed on the Arc-enabled server. This is included by default with the Azure Connected Machine agent.

### 1) Configure

Copy the env template and fill in values:

```bash
cp config/poc.env.template config/poc.env
```

Edit `config/poc.env` and fill in your subscription, resource group, and optionally specific server names. The file is self-documented with comments.

### 2) Deploy

```bash
chmod +x scripts/deploy.sh
./scripts/deploy.sh
```

Or point to a specific env file:

```bash
./scripts/deploy.sh config/my-other.env
```

The script registers the `Microsoft.HybridConnectivity` provider (if needed), discovers Windows Arc-enabled servers in the target resource group, creates the default connectivity endpoint on each, and installs the AdminCenter extension.

### 3) Check status

```bash
chmod +x scripts/status.sh
./scripts/status.sh
```

This shows the provisioning state and status of the AdminCenter extension on each targeted server. The extension installs asynchronously, so it may take a few minutes to complete.

### 4) Validate

- Open the Azure Portal → Arc server → Windows Admin Center
- Confirm the **Connected** status appears
- Click **Connect** to open a WAC session to the server

### 5) Cleanup (when done)

```bash
chmod +x scripts/cleanup.sh
./scripts/cleanup.sh
```

The cleanup script removes the AdminCenter extension and the default connectivity endpoint from each server. It reads the same env file as the deploy script:

```bash
./scripts/cleanup.sh config/my-other.env
```

## Notes / constraints

- WAC on Arc uses the **Microsoft.HybridConnectivity** resource provider for reverse-proxy connectivity — no inbound firewall rules are needed.
- The default port is **6516**. Change `WAC_PORT` in the env file if needed.
- The `ARC_SERVER_NAMES` variable lets you target specific servers. Leave it blank to enable WAC on all Windows Arc-enabled servers in the resource group.
- Extension installation is asynchronous (`--no-wait`). Use `scripts/status.sh` to monitor progress.
- Reference: [Manage Windows Admin Center in the Azure portal](https://learn.microsoft.com/en-us/windows-server/manage/windows-admin-center/azure/manage-arc-hybrid-machines)
