#!/bin/bash
set -euo pipefail

# Atualiza o código do container trackcommerce-java (git pull + mvn clean package dos 2 JARs)
# Uso:
#   ./atualizar-java.sh             # Atualiza a branch configurada no .env (padrão: Teste)
#   ./atualizar-java.sh dev         # Troca/atualiza para a branch informada (ex.: dev)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

if [ -f ".env" ]; then
    set -a
    # shellcheck disable=SC1091
    source ".env"
    set +a
fi

BRANCH="${1:-${JAVA_GIT_BRANCH:-dev}}"
REPO_URL="${JAVA_GIT_REPO:-https://github.com/TrackCommerce/TrackCommerce-Log.git}"

if [ -n "${GITHUB_TOKEN:-}" ] && [[ "$REPO_URL" == https://* ]]; then
    PULL_URL="https://x-access-token:${GITHUB_TOKEN}@${REPO_URL#https://}"
else
    PULL_URL="$REPO_URL"
fi

echo "[ATUALIZAR JAVA] Puxando branch '${BRANCH}' e recompilando JARs em trackcommerce-java..."
docker exec trackcommerce-java bash -c "
    set -euo pipefail
    git config --global --add safe.directory /opt/trackcommerce-log
    git -C /opt/trackcommerce-log fetch '${PULL_URL}' '${BRANCH}'
    git -C /opt/trackcommerce-log checkout '${BRANCH}' 2>/dev/null || git -C /opt/trackcommerce-log checkout -b '${BRANCH}' FETCH_HEAD
    git -C /opt/trackcommerce-log pull --ff-only '${PULL_URL}' '${BRANCH}'

    if [ -f /opt/trackcommerce-log/codigo-log/pom.xml ]; then
        echo '[ATUALIZAR JAVA] Compilando track-alertas.jar...'
        mvn -B -f /opt/trackcommerce-log/codigo-log/pom.xml clean package -DskipTests
    fi

    if [ -f /opt/trackcommerce-log/codigo-relatorio/pom.xml ]; then
        echo '[ATUALIZAR JAVA] Compilando track-relatorio.jar...'
        mvn -B -f /opt/trackcommerce-log/codigo-relatorio/pom.xml clean package -DskipTests
    else
        echo '[ATUALIZAR JAVA AVISO] codigo-relatorio não existe nesta branch (${BRANCH}).'
    fi
"

echo "[ATUALIZAR JAVA] Concluído! O cron passará a usar os novos JARs automaticamente."
