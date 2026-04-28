#!/usr/bin/env bash
# Check Windows Admin Center extension status on Arc-enabled Windows servers
# Usage: ./status.sh [env-file]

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

echo "WAC extension status for Arc-enabled Windows servers in RG: $ARC_RESOURCE_GROUP"
echo ""

mapfile -t SERVERS < <(az connectedmachine list \
    --resource-group "$ARC_RESOURCE_GROUP" \
    --subscription "$SUBSCRIPTION_ID" \
    --query "[].name" -o tsv)

if [[ ${#SERVERS[@]} -eq 0 ]]; then
    echo "No Windows Arc-enabled servers found in RG '$ARC_RESOURCE_GROUP'."
    exit 0
fi

printf "%-35s %-20s %-15s\n" "SERVER" "PROVISIONING STATE" "STATUS"
printf "%-35s %-20s %-15s\n" "------" "------------------" "------"

for server in "${SERVERS[@]}"; do
    server=$(echo "$server" | xargs)

    os_name=$(az connectedmachine show \
        --name "$server" \
        --resource-group "$ARC_RESOURCE_GROUP" \
        --subscription "$SUBSCRIPTION_ID" \
        --query "osName" -o tsv 2>/dev/null)
    [[ "${os_name,,}" != "windows" ]] && continue

    result=$(az connectedmachine extension show \
        --machine-name "$server" \
        --resource-group "$ARC_RESOURCE_GROUP" \
        --subscription "$SUBSCRIPTION_ID" \
        --name "AdminCenter" \
        --query "{provisioningState:provisioningState, status:instanceView.status.message}" \
        -o json 2>/dev/null) || result='{"provisioningState":"Not Installed","status":"-"}'

    prov_state=$(echo "$result" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('provisioningState','Unknown'))" 2>/dev/null || echo "Unknown")
    status_msg=$(echo "$result" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('status','') or '-')" 2>/dev/null || echo "-")

    # Truncate long status messages
    if [[ ${#status_msg} -gt 50 ]]; then
        status_msg="${status_msg:0:47}..."
    fi

    printf "%-35s %-20s %-15s\n" "$server" "$prov_state" "$status_msg"
done

echo ""
echo "Tip: Open the Azure Portal > Arc server > Windows Admin Center to connect."
