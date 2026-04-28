#!/usr/bin/env bash
# Assign the WAC DeployIfNotExists policy to a resource group (or subscription)
# so that all current and future Arc-enabled Windows servers get the
# Windows Admin Center extension automatically.
#
# Usage: ./assign-policy.sh [env-file]
#
# This script:
#   1. Creates (or updates) the custom policy definition at the subscription level
#   2. Assigns it to the target Arc resource group with a system-assigned identity
#   3. Grants the identity the roles required to install the extension and
#      create the HybridConnectivity endpoint
#
# To remediate existing non-compliant servers, run ./scripts/remediate-policy.sh
# afterwards. New Arc onboardings are remediated automatically by Azure Policy.
#
# Cleanup is handled by ./scripts/cleanup-policy.sh.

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

required=(SUBSCRIPTION_ID LOCATION ARC_RESOURCE_GROUP)
for var in "${required[@]}"; do
    if [[ -z "${!var:-}" ]]; then
        echo "Error: Required variable '$var' is not set in $ENV_FILE."
        exit 1
    fi
done

WAC_PORT="${WAC_PORT:-6516}"

POLICY_NAME="deploy-wac-on-arc-windows"
POLICY_DISPLAY="Deploy Windows Admin Center extension on Arc-enabled Windows servers"
ASSIGNMENT_NAME="wac-on-arc-${ARC_RESOURCE_GROUP}"
SCOPE="/subscriptions/${SUBSCRIPTION_ID}/resourceGroups/${ARC_RESOURCE_GROUP}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RULES_FILE="${SCRIPT_DIR}/../policy/wac-dine-rules.json"
PARAMS_FILE="${SCRIPT_DIR}/../policy/wac-dine-params.json"

for f in "$RULES_FILE" "$PARAMS_FILE"; do
    if [[ ! -f "$f" ]]; then
        echo "Error: Policy file not found: $f"
        exit 1
    fi
done

az account set --subscription "$SUBSCRIPTION_ID"

# -------------------------------------------------------
# Step 1: Create or update the custom policy definition
# -------------------------------------------------------
echo "Creating/updating policy definition: $POLICY_NAME"
az policy definition create \
    --name "$POLICY_NAME" \
    --display-name "$POLICY_DISPLAY" \
    --description "Ensures every Arc-enabled Windows server has the Windows Admin Center extension and a default HybridConnectivity endpoint." \
    --mode Indexed \
    --rules  "$(cat "$RULES_FILE")" \
    --params "$(cat "$PARAMS_FILE")" \
    --subscription "$SUBSCRIPTION_ID" \
    --query "id" -o tsv >/dev/null

POLICY_ID=$(az policy definition show \
    --name "$POLICY_NAME" \
    --subscription "$SUBSCRIPTION_ID" \
    --query "id" -o tsv)
echo "  Definition ID: $POLICY_ID"

# -------------------------------------------------------
# Step 2: Assign policy with system-assigned identity
# -------------------------------------------------------
echo ""
echo "Assigning policy to: $SCOPE"
az policy assignment create \
    --name "$ASSIGNMENT_NAME" \
    --display-name "WAC on Arc Windows ($ARC_RESOURCE_GROUP)" \
    --policy "$POLICY_ID" \
    --scope "$SCOPE" \
    --location "$LOCATION" \
    --mi-system-assigned \
    --params "{\"wacPort\": {\"value\": \"${WAC_PORT}\"}}" \
    --query "id" -o tsv >/dev/null

ASSIGNMENT_ID=$(az policy assignment show \
    --name "$ASSIGNMENT_NAME" \
    --scope "$SCOPE" \
    --query "id" -o tsv)
PRINCIPAL_ID=$(az policy assignment show \
    --name "$ASSIGNMENT_NAME" \
    --scope "$SCOPE" \
    --query "identity.principalId" -o tsv)

echo "  Assignment ID: $ASSIGNMENT_ID"
echo "  Identity:      $PRINCIPAL_ID"

# -------------------------------------------------------
# Step 3: Grant required roles to the policy identity
# -------------------------------------------------------
echo ""
echo "Granting roles to policy identity..."

# Azure Connected Machine Resource Administrator (extension management)
az role assignment create \
    --assignee-object-id "$PRINCIPAL_ID" \
    --assignee-principal-type ServicePrincipal \
    --role "cd570a14-e51a-42ad-bac8-bafd67325302" \
    --scope "$SCOPE" -o none || echo "  (role may already be assigned)"

# Contributor (HybridConnectivity endpoint creation)
az role assignment create \
    --assignee-object-id "$PRINCIPAL_ID" \
    --assignee-principal-type ServicePrincipal \
    --role "b24988ac-6180-42a0-ab88-20f7382dd24c" \
    --scope "$SCOPE" -o none || echo "  (role may already be assigned)"

echo "  Roles granted."

echo ""
echo "====================================="
echo "Policy assignment complete."
echo "  Definition:  $POLICY_NAME"
echo "  Assignment:  $ASSIGNMENT_NAME"
echo "  Scope:       $SCOPE"
echo "====================================="
echo ""
echo "New Arc-enabled Windows servers in this resource group will be"
echo "auto-remediated by Azure Policy (typically within ~30 minutes of onboarding)."
echo ""
echo "To remediate existing servers now, run:"
echo "  ./scripts/remediate-policy.sh"
