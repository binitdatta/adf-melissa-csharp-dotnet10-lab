#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT_DIR/config.env"
read -r -p "Delete resource group '$RESOURCE_GROUP' and every resource inside it? Type DELETE: " ANSWER
[[ "$ANSWER" == "DELETE" ]] || { echo "Cleanup cancelled."; exit 0; }
az group delete --name "$RESOURCE_GROUP" --yes --no-wait
echo "Resource-group deletion submitted."
