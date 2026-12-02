#!/bin/bash
set -euo pipefail

APP_DIR="/app"
REPO_URL="${WEB_GIT_REPO:-https://github.com/TrackCommerce/TrackCommerce-Desenvolvimento.git}"
BRANCH="${WEB_GIT_BRANCH:-Teste}"
AUTO_PULL="${WEB_AUTO_PULL:-false}"

montar_url_git() {
    local url="$1"
    if [ -n "${GITHUB_TOKEN:-}" ] && [[ "$url" == https://* ]]; then
        echo "https://x-access-token:${GITHUB_TOKEN}@${url#https://}"
    else
        echo "$url"
    fi
}

git config --global --add safe.directory "$APP_DIR"

if [ ! -d "$APP_DIR/.git" ]; then
    echo "[WEB] Repositório não encontrado em $APP_DIR. Executando git clone (branch: $BRANCH)..."
    CLONE_URL="$(montar_url_git "$REPO_URL")"
    # Garante clone limpo mesmo se o bind mount já existir como diretório vazio
    find "$APP_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
    git clone --branch "$BRANCH" "$CLONE_URL" "$APP_DIR"
    # Remove o token da URL salva em .git/config para não persistir credencial em texto puro no disco
    if [ -n "${GITHUB_TOKEN:-}" ]; then
        git -C "$APP_DIR" remote set-url origin "$REPO_URL"
    fi
    echo "[WEB] Instalando dependências Node.js..."
    npm --prefix "$APP_DIR" install --no-audit --no-fund
elif [ "${AUTO_PULL,,}" = "true" ]; then
    echo "[WEB] WEB_AUTO_PULL=true — atualizando branch $BRANCH..."
    PULL_URL="$(montar_url_git "$REPO_URL")"
    git -C "$APP_DIR" fetch "$PULL_URL" "$BRANCH" || echo "[WEB AVISO] Falha no git fetch; iniciando com código local."
    git -C "$APP_DIR" pull --ff-only "$PULL_URL" "$BRANCH" || echo "[WEB AVISO] Falha no git pull; iniciando com código local."
    npm --prefix "$APP_DIR" install --no-audit --no-fund
fi

if [ ! -d "$APP_DIR/node_modules" ]; then
    echo "[WEB] node_modules ausente. Executando npm install..."
    npm --prefix "$APP_DIR" install --no-audit --no-fund
fi

# Não passa chaves AWS vazias para não conflitar com EC2 IAM Instance Role
if [ -z "${AWS_ACCESS_KEY_ID:-}" ]; then
    unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
fi

echo "[WEB] Iniciando TrackCommerce Web na porta ${APP_PORT:-3333} (ambiente: ${AMBIENTE_PROCESSO:-producao}, BD: ${DB_HOST:-trackcommerce-bd}:${DB_PORT:-3306}/${DB_DATABASE:-TrackCommerce})..."
cd "$APP_DIR"
exec node app.js
