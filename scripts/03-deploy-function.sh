#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT_DIR/config.env"

for cmd in dotnet zip; do
  command -v "$cmd" >/dev/null || { echo "Required command not found: $cmd" >&2; exit 1; }
done

PROJECT="$ROOT_DIR/function_app/AddressCleansing.Functions.csproj"
PUBLISH_DIR="$ROOT_DIR/function_app/publish"
PACKAGE="$ROOT_DIR/function_app.zip"
rm -rf "$PUBLISH_DIR"
rm -f "$PACKAGE"

dotnet publish "$PROJECT" \
  --configuration Release \
  --output "$PUBLISH_DIR" \
  --no-self-contained

(
  cd "$PUBLISH_DIR"
  zip -qr "$PACKAGE" .
)

az functionapp deployment source config-zip \
  --resource-group "$RESOURCE_GROUP" \
  --name "$FUNCTION_APP_NAME" \
  --src "$PACKAGE" \
  --build-remote false \
  --output none

FUNCTION_KEY="$(python3 - <<'PY'
import secrets
print(secrets.token_urlsafe(48))
PY
)"
az functionapp keys set \
  --resource-group "$RESOURCE_GROUP" \
  --name "$FUNCTION_APP_NAME" \
  --key-type functionKeys \
  --key-name adf-orchestrator \
  --key-value "$FUNCTION_KEY" \
  --output none

az keyvault secret set \
  --vault-name "$KEY_VAULT_NAME" \
  --name "$FUNCTION_KEY_SECRET_NAME" \
  --value "$FUNCTION_KEY" \
  --output none
unset FUNCTION_KEY

echo "C# .NET 10 Function deployed and its invocation key stored in Key Vault."
echo "Endpoint: https://${FUNCTION_APP_NAME}.azurewebsites.net/api/cleanse-addresses"
