#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT_DIR/config.env"

SOURCE_FILE="${1:-$ROOT_DIR/sample-data/$INPUT_FILE_NAME}"
if [[ ! -f "$SOURCE_FILE" ]]; then
  echo "CSV file not found: $SOURCE_FILE" >&2
  echo "Usage: $0 /absolute/path/to/address-input-melissa-lab.csv" >&2
  exit 1
fi

az storage fs file upload \
  --account-name "$DATA_STORAGE_ACCOUNT" \
  --auth-mode login \
  --file-system "$CONTAINER_NAME" \
  --path "landing/input/$INPUT_FILE_NAME" \
  --source "$SOURCE_FILE" \
  --overwrite true \
  --output none

az storage fs file show \
  --account-name "$DATA_STORAGE_ACCOUNT" \
  --auth-mode login \
  --file-system "$CONTAINER_NAME" \
  --path "landing/input/$INPUT_FILE_NAME" \
  --query '{path:name,size:contentLength,lastModified:lastModified}' \
  --output table
