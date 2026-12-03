#!/bin/bash
set -euo pipefail

SCRIPT_PRICING="/opt/trackcommerce-captura/pricing.py"
WORKDIR_PRICING="/opt/trackcommerce-captura"
ENV_FILE="/etc/trackcommerce-pricing.env"
LOCK_FILE="/tmp/track-pricing.lock"
LOG_FILE="/var/log/trackcommerce/pricing.log"

# Rotação simples se o log ultrapassar 10 MB
if [ -f "$LOG_FILE" ] && [ "$(stat -c%s "$LOG_FILE" 2>/dev/null || echo 0)" -gt 10485760 ]; then
    mv -f "$LOG_FILE" "${LOG_FILE}.1"
    touch "$LOG_FILE"
fi

if [ -f "$ENV_FILE" ]; then
    # shellcheck disable=SC1090
    source "$ENV_FILE"
fi

if [ ! -f "$SCRIPT_PRICING" ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [PRICING AVISO] pricing.py não encontrado em $SCRIPT_PRICING. Rode ./atualizar-pricing.sh."
    exit 0
fi

# Impede sobreposição caso uma execução manual/anterior ainda esteja rodando
exec 202>"$LOCK_FILE"
if ! flock -n 202; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [PRICING] Execução anterior ainda em andamento; pulando."
    exit 0
fi

PYTHON_BIN="/usr/local/bin/python"
[ -x "$PYTHON_BIN" ] || PYTHON_BIN="$(command -v python3)"

echo "[$(date '+%Y-%m-%d %H:%M:%S')] [PRICING] Iniciando precificação diária (pricing.py)..."
cd "$WORKDIR_PRICING"
"$PYTHON_BIN" "$SCRIPT_PRICING" "$@"
echo "[$(date '+%Y-%m-%d %H:%M:%S')] [PRICING] Precificação diária concluída."
