#!/usr/bin/env bash
# Trigger an on-demand remediation task for the WAC DINE policy assignment.
#
# Use this when you want Azure Policy to re-evaluate and remediate existing
# non-compliant servers without waiting for the next automatic scan, e.g.
# after deleting a stale AdminCenter extension or onboarding new servers
# you don't want to wait ~30 minutes for.
#
# Usage:
#   ./remediate-policy.sh [env-file]
#   ./remediate-policy.sh [env-file] --wait     # block until task completes
#   ./remediate-policy.sh [env-file] --status   # show last task status only

set -euo pipefail

export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

ENV_FILE="config/poc.env"
WAIT=false
STATUS_ONLY=false

for arg in "$@"; do
    case "$arg" in
        --wait)   WAIT=true ;;
        --status) STATUS_ONLY=true ;;
        *)        ENV_FILE="$arg" ;;
    esac
done

if [[ ! -f "$ENV_FILE" ]]; then
    echo "Error: Environment file not found: $ENV_FILE"
    exit 1
fi

# shellcheck source=/dev/null
source "$ENV_FILE"

required=(SUBSCRIPTION_ID ARC_RESOURCE_GROUP)
for var in "${required[@]}"; do
    if [[ -z "${!var:-}" ]]; then
        echo "Error: Required variable '$var' is not set in $ENV_FILE."
        exit 1
    fi
done

ASSIGNMENT_NAME="wac-on-arc-${ARC_RESOURCE_GROUP}"
SCOPE="/subscriptions/${SUBSCRIPTION_ID}/resourceGroups/${ARC_RESOURCE_GROUP}"

az account set --subscription "$SUBSCRIPTION_ID"

ASSIGNMENT_ID=$(az policy assignment show \
    --name "$ASSIGNMENT_NAME" \
    --scope "$SCOPE" \
    --query "id" -o tsv 2>/dev/null || echo "")

if [[ -z "$ASSIGNMENT_ID" ]]; then
    echo "Error: Policy assignment '$ASSIGNMENT_NAME' not found at scope $SCOPE."
    echo "Run ./scripts/assign-policy.sh first."
    exit 1
fi

# -------------------------------------------------------
# --status: just show the most recent task and exit
# -------------------------------------------------------
if [[ "$STATUS_ONLY" == true ]]; then
    echo "Recent remediation tasks for $ASSIGNMENT_NAME:"
    az policy remediation list \
        --resource-group "$ARC_RESOURCE_GROUP" \
        --query "[?policyAssignmentId=='$ASSIGNMENT_ID'].{Name:name, State:provisioningState, Created:createdOn, Deployments:deploymentStatus}" \
        -o table
    exit 0
fi

# -------------------------------------------------------
# Trigger a fresh on-demand evaluation, then a remediation task
# -------------------------------------------------------
echo "Triggering policy compliance scan for RG: $ARC_RESOURCE_GROUP"
az policy state trigger-scan \
    --resource-group "$ARC_RESOURCE_GROUP" \
    --no-wait
echo "  Scan started (asynchronous)."

echo ""
REMEDIATION_NAME="remediate-wac-$(date +%Y%m%d%H%M%S)"
echo "Creating remediation task: $REMEDIATION_NAME"
az policy remediation create \
    --name "$REMEDIATION_NAME" \
    --policy-assignment "$ASSIGNMENT_ID" \
    --resource-group "$ARC_RESOURCE_GROUP" \
    --resource-discovery-mode ReEvaluateCompliance \
    --query "{Name:name, State:provisioningState}" -o table

if [[ "$WAIT" == true ]]; then
    echo ""
    echo "Waiting for remediation to complete (polls every 30s)..."
    while true; do
        STATE=$(az policy remediation show \
            --name "$REMEDIATION_NAME" \
            --resource-group "$ARC_RESOURCE_GROUP" \
            --query "provisioningState" -o tsv)
        echo "  State: $STATE"
        case "$STATE" in
            Succeeded|Failed|Canceled)
                break
                ;;
        esac
        sleep 30
    done

    echo ""
    echo "Final state: $STATE"
    az policy remediation deployment list \
        --name "$REMEDIATION_NAME" \
        --resource-group "$ARC_RESOURCE_GROUP" \
        --query "[].{Resource:resourceId, State:status, LastUpdated:lastUpdatedOn}" \
        -o table
fi

echo ""
echo "Check status anytime with:"
echo "  ./scripts/remediate-policy.sh --status"
echo "  az policy remediation show --name $REMEDIATION_NAME --resource-group $ARC_RESOURCE_GROUP"
