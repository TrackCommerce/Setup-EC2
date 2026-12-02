#!/bin/bash
set -euo pipefail

# Garante que o usuário da aplicação (DB_USER) tenha acesso total ao banco TrackCommerce
# a partir de qualquer container da rede Docker interna (`%`) e de localhost.
if [ -n "${MYSQL_USER:-}" ] && [ -n "${MYSQL_PASSWORD:-}" ]; then
    mysql -u root -p"${MYSQL_ROOT_PASSWORD}" <<-EOSQL
        CREATE USER IF NOT EXISTS '${MYSQL_USER}'@'%' IDENTIFIED BY '${MYSQL_PASSWORD}';
        CREATE USER IF NOT EXISTS '${MYSQL_USER}'@'localhost' IDENTIFIED BY '${MYSQL_PASSWORD}';
        GRANT ALL PRIVILEGES ON \`${MYSQL_DATABASE:-TrackCommerce}\`.* TO '${MYSQL_USER}'@'%';
        GRANT ALL PRIVILEGES ON \`${MYSQL_DATABASE:-TrackCommerce}\`.* TO '${MYSQL_USER}'@'localhost';
        FLUSH PRIVILEGES;
EOSQL
    echo "[BD INIT] Permissões concedidas ao usuário '${MYSQL_USER}' no banco '${MYSQL_DATABASE:-TrackCommerce}'."
fi
