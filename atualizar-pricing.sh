#!/bin/bash
set -euo pipefail

# Atualiza o código do container trackcommerce-pricing (git pull + validação de sintaxe)
# Uso:
#   ./atualizar-pricing.sh          # Atualiza a branch configurada no .env (padrão: dev)
#   ./atualizar-pricing.sh main     # Troca/atualiza para a branch informada

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

if [ -f ".env" ]; then
    set -a
    # shellcheck disable=SC1091
    source ".env"
    set +a
fi

BRANCH="${1:-${CAPTURA_GIT_BRANCH:-dev}}"
REPO_URL="${CAPTURA_GIT_REPO:-https://github.com/TrackCommerce/TrackCommerce-Captura.git}"

if [ -n "${GITHUB_TOKEN:-}" ] && [[ "$REPO_URL" == https://* ]]; then
    PULL_URL="https://x-access-token:${GITHUB_TOKEN}@${REPO_URL#https://}"
else
    PULL_URL="$REPO_URL"
fi

echo "[ATUALIZAR PRICING] Puxando branch '${BRANCH}' dentro de trackcommerce-pricing..."
docker exec trackcommerce-pricing bash -c "
    set -euo pipefail
    git config --global --add safe.directory /opt/trackcommerce-captura
    git -C /opt/trackcommerce-captura fetch '${PULL_URL}' '${BRANCH}'
    git -C /opt/trackcommerce-captura checkout '${BRANCH}' 2>/dev/null || git -C /opt/trackcommerce-captura checkout -b '${BRANCH}' FETCH_HEAD
    git -C /opt/trackcommerce-captura pull --ff-only '${PULL_URL}' '${BRANCH}'

    if [ -f /opt/trackcommerce-captura/pricing.py ]; then
        echo '[ATUALIZAR PRICING] Validando sintaxe de pricing.py...'
        python -m py_compile /opt/trackcommerce-captura/pricing.py
    else
        echo '[ATUALIZAR PRICING AVISO] pricing.py não existe nesta branch (${BRANCH}).'
    fi
"

echo "[ATUALIZAR PRICING] Concluído! O cron das 00:00:00 passará a usar o novo pricing.py automaticamente."
