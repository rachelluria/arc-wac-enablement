#!/usr/bin/env bash
# Remove the WAC DeployIfNotExists policy assignment, role assignments,
# and (optionally) the policy definition.
#
# Usage: ./cleanup-policy.sh [env-file]

set -euo pipefail

export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

ENV_FILE="${1:-config/poc.env}"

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

POLICY_NAME="deploy-wac-on-arc-windows"
ASSIGNMENT_NAME="wac-on-arc-${ARC_RESOURCE_GROUP}"
SCOPE="/subscriptions/${SUBSCRIPTION_ID}/resourceGroups/${ARC_RESOURCE_GROUP}"

az account set --subscription "$SUBSCRIPTION_ID"

# Capture the policy identity before deleting the assignment so we can
# remove its role assignments.
PRINCIPAL_ID=$(az policy assignment show \
    --name "$ASSIGNMENT_NAME" \
    --scope "$SCOPE" \
    --query "identity.principalId" -o tsv 2>/dev/null || echo "")

echo "Deleting policy assignment: $ASSIGNMENT_NAME"
az policy assignment delete \
    --name "$ASSIGNMENT_NAME" \
    --scope "$SCOPE" -o none 2>/dev/null || echo "  (assignment not found)"

if [[ -n "$PRINCIPAL_ID" ]]; then
    echo "Removing role assignments for identity: $PRINCIPAL_ID"
    for role in \
        "cd570a14-e51a-42ad-bac8-bafd67325302" \
        "b24988ac-6180-42a0-ab88-20f7382dd24c"; do
        az role assignment delete \
            --assignee "$PRINCIPAL_ID" \
            --role "$role" \
            --scope "$SCOPE" -o none 2>/dev/null || true
    done
fi

echo "Deleting policy definition: $POLICY_NAME"
az policy definition delete \
    --name "$POLICY_NAME" \
    --subscription "$SUBSCRIPTION_ID" -o none 2>/dev/null || echo "  (definition not found)"

echo ""
echo "Policy cleanup complete."
echo "Note: This does NOT remove the AdminCenter extension or connectivity"
echo "endpoints from existing servers. Remove those manually via the portal or az CLI."
