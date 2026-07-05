#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="$ROOT_DIR/config.env"

if [[ ! -f "$CONFIG_FILE" ]]; then
  cp "$ROOT_DIR/config.env.example" "$CONFIG_FILE"
fi
# shellcheck disable=SC1090
source "$CONFIG_FILE"

for cmd in az python3; do
  command -v "$cmd" >/dev/null || { echo "Required command not found: $cmd" >&2; exit 1; }
done

az account show >/dev/null 2>&1 || az login
if [[ -n "${SUBSCRIPTION_ID:-}" ]]; then
  az account set --subscription "$SUBSCRIPTION_ID"
else
  SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
fi

SUFFIX="$(python3 - <<'PY'
import secrets
print(secrets.token_hex(3))
PY
)"
DATA_STORAGE_ACCOUNT="${DATA_STORAGE_ACCOUNT:-stadfcs${SUFFIX}}"
FUNCTION_STORAGE_ACCOUNT="${FUNCTION_STORAGE_ACCOUNT:-stfunccs${SUFFIX}}"
KEY_VAULT_NAME="${KEY_VAULT_NAME:-kv-mel-cs-${SUFFIX}}"
DATA_FACTORY_NAME="${DATA_FACTORY_NAME:-adf-melissa-cs-${SUFFIX}}"
FUNCTION_APP_NAME="${FUNCTION_APP_NAME:-func-melissa-cs-${SUFFIX}}"

cat > "$CONFIG_FILE" <<CFG
SUBSCRIPTION_ID="$SUBSCRIPTION_ID"
LOCATION="$LOCATION"
RESOURCE_GROUP="$RESOURCE_GROUP"
DATA_STORAGE_ACCOUNT="$DATA_STORAGE_ACCOUNT"
FUNCTION_STORAGE_ACCOUNT="$FUNCTION_STORAGE_ACCOUNT"
KEY_VAULT_NAME="$KEY_VAULT_NAME"
DATA_FACTORY_NAME="$DATA_FACTORY_NAME"
FUNCTION_APP_NAME="$FUNCTION_APP_NAME"
CONTAINER_NAME="$CONTAINER_NAME"
INPUT_FILE_NAME="$INPUT_FILE_NAME"
MELISSA_SECRET_NAME="$MELISSA_SECRET_NAME"
FUNCTION_KEY_SECRET_NAME="$FUNCTION_KEY_SECRET_NAME"
CFG

printf '\nUsing resources:\n'
printf '  Resource group:       %s\n' "$RESOURCE_GROUP"
printf '  Data storage:         %s\n' "$DATA_STORAGE_ACCOUNT"
printf '  Function storage:     %s\n' "$FUNCTION_STORAGE_ACCOUNT"
printf '  Key Vault:            %s\n' "$KEY_VAULT_NAME"
printf '  Data Factory:         %s\n' "$DATA_FACTORY_NAME"
printf '  Function App:         %s\n\n' "$FUNCTION_APP_NAME"

for provider in Microsoft.Storage Microsoft.KeyVault Microsoft.DataFactory Microsoft.Web Microsoft.Insights; do
  az provider register --namespace "$provider" --wait --output none
done

az group create --name "$RESOURCE_GROUP" --location "$LOCATION" --output none

az storage account create \
  --name "$DATA_STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --location "$LOCATION" \
  --sku Standard_LRS \
  --kind StorageV2 \
  --enable-hierarchical-namespace true \
  --allow-blob-public-access false \
  --min-tls-version TLS1_2 \
  --https-only true \
  --output none

az storage account create \
  --name "$FUNCTION_STORAGE_ACCOUNT" \
  --resource-group "$RESOURCE_GROUP" \
  --location "$LOCATION" \
  --sku Standard_LRS \
  --kind StorageV2 \
  --allow-blob-public-access false \
  --min-tls-version TLS1_2 \
  --https-only true \
  --output none

CURRENT_USER_OBJECT_ID="$(az ad signed-in-user show --query id -o tsv)"
DATA_STORAGE_ID="$(az storage account show -g "$RESOURCE_GROUP" -n "$DATA_STORAGE_ACCOUNT" --query id -o tsv)"

az role assignment create \
  --assignee-object-id "$CURRENT_USER_OBJECT_ID" \
  --assignee-principal-type User \
  --role "Storage Blob Data Contributor" \
  --scope "$DATA_STORAGE_ID" \
  --output none || true

