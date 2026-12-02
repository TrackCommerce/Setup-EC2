#!/bin/bash
set -euo pipefail

# Atualiza o código do container trackcommerce-web (git pull + npm install + restart)
# Uso:
#   ./atualizar-web.sh              # Atualiza a branch configurada no .env (padrão: Teste)
#   ./atualizar-web.sh main         # Troca/atualiza para a branch informada

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

if [ -f ".env" ]; then
    set -a
    # shellcheck disable=SC1091
    source ".env"
    set +a
fi

BRANCH="${1:-${WEB_GIT_BRANCH:-Teste}}"
REPO_URL="${WEB_GIT_REPO:-https://github.com/TrackCommerce/TrackCommerce-Desenvolvimento.git}"

if [ -n "${GITHUB_TOKEN:-}" ] && [[ "$REPO_URL" == https://* ]]; then
    PULL_URL="https://x-access-token:${GITHUB_TOKEN}@${REPO_URL#https://}"
else
    PULL_URL="$REPO_URL"
fi

echo "[ATUALIZAR WEB] Puxando branch '${BRANCH}' dentro de trackcommerce-web..."
docker exec trackcommerce-web bash -c "
    set -euo pipefail
    git config --global --add safe.directory /app
    git -C /app fetch '${PULL_URL}' '${BRANCH}'
    git -C /app checkout '${BRANCH}' 2>/dev/null || git -C /app checkout -b '${BRANCH}' FETCH_HEAD
    git -C /app pull --ff-only '${PULL_URL}' '${BRANCH}'
    npm --prefix /app install --no-audit --no-fund
"

echo "[ATUALIZAR WEB] Reiniciando container trackcommerce-web..."
docker compose restart trackcommerce-web
echo "[ATUALIZAR WEB] Concluído! Confira os logs com: docker compose logs -f --tail=50 trackcommerce-web"
