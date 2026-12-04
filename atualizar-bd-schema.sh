#!/bin/bash
# ==============================================================================
# TrackCommerce — Sincronização do Schema SQL a partir do GitHub (TrackCommerce-BD)
# Clona/atualiza apps/TrackCommerce-BD e copia Script_BD2.sql para bd/init/01-schema.sql
# antes do primeiro start do container trackcommerce-bd.
# ==============================================================================
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"

# Lê apenas as chaves necessárias do .env de forma literal (evita expansão de '$')
ler_var_env() {
    local chave="$1" padrao="$2"
    if [ -f ".env" ]; then
        local linha
        linha="$(grep -E "^${chave}=" .env | tail -n 1 || true)"
        if [ -n "$linha" ]; then
            local valor="${linha#*=}"
            valor="${valor%$'\r'}"
            if [ -n "$valor" ]; then
                printf '%s' "$valor"
                return 0
            fi
        fi
    fi
    printf '%s' "$padrao"
}

BD_GIT_REPO="$(ler_var_env BD_GIT_REPO "https://github.com/TrackCommerce/TrackCommerce-BD.git")"
BD_GIT_BRANCH="${1:-$(ler_var_env BD_GIT_BRANCH "dev")}"
BD_SCHEMA_FILE="$(ler_var_env BD_SCHEMA_FILE "Script_BD2.sql")"
DB_NAME="$(ler_var_env DB_NAME "TrackCommerce")"
GITHUB_TOKEN="$(ler_var_env GITHUB_TOKEN "")"

REPO_DIR="${DIR}/apps/TrackCommerce-BD"
DEST_SCHEMA="${DIR}/bd/init/01-schema.sql"

montar_url_git() {
    local url="$1"
    if [ -n "$GITHUB_TOKEN" ] && [[ "$url" == https://* ]]; then
        printf 'https://x-access-token:%s@%s' "$GITHUB_TOKEN" "${url#https://}"
    else
        printf '%s' "$url"
    fi
}

URL_CLONE="$(montar_url_git "$BD_GIT_REPO")"
mkdir -p "${DIR}/apps" "${DIR}/bd/init"

echo "[ATUALIZAR BD SCHEMA] Sincronizando ${BD_SCHEMA_FILE} de ${BD_GIT_REPO} (branch: ${BD_GIT_BRANCH})..."

if [ ! -d "${REPO_DIR}/.git" ]; then
    rm -rf "$REPO_DIR"
    git clone --branch "$BD_GIT_BRANCH" --depth 1 "$URL_CLONE" "$REPO_DIR"
    # Remove eventual token da URL salva em .git/config
    git -C "$REPO_DIR" remote set-url origin "$BD_GIT_REPO"
else
    git -C "$REPO_DIR" remote set-url origin "$URL_CLONE"
    git -C "$REPO_DIR" fetch origin "$BD_GIT_BRANCH"
    git -C "$REPO_DIR" checkout -B "$BD_GIT_BRANCH" "origin/${BD_GIT_BRANCH}"
    git -C "$REPO_DIR" remote set-url origin "$BD_GIT_REPO"
fi

ORIGEM_SCHEMA="${REPO_DIR}/${BD_SCHEMA_FILE}"
if [ ! -s "$ORIGEM_SCHEMA" ]; then
    echo "[ERRO] Arquivo de schema não encontrado ou vazio em: ${ORIGEM_SCHEMA}" >&2
    exit 1
fi

if [[ ! "$DB_NAME" =~ ^[A-Za-z0-9_]+$ ]]; then
    echo "[ERRO] DB_NAME inválido em .env: '${DB_NAME}' (use apenas letras, números e _)." >&2
    exit 1
fi

# Remove eventuais inserts mockados de integracao (caso a branch escolhida ainda os possua)
# e adapta o nome do banco caso DB_NAME seja diferente de TrackCommerce.
awk -v db_name="$DB_NAME" '
BEGIN { em_insert_mock = 0; bloco = "" }
{
    linha = $0
    if (em_insert_mock == 0 && tolower(linha) ~ /^[[:space:]]*insert[[:space:]]+into[[:space:]]+`?integracao`?[[:space:]]*(\(|values)/) {
        em_insert_mock = 1
        bloco = linha "\n"
        if (linha ~ /;[[:space:]]*$/) {
            if (bloco !~ /JIRA-API-KEY-|troque_esta_|SEU_TOKEN_|trackcommerce\.atlassian\.net/) {
                printf "%s", bloco
            } else {
                print "-- [setup-ec2] Insert mockado de integracao removido automaticamente."
            }
            em_insert_mock = 0
            bloco = ""
        }
        next
    }
    if (em_insert_mock == 1) {
        bloco = bloco linha "\n"
        if (linha ~ /;[[:space:]]*$/) {
            if (bloco !~ /JIRA-API-KEY-|troque_esta_|SEU_TOKEN_|trackcommerce\.atlassian\.net/) {
                printf "%s", bloco
            } else {
                print "-- [setup-ec2] Insert mockado de integracao removido automaticamente."
            }
            em_insert_mock = 0
            bloco = ""
        }
        next
    }
    if (db_name != "TrackCommerce") {
        if (tolower(linha) ~ /^[[:space:]]*(drop[[:space:]]+database|create[[:space:]]+database|use)[[:space:]]+/) {
            gsub(/`TrackCommerce`/, "`" db_name "`", linha)
            gsub(/\<TrackCommerce\>/, db_name, linha)
        }
    }
    print linha
}
' "$ORIGEM_SCHEMA" > "$DEST_SCHEMA"
chmod 644 "$DEST_SCHEMA"

COMMIT_ATUAL="$(git -C "$REPO_DIR" rev-parse --short HEAD 2>/dev/null || echo 'desconhecido')"
echo "[ATUALIZAR BD SCHEMA] Concluído! ${DEST_SCHEMA} atualizado (branch ${BD_GIT_BRANCH} @ ${COMMIT_ATUAL}, banco: ${DB_NAME})."
echo "                      Obs.: o MySQL Docker aplica bd/init/01-schema.sql apenas na criação inicial do volume mysql_data."
