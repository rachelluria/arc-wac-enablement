#!/usr/bin/env bash
# Remove Windows Admin Center from Arc-enabled Windows servers
# Usage: ./cleanup.sh [env-file]
#
# This script removes the AdminCenter extension and the default connectivity
# endpoint from each targeted Arc-enabled Windows server.

set -euo pipefail

export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'

ENV_FILE="${1:-config/poc.env}"

if [[ ! -f "$ENV_FILE" ]]; then
    echo "Error: Environment file not found: $ENV_FILE"
    echo "Copy config/poc.env.template to config/poc.env and fill in the values."
    exit 1
fi

# shellcheck source=/dev/null
source "$ENV_FILE"

required=(
    SUBSCRIPTION_ID
    ARC_RESOURCE_GROUP
)

for var in "${required[@]}"; do
    if [[ -z "${!var:-}" ]]; then
        echo "Error: Required variable '$var' is not set in $ENV_FILE."
        exit 1
    fi
done

az account set --subscription "$SUBSCRIPTION_ID"

echo "Removing WAC from Arc-enabled Windows servers in RG: $ARC_RESOURCE_GROUP"

if [[ -n "${ARC_SERVER_NAMES:-}" ]]; then
    IFS=',' read -ra SERVERS <<< "$ARC_SERVER_NAMES"
else
    mapfile -t SERVERS < <(az connectedmachine list \
        --resource-group "$ARC_RESOURCE_GROUP" \
        --subscription "$SUBSCRIPTION_ID" \
        --query "[?properties.osType=='Windows'].name" -o tsv)
fi

if [[ ${#SERVERS[@]} -eq 0 ]]; then
    echo "No Windows Arc-enabled servers found in RG '$ARC_RESOURCE_GROUP'."
    exit 0
fi

API_VERSION="2024-12-01"
SUCCESS_COUNT=0
FAIL_COUNT=0

for server in "${SERVERS[@]}"; do
    server=$(echo "$server" | xargs)
    echo ""
    echo "Removing WAC from: $server"

    MACHINE_ID="/subscriptions/${SUBSCRIPTION_ID}/resourceGroups/${ARC_RESOURCE_GROUP}/providers/Microsoft.HybridCompute/machines/${server}"

    # Step 1: Remove the AdminCenter extension
    echo "  Deleting AdminCenter extension..."
    if az connectedmachine extension delete \
        --machine-name "$server" \
        --resource-group "$ARC_RESOURCE_GROUP" \
        --subscription "$SUBSCRIPTION_ID" \
        --name "AdminCenter" \
        --yes --no-wait 2>/dev/null; then
        echo "  Extension deletion initiated."
    else
        echo "  AdminCenter extension not found, skipping."
    fi

    # Step 2: Remove the default connectivity endpoint
    echo "  Deleting connectivity endpoint..."
    ENDPOINT_URI="${MACHINE_ID}/providers/Microsoft.HybridConnectivity/endpoints/default?api-version=${API_VERSION}"
    if az rest --method delete --uri "$ENDPOINT_URI" -o none 2>/dev/null; then
        echo "  Connectivity endpoint deleted."
        SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    else
        echo "  Connectivity endpoint not found or already deleted."
        SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    fi
done

echo ""
echo "====================================="
echo "WAC removal complete."
echo "  Processed: $((SUCCESS_COUNT + FAIL_COUNT)) server(s)"
echo "====================================="
