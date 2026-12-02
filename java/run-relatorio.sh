#!/bin/bash
set -euo pipefail

JAR_RELATORIO="/opt/trackcommerce-log/codigo-relatorio/target/track-relatorio.jar"
WORKDIR_RELATORIO="/opt/trackcommerce-log/codigo-relatorio"
ENV_FILE="/etc/trackcommerce-java.env"
LOCK_FILE="/tmp/track-relatorio.lock"
LOG_FILE="/var/log/trackcommerce/relatorio.log"

# Rotação simples se o log ultrapassar 10 MB
if [ -f "$LOG_FILE" ] && [ "$(stat -c%s "$LOG_FILE" 2>/dev/null || echo 0)" -gt 10485760 ]; then
    mv -f "$LOG_FILE" "${LOG_FILE}.1"
    touch "$LOG_FILE"
fi

if [ -f "$ENV_FILE" ]; then
    # shellcheck disable=SC1090
    source "$ENV_FILE"
fi

if [ ! -f "$JAR_RELATORIO" ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [RELATORIO AVISO] JAR não encontrado em $JAR_RELATORIO. Verifique se codigo-relatorio está na branch configurada e rode ./atualizar-java.sh."
    exit 0
fi

exec 201>"$LOCK_FILE"
if ! flock -n 201; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [RELATORIO] Geração anterior ainda em execução; pulando."
    exit 0
fi

JAVA_BIN="/opt/java/openjdk/bin/java"
[ -x "$JAVA_BIN" ] || JAVA_BIN="$(command -v java)"

echo "[$(date '+%Y-%m-%d %H:%M:%S')] [RELATORIO] Iniciando geração mensal de relatórios consolidados (mês anterior fechado)..."
cd "$WORKDIR_RELATORIO"
"$JAVA_BIN" -jar "$JAR_RELATORIO" "$@"
echo "[$(date '+%Y-%m-%d %H:%M:%S')] [RELATORIO] Geração concluída."
