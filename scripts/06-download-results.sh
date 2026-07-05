#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT_DIR/config.env"
DESTINATION="${1:-$ROOT_DIR/results}"
mkdir -p "$DESTINATION/curated" "$DESTINATION/rejected" "$DESTINATION/archive"

az storage fs directory download --account-name "$DATA_STORAGE_ACCOUNT" --auth-mode login \
  --file-system "$CONTAINER_NAME" --source-path curated/output --destination-path "$DESTINATION/curated" --recursive --output none
az storage fs directory download --account-name "$DATA_STORAGE_ACCOUNT" --auth-mode login \
  --file-system "$CONTAINER_NAME" --source-path rejected/error --destination-path "$DESTINATION/rejected" --recursive --output none
az storage fs directory download --account-name "$DATA_STORAGE_ACCOUNT" --auth-mode login \
  --file-system "$CONTAINER_NAME" --source-path landing/archive --destination-path "$DESTINATION/archive" --recursive --output none

echo "Downloaded results to: $DESTINATION"
