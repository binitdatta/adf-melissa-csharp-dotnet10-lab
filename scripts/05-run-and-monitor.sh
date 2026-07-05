#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT_DIR/config.env"

RUN_ID="$(az datafactory pipeline create-run \
  --resource-group "$RESOURCE_GROUP" \
  --factory-name "$DATA_FACTORY_NAME" \
  --name pl_adls_melissa_address_cleansing \
  --parameters "{\"InputFileName\":\"$INPUT_FILE_NAME\"}" \
  --query runId -o tsv)"

echo "Pipeline run ID: $RUN_ID"

while true; do
  STATUS="$(az datafactory pipeline-run show \
    --resource-group "$RESOURCE_GROUP" \
    --factory-name "$DATA_FACTORY_NAME" \
    --run-id "$RUN_ID" \
    --query status -o tsv)"
  echo "$(date '+%H:%M:%S')  $STATUS"
  case "$STATUS" in
    Succeeded|Failed|Cancelled) break ;;
  esac
  sleep 15
done

az datafactory pipeline-run show \
  --resource-group "$RESOURCE_GROUP" \
  --factory-name "$DATA_FACTORY_NAME" \
  --run-id "$RUN_ID" \
  --query '{status:status,runStart:runStart,runEnd:runEnd,message:message}' \
  --output jsonc

if [[ "$STATUS" != "Succeeded" ]]; then
  exit 1
fi

printf '\nCurated output files:\n'
az storage fs file list \
  --account-name "$DATA_STORAGE_ACCOUNT" \
  --auth-mode login \
  --file-system "$CONTAINER_NAME" \
  --path curated/output \
  --query '[].{name:name,size:contentLength,lastModified:lastModified}' \
  --output table

printf '\nRejected/error files:\n'
az storage fs file list \
  --account-name "$DATA_STORAGE_ACCOUNT" \
  --auth-mode login \
  --file-system "$CONTAINER_NAME" \
  --path rejected/error \
  --query '[].{name:name,size:contentLength,lastModified:lastModified}' \
  --output table

printf '\nArchived input files:\n'
az storage fs file list \
  --account-name "$DATA_STORAGE_ACCOUNT" \
  --auth-mode login \
  --file-system "$CONTAINER_NAME" \
  --path landing/archive \
  --query '[].{name:name,size:contentLength,lastModified:lastModified}' \
  --output table