for attempt in {1..12}; do
  if az storage fs create --name "$CONTAINER_NAME" --account-name "$DATA_STORAGE_ACCOUNT" --auth-mode login --output none 2>/dev/null; then
    break
  fi
  [[ "$attempt" -eq 12 ]] && { echo "Could not create ADLS file system after RBAC propagation wait." >&2; exit 1; }
  sleep 10
done

for directory in landing/input landing/archive curated/output rejected/error logs; do
  az storage fs directory create \
    --file-system "$CONTAINER_NAME" \
    --name "$directory" \
    --account-name "$DATA_STORAGE_ACCOUNT" \
    --auth-mode login \
    --output none
done

az keyvault create \
  --name "$KEY_VAULT_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --location "$LOCATION" \
  --enable-rbac-authorization true \
  --public-network-access Enabled \
  --output none

KEY_VAULT_ID="$(az keyvault show -g "$RESOURCE_GROUP" -n "$KEY_VAULT_NAME" --query id -o tsv)"
az role assignment create \
  --assignee-object-id "$CURRENT_USER_OBJECT_ID" \
  --assignee-principal-type User \
  --role "Key Vault Secrets Officer" \
  --scope "$KEY_VAULT_ID" \
  --output none || true

read -r -s -p "Enter your Melissa License Key Using Credits: " MELISSA_LICENSE_KEY
echo
for attempt in {1..12}; do
  if az keyvault secret set --vault-name "$KEY_VAULT_NAME" --name "$MELISSA_SECRET_NAME" --value "$MELISSA_LICENSE_KEY" --output none 2>/dev/null; then
    break
  fi
  [[ "$attempt" -eq 12 ]] && { echo "Could not store the Melissa secret after RBAC propagation wait." >&2; exit 1; }
  sleep 10
done
unset MELISSA_LICENSE_KEY

az datafactory create \
  --resource-group "$RESOURCE_GROUP" \
  --factory-name "$DATA_FACTORY_NAME" \
  --location "$LOCATION" \
  --public-network-access Enabled \
  --output none

ADF_ID="$(az datafactory show -g "$RESOURCE_GROUP" -n "$DATA_FACTORY_NAME" --query id -o tsv)"
az resource update --ids "$ADF_ID" --set identity.type=SystemAssigned --output none
ADF_PRINCIPAL_ID="$(az resource show --ids "$ADF_ID" --query identity.principalId -o tsv)"

az role assignment create \
  --assignee-object-id "$ADF_PRINCIPAL_ID" \
  --assignee-principal-type ServicePrincipal \
  --role "Storage Blob Data Reader" \
  --scope "$DATA_STORAGE_ID" \
  --output none
az role assignment create \
  --assignee-object-id "$ADF_PRINCIPAL_ID" \
  --assignee-principal-type ServicePrincipal \
  --role "Key Vault Secrets User" \
  --scope "$KEY_VAULT_ID" \
  --output none

az functionapp create \
  --resource-group "$RESOURCE_GROUP" \
  --name "$FUNCTION_APP_NAME" \
  --storage-account "$FUNCTION_STORAGE_ACCOUNT" \
  --flexconsumption-location "$LOCATION" \
  --runtime dotnet-isolated \
  --runtime-version 10 \
  --output none

FUNCTION_PRINCIPAL_ID="$(az functionapp identity assign -g "$RESOURCE_GROUP" -n "$FUNCTION_APP_NAME" --query principalId -o tsv)"
az role assignment create \
  --assignee-object-id "$FUNCTION_PRINCIPAL_ID" \
  --assignee-principal-type ServicePrincipal \
  --role "Storage Blob Data Contributor" \
  --scope "$DATA_STORAGE_ID" \
  --output none
az role assignment create \
  --assignee-object-id "$FUNCTION_PRINCIPAL_ID" \
  --assignee-principal-type ServicePrincipal \
  --role "Key Vault Secrets User" \
  --scope "$KEY_VAULT_ID" \
  --output none

az functionapp config appsettings set \
  --resource-group "$RESOURCE_GROUP" \
  --name "$FUNCTION_APP_NAME" \
  --settings \
    "STORAGE_ACCOUNT_URL=https://${DATA_STORAGE_ACCOUNT}.blob.core.windows.net" \
    "KEY_VAULT_URL=https://${KEY_VAULT_NAME}.vault.azure.net" \
    "MELISSA_SECRET_NAME=${MELISSA_SECRET_NAME}" \
    "MELISSA_API_URL=https://address.melissadata.net/V3/WEB/GlobalAddress/doGlobalAddress" \
    "MELISSA_OPTIONS=USPreferredCityNames:ON,OutputGeo:ON" \
  --output none

echo "Provisioning completed. Configuration saved to: $CONFIG_FILE"
