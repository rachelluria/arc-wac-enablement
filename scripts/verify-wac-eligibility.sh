#!/usr/bin/env bash
# Verify each Arc-enabled Windows server in the RG is correctly configured to
# receive WAC updates: extension installed, SA attestation written, license
# status healthy, and auto-upgrade enabled.
#
# Use this when the Azure Portal WAC blade still shows the "license type is
# not configured / preview without updates" banner — it confirms whether the
# server is actually receiving updates regardless of the (cosmetic) banner.
#
# Usage: ./verify-wac-eligibility.sh [env-file]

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

for var in SUBSCRIPTION_ID ARC_RESOURCE_GROUP; do
    if [[ -z "${!var:-}" ]]; then
        echo "Error: Required variable '$var' is not set in $ENV_FILE."
        exit 1
    fi
done

az account set --subscription "$SUBSCRIPTION_ID"

LOCATION="${LOCATION:-westus2}"

# Find the latest published AdminCenter extension version (best-effort).
LATEST_VER=$(az vm extension image list \
    --location "$LOCATION" \
    --publisher Microsoft.AdminCenter \
    --query "[?name=='AdminCenter'].version" -o tsv 2>/dev/null \
    | sort -V | tail -n 1)
[[ -z "$LATEST_VER" ]] && LATEST_VER="(unknown)"

echo "WAC update eligibility for Arc-enabled Windows servers in RG: $ARC_RESOURCE_GROUP"
echo "Latest published AdminCenter version (in $LOCATION): $LATEST_VER"
echo ""

mapfile -t SERVERS < <(az connectedmachine list \
    --resource-group "$ARC_RESOURCE_GROUP" \
    --subscription "$SUBSCRIPTION_ID" \
    --query "[].name" -o tsv)

if [[ ${#SERVERS[@]} -eq 0 ]]; then
    echo "No Windows Arc-enabled servers found in RG '$ARC_RESOURCE_GROUP'."
    exit 0
fi

printf "%-30s %-12s %-12s %-10s %-10s %-10s %-22s %s\n" \
    "SERVER" "EXT STATE" "EXT VERSION" "AUTO-UPG" "LIC STATUS" "SA ATTEST" "LAST UPDATE (UTC)" "VERDICT"
printf "%-30s %-12s %-12s %-10s %-10s %-10s %-22s %s\n" \
    "------" "---------" "-----------" "--------" "----------" "---------" "-----------------" "-------"

ok_count=0
warn_count=0

for server in "${SERVERS[@]}"; do
    server="${server//$'\r'/}"
    server=$(echo "$server" | xargs)

    machine=$(az connectedmachine show \
        --name "$server" \
        --resource-group "$ARC_RESOURCE_GROUP" \
        --subscription "$SUBSCRIPTION_ID" \
        --query "[osName, licenseProfile.licenseStatus, licenseProfile.softwareAssuranceCustomer]" \
        -o tsv 2>/dev/null) || continue

    # Strip carriage returns (az.exe on Windows emits CRLF)
    machine="${machine//$'\r'/}"
    mapfile -t mfields <<< "$machine"
    os_name="${mfields[0]:-}"
    # Skip non-Windows machines
    [[ "${os_name,,}" != "windows" ]] && continue

    lic_status="${mfields[1]:-}"
    sa_attest="${mfields[2]:-}"
    [[ -z "$lic_status" || "$lic_status" == "None" ]] && lic_status="-"
    [[ "${sa_attest,,}" == "true" ]] && sa_attest="true" || sa_attest="false"

    ext=$(az connectedmachine extension show \
        --machine-name "$server" \
        --resource-group "$ARC_RESOURCE_GROUP" \
        --subscription "$SUBSCRIPTION_ID" \
        --name "AdminCenter" \
        --query "[properties.provisioningState, properties.typeHandlerVersion, properties.autoUpgradeMinorVersion, properties.enableAutomaticUpgrade, systemData.lastModifiedAt]" \
        -o tsv 2>/dev/null) || ext=$'NotInstalled\n-\nFalse\nFalse\n-'

    ext="${ext//$'\r'/}"
    mapfile -t efields <<< "$ext"
    ext_state="${efields[0]:-NotInstalled}"
    ext_ver="${efields[1]:--}"
    auto_minor="${efields[2]:-False}"
    auto_major="${efields[3]:-False}"
    last_mod="${efields[4]:--}"
    # Trim to YYYY-MM-DD HH:MM
    if [[ "$last_mod" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})T([0-9]{2}:[0-9]{2}) ]]; then
        last_mod="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
    fi
    [[ -z "$last_mod" ]] && last_mod="-"

    if [[ "${auto_minor,,}" == "true" && "${auto_major,,}" == "true" ]]; then
        auto_upg="yes"
    elif [[ "${auto_minor,,}" == "true" || "${auto_major,,}" == "true" ]]; then
        auto_upg="partial"
    else
        auto_upg="no"
    fi

    verdict="OK - receiving updates"
    if [[ "$ext_state" != "Succeeded" ]]; then
        verdict="WARN - extension not installed/healthy"
        warn_count=$((warn_count + 1))
    elif [[ "$auto_upg" != "yes" ]]; then
        verdict="WARN - auto-upgrade not fully enabled"
        warn_count=$((warn_count + 1))
    elif [[ "$sa_attest" != "true" ]]; then
        verdict="WARN - SA attestation missing (lic: $lic_status)"
        warn_count=$((warn_count + 1))
    elif [[ "$LATEST_VER" != "(unknown)" && "$ext_ver" != "$LATEST_VER" ]]; then
        verdict="OK - update pending ($LATEST_VER available)"
        ok_count=$((ok_count + 1))
    else
        ok_count=$((ok_count + 1))
    fi

    printf "%-30s %-12s %-12s %-10s %-10s %-10s %-22s %s\n" \
        "$server" "$ext_state" "$ext_ver" "$auto_upg" "$lic_status" "$sa_attest" "$last_mod" "$verdict"
done

echo ""
echo "Summary: $ok_count receiving updates, $warn_count needing attention"
echo ""
echo "Note: The Azure Portal WAC blade may still display 'license type is not"
echo "configured' on KMS-licensed (Volume:GVLK) machines even when SA is attested."
echo "That banner is cosmetic. The values above are the source of truth for whether"
echo "your machines are actually eligible to receive WAC updates."
