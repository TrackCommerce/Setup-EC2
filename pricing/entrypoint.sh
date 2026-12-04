#!/bin/bash
set -euo pipefail

CAPTURA_DIR="/opt/trackcommerce-captura"
REPO_URL="${CAPTURA_GIT_REPO:-https://github.com/TrackCommerce/TrackCommerce-Captura.git}"
BRANCH="${CAPTURA_GIT_BRANCH:-dev}"
AUTO_PULL="${CAPTURA_AUTO_PULL:-false}"
ENV_CRON_FILE="/etc/trackcommerce-pricing.env"

montar_url_git() {
    local url="$1"
    if [ -n "${GITHUB_TOKEN:-}" ] && [[ "$url" == https://* ]]; then
        echo "https://x-access-token:${GITHUB_TOKEN}@${url#https://}"
    else
        echo "$url"
    fi
}

exportar_ambiente_cron() {
    local variaveis=(
        TZ
        API_BASE_URL API_INTERNAL_KEY API_TIMEOUT_S
        DB_HOST DB_PORT DB_NAME DB_DATABASE DB_USER DB_PASS DB_PASSWORD
        AWS_REGION AWS_DEFAULT_REGION AWS_BUCKET_GOLD GOLD_PREFIX
        DEFAULT_VALUE_PER_ESTABLISHED DEFAULT_CRITICAL_FACTOR
        FALLBACK_PER_VCPU_HOUR FALLBACK_PER_GB_RAM_HOUR FALLBACK_PER_GB_DISK_MONTH
        REPORT_DATE TRACKCOMMERCE_DIR
    )

    umask 077
    : > "$ENV_CRON_FILE"
    for var in "${variaveis[@]}"; do
        if [ -n "${!var+x}" ]; then
            printf 'export %s=%q\n' "$var" "${!var}" >> "$ENV_CRON_FILE"
        fi
    done

    # Só exporta chaves AWS se preenchidas (se vazias, deixa livre para EC2 IAM Instance Role)
    if [ -n "${AWS_ACCESS_KEY_ID:-}" ] && [ -n "${AWS_SECRET_ACCESS_KEY:-}" ]; then
        printf 'export AWS_ACCESS_KEY_ID=%q\n' "$AWS_ACCESS_KEY_ID" >> "$ENV_CRON_FILE"
        printf 'export AWS_SECRET_ACCESS_KEY=%q\n' "$AWS_SECRET_ACCESS_KEY" >> "$ENV_CRON_FILE"
        if [ -n "${AWS_SESSION_TOKEN:-}" ]; then
            printf 'export AWS_SESSION_TOKEN=%q\n' "$AWS_SESSION_TOKEN" >> "$ENV_CRON_FILE"
        fi
    fi

    chmod 600 "$ENV_CRON_FILE"
}

git config --global --add safe.directory "$CAPTURA_DIR"
mkdir -p /var/log/trackcommerce
touch /var/log/trackcommerce/pricing.log

if [ ! -d "$CAPTURA_DIR/.git" ]; then
    echo "[PRICING] Repositório não encontrado em $CAPTURA_DIR. Executando git clone (branch: $BRANCH)..."
    CLONE_URL="$(montar_url_git "$REPO_URL")"
    find "$CAPTURA_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
    git clone --branch "$BRANCH" "$CLONE_URL" "$CAPTURA_DIR"
    if [ -n "${GITHUB_TOKEN:-}" ]; then
        git -C "$CAPTURA_DIR" remote set-url origin "$REPO_URL"
    fi
elif [ -d "$CAPTURA_DIR/.git" ]; then
    BRANCH_ATUAL="$(git -C "$CAPTURA_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    if [ "$BRANCH_ATUAL" != "$BRANCH" ] || [ "${AUTO_PULL,,}" = "true" ]; then
        echo "[PRICING] Sincronizando repositório em $CAPTURA_DIR (branch alvo: $BRANCH, atual: ${BRANCH_ATUAL:-desconhecida})..."
        PULL_URL="$(montar_url_git "$REPO_URL")"
        if git -C "$CAPTURA_DIR" fetch "$PULL_URL" "$BRANCH"; then
            if [ "$BRANCH_ATUAL" != "$BRANCH" ]; then
                git -C "$CAPTURA_DIR" checkout "$BRANCH" 2>/dev/null || git -C "$CAPTURA_DIR" checkout -B "$BRANCH" FETCH_HEAD
            fi
            git -C "$CAPTURA_DIR" pull --ff-only "$PULL_URL" "$BRANCH" || echo "[PRICING AVISO] Falha no git pull; mantendo código local."
            if [ -n "${GITHUB_TOKEN:-}" ]; then
                git -C "$CAPTURA_DIR" remote set-url origin "$REPO_URL"
            fi
        else
            echo "[PRICING AVISO] Falha no git fetch; mantendo código local."
        fi
    fi
fi

if [ ! -f "$CAPTURA_DIR/pricing.py" ]; then
    echo "[PRICING AVISO] pricing.py não encontrado na branch '$BRANCH'. Após ajustar/fazer merge, rode ./atualizar-pricing.sh."
fi

exportar_ambiente_cron

echo "[PRICING] Cron configurado:"
echo "  - Precificação diária (pricing.py): todo dia às 00:00:00 BRT (0 0 * * *)"
echo "[PRICING] Iniciando daemon cron em foreground..."

exec cron -f
