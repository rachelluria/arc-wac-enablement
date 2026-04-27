#!/usr/bin/env bash
# Enable Windows Admin Center on Arc-enabled Windows servers
# Usage: ./deploy.sh [env-file]
#
# This script:
#   1. Registers the Microsoft.HybridConnectivity resource provider
#   2. Discovers Arc-enabled Windows servers in the target resource group
#   3. Creates the default connectivity endpoint on each server
#   4. Installs the Windows Admin Center extension on each server

set -euo pipefail

# Disable Git Bash / MSYS automatic POSIX-to-Windows path conversion.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

ENV_FILE="${1:-config/poc.env}"

# Load environment variables from the env file
if [[ ! -f "$ENV_FILE" ]]; then
    echo "Error: Environment file not found: $ENV_FILE"
    echo "Copy config/poc.env.template to config/poc.env and fill in the values."
    exit 1
fi

# shellcheck source=/dev/null
source "$ENV_FILE"

# Validate required variables
required=(
    SUBSCRIPTION_ID
    LOCATION
    ARC_RESOURCE_GROUP
)

for var in "${required[@]}"; do
    if [[ -z "${!var:-}" ]]; then
        echo "Error: Required variable '$var' is not set in $ENV_FILE."
        exit 1
    fi
done

WAC_PORT="${WAC_PORT:-6516}"

# Set subscription context
az account set --subscription "$SUBSCRIPTION_ID"

# -------------------------------------------------------
# Step 1: Register the Microsoft.HybridConnectivity provider
# -------------------------------------------------------
echo "Checking resource provider: Microsoft.HybridConnectivity"
state=$(az provider show --namespace "Microsoft.HybridConnectivity" \
    --subscription "$SUBSCRIPTION_ID" \
    --query "registrationState" -o tsv 2>/dev/null || echo "NotRegistered")

if [[ "$state" != "Registered" ]]; then
    echo "  Registering Microsoft.HybridConnectivity..."
    az provider register --namespace "Microsoft.HybridConnectivity" \
        --subscription "$SUBSCRIPTION_ID"
    echo "  Waiting for registration to complete..."
    az provider show --namespace "Microsoft.HybridConnectivity" \
        --subscription "$SUBSCRIPTION_ID" \
        --wait --query "registrationState" -o tsv
    echo "  Registered."
else
    echo "  Already registered."
fi

# -------------------------------------------------------
# Step 2: Discover Arc-enabled Windows servers
# -------------------------------------------------------
echo ""
echo "Discovering Arc-enabled Windows servers in RG: $ARC_RESOURCE_GROUP"

if [[ -n "${ARC_SERVER_NAMES:-}" ]]; then
    # Use the explicit list
    IFS=',' read -ra SERVERS <<< "$ARC_SERVER_NAMES"
    echo "  Using explicit server list: ${SERVERS[*]}"
else
    # Query all Windows Arc-enabled servers in the resource group
    mapfile -t SERVERS < <(az connectedmachine list \
        --resource-group "$ARC_RESOURCE_GROUP" \
        --subscription "$SUBSCRIPTION_ID" \
        --query "[?properties.osType=='Windows'].name" -o tsv)
    echo "  Found ${#SERVERS[@]} Windows Arc-enabled server(s)"
fi

if [[ ${#SERVERS[@]} -eq 0 ]]; then
    echo "Error: No Windows Arc-enabled servers found in RG '$ARC_RESOURCE_GROUP'."
    echo "Ensure servers are onboarded to Azure Arc and are running Windows."
    exit 1
fi

# -------------------------------------------------------
# Step 3 & 4: Enable WAC on each server
# -------------------------------------------------------
SUCCESS_COUNT=0
FAIL_COUNT=0
API_VERSION="2024-12-01"

for server in "${SERVERS[@]}"; do
    server=$(echo "$server" | xargs)  # trim whitespace
    echo ""
    echo "Enabling WAC on: $server"

    MACHINE_ID="/subscriptions/${SUBSCRIPTION_ID}/resourceGroups/${ARC_RESOURCE_GROUP}/providers/Microsoft.HybridCompute/machines/${server}"

    # Step 3: Create the default connectivity endpoint
    echo "  Creating default connectivity endpoint..."
    ENDPOINT_URI="${MACHINE_ID}/providers/Microsoft.HybridConnectivity/endpoints/default?api-version=${API_VERSION}"
    ENDPOINT_BODY='{"properties": {"type": "default"}}'

    if az rest --method put --uri "$ENDPOINT_URI" --body "$ENDPOINT_BODY" -o none 2>/dev/null; then
        echo "  Connectivity endpoint ready."
    else
        echo "  Warning: Could not create connectivity endpoint for $server. Skipping."
        FAIL_COUNT=$((FAIL_COUNT + 1))
        continue
    fi

    # Step 4: Install the Windows Admin Center extension
    echo "  Installing AdminCenter extension (port $WAC_PORT)..."
    if az connectedmachine extension create \
        --machine-name "$server" \
        --resource-group "$ARC_RESOURCE_GROUP" \
        --subscription "$SUBSCRIPTION_ID" \
        --name "AdminCenter" \
        --type "AdminCenter" \
        --publisher "Microsoft.AdminCenter" \
        --location "$LOCATION" \
        --settings "{\"port\": \"${WAC_PORT}\", \"corsOrigins\": [\"https://portal.azure.com\", \"https://ms.portal.azure.com\"]}" \
        --no-wait; then
        echo "  Extension install initiated for $server."
        SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    else
        echo "  Warning: Extension install failed for $server."
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
done

echo ""
echo "====================================="
echo "WAC enablement complete."
echo "  Succeeded: $SUCCESS_COUNT"
echo "  Failed:    $FAIL_COUNT"
echo "====================================="
echo ""
echo "The AdminCenter extension installs asynchronously (--no-wait)."
echo "Check status with: ./scripts/status.sh"
echo "Or in the Azure Portal: Arc server > Settings > Extensions"
