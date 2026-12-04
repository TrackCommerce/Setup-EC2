#!/bin/bash
set -euo pipefail

LOG_DIR="/opt/trackcommerce-log"
REPO_URL="${JAVA_GIT_REPO:-https://github.com/TrackCommerce/TrackCommerce-Log.git}"
BRANCH="${JAVA_GIT_BRANCH:-dev}"
AUTO_PULL="${JAVA_AUTO_PULL:-false}"
ENV_CRON_FILE="/etc/trackcommerce-java.env"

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
        DB_HOST DB_PORT DB_NAME DB_DATABASE DB_USER DB_PASS DB_PASSWORD DB_URL
        AWS_REGION AWS_DEFAULT_REGION AWS_BUCKET AWS_BUCKET_GOLD GOLD_PREFIX
        USAR_BANCO USAR_S3 USAR_JIRA MODO_OFFLINE
        TELEMETRIA_MAX_MINUTOS DOWNTIME_MINUTOS JANELA_MINUTOS
        GOLD_DIR_LOCAL SILVER_DIR_LOCAL ALERTAS_DIR_LOCAL ALERTAS_JSON_LOCAL ALERTAS_S3_KEY
        RELATORIOS_SAIDA_LOCAL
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

compilar_projetos() {
    local forcar="${1:-false}"

    if [ -f "$LOG_DIR/codigo-log/pom.xml" ]; then
        if [ "$forcar" = "true" ] || { [ ! -f "$LOG_DIR/codigo-log/target/track-alertas.jar" ] && [ ! -f "$LOG_DIR/codigo-log/target/codigo-log-1.0-SNAPSHOT.jar" ]; }; then
            echo "[JAVA] Compilando motor de alertas (codigo-log)..."
            mvn -B -f "$LOG_DIR/codigo-log/pom.xml" clean package -DskipTests
        fi
    else
        echo "[JAVA AVISO] codigo-log/pom.xml não encontrado em $LOG_DIR."
    fi

    if [ -f "$LOG_DIR/codigo-relatorio/pom.xml" ]; then
        if [ "$forcar" = "true" ] || [ ! -f "$LOG_DIR/codigo-relatorio/target/track-relatorio.jar" ]; then
            echo "[JAVA] Compilando gerador de relatórios mensais (codigo-relatorio)..."
            mvn -B -f "$LOG_DIR/codigo-relatorio/pom.xml" clean package -DskipTests
        fi
    else
        echo "[JAVA AVISO] codigo-relatorio/pom.xml não encontrado na branch '$BRANCH'. Após realizar merge/pull, rode ./atualizar-java.sh."
    fi
}

git config --global --add safe.directory "$LOG_DIR"
mkdir -p /var/log/trackcommerce
touch /var/log/trackcommerce/alertas.log /var/log/trackcommerce/relatorio.log

precisa_compilar="false"
if [ ! -d "$LOG_DIR/.git" ]; then
    echo "[JAVA] Repositório não encontrado em $LOG_DIR. Executando git clone (branch: $BRANCH)..."
    CLONE_URL="$(montar_url_git "$REPO_URL")"
    find "$LOG_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
    git clone --branch "$BRANCH" "$CLONE_URL" "$LOG_DIR"
    if [ -n "${GITHUB_TOKEN:-}" ]; then
        git -C "$LOG_DIR" remote set-url origin "$REPO_URL"
    fi
    precisa_compilar="true"
elif [ -d "$LOG_DIR/.git" ]; then
    BRANCH_ATUAL="$(git -C "$LOG_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    if [ "$BRANCH_ATUAL" != "$BRANCH" ] || [ "${AUTO_PULL,,}" = "true" ]; then
        echo "[JAVA] Sincronizando repositório em $LOG_DIR (branch alvo: $BRANCH, atual: ${BRANCH_ATUAL:-desconhecida})..."
        PULL_URL="$(montar_url_git "$REPO_URL")"
        if git -C "$LOG_DIR" fetch "$PULL_URL" "$BRANCH"; then
            if [ "$BRANCH_ATUAL" != "$BRANCH" ]; then
                git -C "$LOG_DIR" checkout "$BRANCH" 2>/dev/null || git -C "$LOG_DIR" checkout -B "$BRANCH" FETCH_HEAD
                precisa_compilar="true"
            fi
            if git -C "$LOG_DIR" pull --ff-only "$PULL_URL" "$BRANCH"; then
                precisa_compilar="true"
            else
                echo "[JAVA AVISO] Falha no git pull; mantendo código local."
            fi
            if [ -n "${GITHUB_TOKEN:-}" ]; then
                git -C "$LOG_DIR" remote set-url origin "$REPO_URL"
            fi
        else
            echo "[JAVA AVISO] Falha no git fetch; mantendo código local."
        fi
    fi
fi

compilar_projetos "$precisa_compilar"
exportar_ambiente_cron

echo "[JAVA] Cron configurado:"
echo "  - Alertas (track-alertas.jar): a cada 1 minuto (* * * * *)"
echo "  - Relatório mensal (track-relatorio.jar): dia 1º de cada mês às 02:00 BRT (0 2 1 * *)"
echo "[JAVA] Iniciando daemon cron em foreground..."

exec cron -f
