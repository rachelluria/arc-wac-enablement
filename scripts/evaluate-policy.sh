#!/usr/bin/env bash
# Evaluate compliance of the WAC DINE policy assignment.
#
# Triggers a fresh policy compliance scan and prints a per-machine
# compliance summary so you can see which Arc servers Azure Policy
# considers compliant (extension installed) vs non-compliant.
#
# Usage:
#   ./evaluate-policy.sh [env-file]
#   ./evaluate-policy.sh [env-file] --no-scan    # skip the scan, just show current state
#   ./evaluate-policy.sh [env-file] --wait       # block until scan completes before reporting

set -euo pipefail

export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

ENV_FILE="config/poc.env"
RUN_SCAN=true
WAIT=false

for arg in "$@"; do
    case "$arg" in
        --no-scan) RUN_SCAN=false ;;
        --wait)    WAIT=true ;;
        *)         ENV_FILE="$arg" ;;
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
# Step 1: Trigger a compliance scan (unless --no-scan)
# -------------------------------------------------------
if [[ "$RUN_SCAN" == true ]]; then
    echo "Triggering policy compliance scan for RG: $ARC_RESOURCE_GROUP"
    if [[ "$WAIT" == true ]]; then
        echo "  Waiting for scan to complete (this can take several minutes)..."
        az policy state trigger-scan --resource-group "$ARC_RESOURCE_GROUP"
        echo "  Scan complete."
    else
        az policy state trigger-scan --resource-group "$ARC_RESOURCE_GROUP" --no-wait
        echo "  Scan started (asynchronous). Results below reflect the LAST completed scan."
        echo "  Re-run with --wait to block until the new scan finishes."
    fi
    echo ""
fi

# -------------------------------------------------------
# Step 2: Assignment-level summary
# -------------------------------------------------------
echo "Compliance summary for: $ASSIGNMENT_NAME"
echo ""

az policy state summarize \
    --resource-group "$ARC_RESOURCE_GROUP" \
    --filter "policyAssignmentId eq '$ASSIGNMENT_ID'" \
    --query "policyAssignments[0].results.{NonCompliant:nonCompliantResources, Total:resourceDetails[0].count}" \
    -o table || true

# -------------------------------------------------------
# Step 3: Per-resource compliance state
# -------------------------------------------------------
echo ""
echo "Per-machine compliance state:"
echo ""

az policy state list \
    --resource-group "$ARC_RESOURCE_GROUP" \
    --filter "policyAssignmentId eq '$ASSIGNMENT_ID'" \
    --query "[].{Machine:resourceId, Compliance:complianceState, LastEvaluated:timestamp}" \
    -o table

echo ""
echo "Tip: Resources marked NonCompliant will be remediated automatically on the"
echo "next policy evaluation cycle, or immediately by running:"
echo "  ./scripts/remediate-policy.sh"
