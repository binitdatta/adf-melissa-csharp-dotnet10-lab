#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT_DIR/config.env"

az extension add --name datafactory --upgrade --yes --output none
RENDER_DIR="$ROOT_DIR/.rendered"
rm -rf "$RENDER_DIR"
mkdir -p "$RENDER_DIR"

render() {
  local source_file="$1"
  local target_file="$2"
  sed \
    -e "s/__DATA_STORAGE_ACCOUNT__/${DATA_STORAGE_ACCOUNT}/g" \
    -e "s/__CONTAINER_NAME__/${CONTAINER_NAME}/g" \
    -e "s/__KEY_VAULT_NAME__/${KEY_VAULT_NAME}/g" \
    -e "s/__FUNCTION_KEY_SECRET_NAME__/${FUNCTION_KEY_SECRET_NAME}/g" \
    -e "s/__FUNCTION_APP_NAME__/${FUNCTION_APP_NAME}/g" \
    "$source_file" > "$target_file"
  python3 -m json.tool "$target_file" >/dev/null
}

render "$ROOT_DIR/adf/linkedService/ls_adls.json.template" "$RENDER_DIR/ls_adls.json"
render "$ROOT_DIR/adf/dataset/ds_input_binary.json.template" "$RENDER_DIR/ds_input_binary.json"
render "$ROOT_DIR/adf/pipeline/pl_address_cleansing.json.template" "$RENDER_DIR/pl_address_cleansing.json"

az datafactory linked-service create \
  --resource-group "$RESOURCE_GROUP" \
  --factory-name "$DATA_FACTORY_NAME" \
  --name ls_adls_address_cleansing \
  --properties "@$RENDER_DIR/ls_adls.json" \
  --output none

az datafactory dataset create \
  --resource-group "$RESOURCE_GROUP" \
  --factory-name "$DATA_FACTORY_NAME" \
  --name ds_adls_input_binary \
  --properties "@$RENDER_DIR/ds_input_binary.json" \
  --output none

az datafactory pipeline create \
  --resource-group "$RESOURCE_GROUP" \
  --factory-name "$DATA_FACTORY_NAME" \
  --name pl_adls_melissa_address_cleansing \
  --pipeline "@$RENDER_DIR/pl_address_cleansing.json" \
  --output none

az datafactory pipeline show \
  --resource-group "$RESOURCE_GROUP" \
  --factory-name "$DATA_FACTORY_NAME" \
  --name pl_adls_melissa_address_cleansing \
  --query '{name:name,activities:length(activities)}' \
  --output table
