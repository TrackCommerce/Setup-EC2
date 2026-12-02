#!/bin/bash
set -euo pipefail

JAR_ALERTAS=""
if [ -f "/opt/trackcommerce-log/codigo-log/target/track-alertas.jar" ]; then
    JAR_ALERTAS="/opt/trackcommerce-log/codigo-log/target/track-alertas.jar"
elif [ -f "/opt/trackcommerce-log/codigo-log/target/codigo-log-1.0-SNAPSHOT.jar" ]; then
    JAR_ALERTAS="/opt/trackcommerce-log/codigo-log/target/codigo-log-1.0-SNAPSHOT.jar"
fi
WORKDIR_ALERTAS="/opt/trackcommerce-log/codigo-log"
ENV_FILE="/etc/trackcommerce-java.env"
LOCK_FILE="/tmp/track-alertas.lock"
LOG_FILE="/var/log/trackcommerce/alertas.log"

# Rotação simples se o log ultrapassar 10 MB
if [ -f "$LOG_FILE" ] && [ "$(stat -c%s "$LOG_FILE" 2>/dev/null || echo 0)" -gt 10485760 ]; then
    mv -f "$LOG_FILE" "${LOG_FILE}.1"
    touch "$LOG_FILE"
fi

if [ -f "$ENV_FILE" ]; then
    # shellcheck disable=SC1090
    source "$ENV_FILE"
fi

if [ -z "$JAR_ALERTAS" ] || [ ! -f "$JAR_ALERTAS" ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [ALERTAS AVISO] JAR não encontrado em ${WORKDIR_ALERTAS}/target/. Rode ./atualizar-java.sh."
    exit 0
fi

# Impede sobreposição caso o ciclo anterior ainda esteja em execução
exec 200>"$LOCK_FILE"
if ! flock -n 200; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [ALERTAS] Ciclo anterior ainda em execução; pulando este minuto."
    exit 0
fi

JAVA_BIN="/opt/java/openjdk/bin/java"
[ -x "$JAVA_BIN" ] || JAVA_BIN="$(command -v java)"

echo "[$(date '+%Y-%m-%d %H:%M:%S')] [ALERTAS] Iniciando ciclo de verificação..."
cd "$WORKDIR_ALERTAS"
"$JAVA_BIN" -jar "$JAR_ALERTAS" "$@"
echo "[$(date '+%Y-%m-%d %H:%M:%S')] [ALERTAS] Ciclo concluído."
