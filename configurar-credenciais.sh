#!/bin/bash
set -euo pipefail

# ==============================================================================
# TrackCommerce — Assistente Interativo de Credenciais e Configuração (EC2)
#
# Configura:
#   - Senhas e usuário do MySQL (trackcommerce-bd)
#   - Porta, URL dos agentes, API_INTERNAL_KEY e branches Git (Web + Java)
#   - Token GitHub opcional (se repositórios forem privados)
#   - AWS S3 Bucket Gold (IAM Role da EC2 OU chaves temporárias AWS Academy)
#   - Jira e Slack (salvos diretamente na tabela `integracao` do MySQL!)
#
# Uso:
#   ./configurar-credenciais.sh                  # Atualiza .env, sobe/recarrega containers e aplica Jira/Slack no BD
#   ./configurar-credenciais.sh --apenas-env     # Gera/atualiza .env (usado internamente pelo setup-ec2.sh)
#   ./configurar-credenciais.sh --aplicar-jira <arquivo_temp>  # Aplica Jira/Slack no container MySQL saudável
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/.env"
ENV_EXAMPLE="${SCRIPT_DIR}/.env.example"

MODO="completo"
JIRA_TMP_OUT=""
JIRA_TMP_IN=""

while [ $# -gt 0 ]; do
    case "$1" in
        --apenas-env)
            MODO="apenas-env"
            shift
            ;;
        --jira-out)
            JIRA_TMP_OUT="${2:-}"
            shift 2
            ;;
        --aplicar-jira)
            MODO="aplicar-jira"
            JIRA_TMP_IN="${2:-}"
            shift 2
            ;;
        --sincronizar-bd)
            MODO="sincronizar-bd"
            shift
            ;;
        *)
            echo "[ERRO] Argumento desconhecido: $1"
            exit 1
            ;;
    esac
done

carregar_env_seguro() {
    local arquivo="$1"
    [ -f "$arquivo" ] || return 0
    while IFS= read -r linha || [ -n "$linha" ]; do
        linha="${linha%$'\r'}"
        [[ -z "$linha" || "$linha" =~ ^[[:space:]]*# ]] && continue
        if [[ "$linha" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
            local chave="${BASH_REMATCH[1]}"
            local valor="${BASH_REMATCH[2]}"
            # Remove aspas simples ou duplas externas se houver
            if [[ "$valor" =~ ^\'(.*)\'$ ]]; then
                valor="${BASH_REMATCH[1]}"
            elif [[ "$valor" =~ ^\"(.*)\"$ ]]; then
                valor="${BASH_REMATCH[1]}"
            fi
            export "${chave}=${valor}"
        fi
    done < "$arquivo"
}

gerar_segredo() {
    local bytes="${1:-16}"
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex "$bytes"
    else
        tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$((bytes * 2))"
    fi
}

escapar_sql() {
    local v="$1"
    v="${v//\\/\\\\}"
    v="${v//\'/\'\'}"
    printf '%s' "$v"
}

escapar_env() {
    local v="$1"
    # Remove quebras de linha acidentais ao colar tokens
    v="${v//$'\r'/}"
    v="${v//$'\n'/}"
    printf '%s' "$v"
}

eh_placeholder() {
    local v="${1:-}"
    case "$v" in
        ""|troque_esta_*|seu-bucket-*|http://SEU_IP_PUBLICO_EC2*) return 0 ;;
        *) return 1 ;;
    esac
}

normalizar_url_api() {
    local v
    v="$(escapar_env "${1:-}")"
    v="${v#"${v%%[![:space:]]*}"}"
    v="${v%"${v##*[![:space:]]}"}"
    while [[ "$v" == */ ]]; do
        v="${v%/}"
    done
    [ -z "$v" ] && return 0
    if [[ ! "$v" =~ ^[a-zA-Z][a-zA-Z0-9+.-]*:// ]]; then
        while [[ "$v" == /* ]]; do
            v="${v#/}"
        done
        v="http://${v}"
    fi
    printf '%s' "$v"
}

detectar_ip_publico_ec2() {
    local token ip
    token="$(curl -fsS --connect-timeout 2 -X PUT 'http://169.254.169.254/latest/api/token' \
        -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' 2>/dev/null || true)"
    if [ -n "$token" ]; then
        ip="$(curl -fsS --connect-timeout 2 -H "X-aws-ec2-metadata-token: ${token}" \
            'http://169.254.169.254/latest/meta-data/public-ipv4' 2>/dev/null || true)"
        if [ -n "$ip" ]; then
            printf '%s' "$ip"
            return 0
        fi
    fi
    return 1
}

perguntar() {
    local prompt="$1"
    local padrao="${2:-}"
    local resposta=""
    if [ -n "$padrao" ]; then
        read -r -p "${prompt} [${padrao}]: " resposta </dev/tty
    else
        read -r -p "${prompt}: " resposta </dev/tty
    fi
    resposta="$(escapar_env "$resposta")"
    # Remove espaços extras nas extremidades para evitar falhas acidentais ao colar valores
    resposta="${resposta#"${resposta%%[![:space:]]*}"}"
    resposta="${resposta%"${resposta##*[![:space:]]}"}"
    if [ -z "$resposta" ]; then
        printf '%s' "$padrao"
    else
        printf '%s' "$resposta"
    fi
}

perguntar_secreto() {
    local prompt="$1"
    local atual="${2:-}"
    local gerar_se_vazio="${3:-false}"
    local resposta=""

    if [ -n "$atual" ] && ! eh_placeholder "$atual"; then
        read -r -s -p "${prompt} [Enter para manter valor atual]: " resposta </dev/tty
        echo "" >/dev/tty
        resposta="$(escapar_env "$resposta")"
        if [ -z "$resposta" ]; then
            printf '%s' "$atual"
        else
            printf '%s' "$resposta"
        fi
        return 0
    fi

    if [ "$gerar_se_vazio" = "true" ]; then
        read -r -s -p "${prompt} [Enter para gerar automaticamente]: " resposta </dev/tty
        echo "" >/dev/tty
        resposta="$(escapar_env "$resposta")"
        if [ -z "$resposta" ]; then
            gerar_segredo 16
        else
            printf '%s' "$resposta"
        fi
    else
        read -r -s -p "${prompt}: " resposta </dev/tty
        echo "" >/dev/tty
        printf '%s' "$(escapar_env "$resposta")"
    fi
}

perguntar_sim_nao() {
    local prompt="$1"
    local padrao="${2:-S}"
    local sufixo="[S/n]"
    [ "${padrao^^}" = "N" ] && sufixo="[s/N]"
    local resposta=""
    read -r -p "${prompt} ${sufixo}: " resposta </dev/tty
    resposta="${resposta:-$padrao}"
    case "${resposta^^}" in
        S|SIM|Y|YES) return 0 ;;
        *) return 1 ;;
    esac
}

aguardar_bd_saudavel() {
    local tentativas=30
    echo "[BD] Aguardando container 'trackcommerce-bd' ficar saudável..."
    for ((i = 1; i <= tentativas; i++)); do
        local status
        status="$(docker inspect -f '{{.State.Health.Status}}' trackcommerce-bd 2>/dev/null || echo "starting")"
        if [ "$status" = "healthy" ]; then
            echo "[BD] Container 'trackcommerce-bd' está saudável!"
            return 0
        fi
        sleep 2
    done
    echo "[AVISO] Tempo esgotado aguardando 'trackcommerce-bd' ficar healthy (status: ${status:-desconhecido})."
    return 1
}

eh_token_jira_invalido() {
    local v="${1:-}"
    case "$v" in
        ""|JIRA-API-KEY-*|troque_esta_*|SEU_TOKEN_*) return 0 ;;
        *) return 1 ;;
    esac
}

aplicar_integracao_jira_mysql() {
    local arquivo_jira="$1"
    if [ ! -f "$arquivo_jira" ]; then
        return 0
    fi

    # shellcheck disable=SC1090
    source "$arquivo_jira"
    if [ "${CONFIGURAR_JIRA_BD:-false}" != "true" ]; then
        return 0
    fi

    if eh_token_jira_invalido "${JIRA_TOKEN_BD:-}" || [ -z "${JIRA_URL_BD:-}" ] || [ -z "${JIRA_EMAIL_BD:-}" ] || [ -z "${JIRA_PROJECT_KEY_BD:-}" ]; then
        echo "[JIRA/SLACK AVISO] Credenciais reais do Jira incompletas ou ausentes; nenhum registro inserido na tabela 'integracao'."
        return 0
    fi

    if [ -f "$ENV_FILE" ]; then
        carregar_env_seguro "$ENV_FILE"
    fi

    if ! aguardar_bd_saudavel; then
        echo "[ERRO] Não foi possível aplicar credenciais do Jira/Slack no MySQL agora."
        echo "       Após o banco subir, rode novamente: ./configurar-credenciais.sh"
        return 1
    fi

    local db_nome="${DB_NAME:-TrackCommerce}"
    if [[ ! "$db_nome" =~ ^[A-Za-z0-9_]+$ ]]; then
        echo "[ERRO] DB_NAME inválido: '${db_nome}'."
        return 1
    fi

    local url_sql email_sql token_sql proj_sql slack_sql slack_expr
    url_sql="$(escapar_sql "${JIRA_URL_BD:-}")"
    email_sql="$(escapar_sql "${JIRA_EMAIL_BD:-}")"
    token_sql="$(escapar_sql "${JIRA_TOKEN_BD:-}")"
    proj_sql="$(escapar_sql "${JIRA_PROJECT_KEY_BD:-}")"
    slack_sql="$(escapar_sql "${SLACK_WEBHOOK_BD:-}")"

    if [ -n "${SLACK_WEBHOOK_BD:-}" ]; then
        slack_expr="'${slack_sql}'"
    else
        slack_expr="NULL"
    fi

    local sql_limpeza="DELETE FROM \`${db_nome}\`.\`integracao\` WHERE codigo_api LIKE 'JIRA-API-KEY-%' OR codigo_api LIKE 'troque_esta_%' OR codigo_api LIKE 'SEU_TOKEN_%';"
    local sql=""
    if [ "${JIRA_ALVO_EMPRESA:-todas}" = "todas" ]; then
        sql="
${sql_limpeza}
INSERT INTO \`${db_nome}\`.\`integracao\` (fk_empresa, codigo_api, jira_url, jira_email, jira_project_key, slack_webhook)
SELECT e.id_empresa, '${token_sql}', '${url_sql}', '${email_sql}', '${proj_sql}', ${slack_expr}
FROM \`${db_nome}\`.\`empresa\` e
WHERE e.id_empresa > 1
ON DUPLICATE KEY UPDATE
    codigo_api = VALUES(codigo_api),
    jira_url = VALUES(jira_url),
    jira_email = VALUES(jira_email),
    jira_project_key = VALUES(jira_project_key),
    slack_webhook = VALUES(slack_webhook);
"
    else
        local fk_emp
        fk_emp="$(printf '%s' "${JIRA_ALVO_EMPRESA}" | tr -cd '0-9')"
        if [ -z "$fk_emp" ]; then
            echo "[ERRO] ID de empresa inválido para integração Jira/Slack."
            return 1
        fi
        sql="
${sql_limpeza}
INSERT INTO \`${db_nome}\`.\`integracao\` (fk_empresa, codigo_api, jira_url, jira_email, jira_project_key, slack_webhook)
VALUES (${fk_emp}, '${token_sql}', '${url_sql}', '${email_sql}', '${proj_sql}', ${slack_expr})
ON DUPLICATE KEY UPDATE
    codigo_api = VALUES(codigo_api),
    jira_url = VALUES(jira_url),
    jira_email = VALUES(jira_email),
    jira_project_key = VALUES(jira_project_key),
    slack_webhook = VALUES(slack_webhook);
"
    fi

    printf '%s\n' "$sql" | docker exec -i trackcommerce-bd bash -c "MYSQL_PWD=\"\$MYSQL_ROOT_PASSWORD\" mysql -u root \"${db_nome}\""
    echo "[JIRA/SLACK] Credenciais aplicadas na tabela '${db_nome}.integracao' (alvo: ${JIRA_ALVO_EMPRESA:-todas})."
    docker exec trackcommerce-bd bash -c "MYSQL_PWD=\"\$MYSQL_ROOT_PASSWORD\" mysql -u root \"${db_nome}\" -e \"SELECT fk_empresa, jira_url, jira_email, jira_project_key, COALESCE(slack_webhook, '') AS slack_webhook FROM integracao ORDER BY fk_empresa;\"" || true
}

sincronizar_usuario_bd_mysql() {
    if [ -f "$ENV_FILE" ]; then
        carregar_env_seguro "$ENV_FILE"
    fi

    local db_nome="${DB_NAME:-TrackCommerce}"
    local db_user="${DB_USER:-trackcommerce_app}"
    local db_pass="${DB_PASSWORD:-}"

    if [ -z "$db_user" ] || [ -z "$db_pass" ]; then
        echo "[BD AVISO] DB_USER ou DB_PASSWORD ausente no .env; pulando sincronização de usuário MySQL."
        return 0
    fi

    if ! aguardar_bd_saudavel; then
        echo "[ERRO] Não foi possível sincronizar o usuário '${db_user}' no MySQL agora."
        return 1
    fi

    local user_sql pass_sql
    user_sql="$(escapar_sql "$db_user")"
    pass_sql="$(escapar_sql "$db_pass")"

    local sql="
CREATE USER IF NOT EXISTS '${user_sql}'@'%' IDENTIFIED BY '${pass_sql}';
ALTER USER '${user_sql}'@'%' IDENTIFIED BY '${pass_sql}';
CREATE USER IF NOT EXISTS '${user_sql}'@'localhost' IDENTIFIED BY '${pass_sql}';
ALTER USER '${user_sql}'@'localhost' IDENTIFIED BY '${pass_sql}';
GRANT ALL PRIVILEGES ON \`${db_nome}\`.* TO '${user_sql}'@'%';
GRANT ALL PRIVILEGES ON \`${db_nome}\`.* TO '${user_sql}'@'localhost';
FLUSH PRIVILEGES;
"
    printf '%s\n' "$sql" | docker exec -i trackcommerce-bd bash -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -u root'
    echo "[BD] Usuário '${db_user}'@'%' e permissões em '${db_nome}' sincronizados com o .env."
}

if [ "$MODO" = "sincronizar-bd" ]; then
    sincronizar_usuario_bd_mysql
    exit 0
fi

if [ "$MODO" = "aplicar-jira" ]; then
    aplicar_integracao_jira_mysql "$JIRA_TMP_IN"
    exit 0
fi

# Carrega valores existentes (.env se houver, senão .env.example)
if [ -f "$ENV_FILE" ]; then
    carregar_env_seguro "$ENV_FILE"
elif [ -f "$ENV_EXAMPLE" ]; then
    carregar_env_seguro "$ENV_EXAMPLE"
fi

echo ""
echo "======================================================================"
echo "  TrackCommerce — Configuração Interativa de Credenciais"
echo "  (Pressione Enter para aceitar o valor padrão entre colchetes)"
echo "======================================================================"

# ----------------------------------------------------------------------
# 1. BANCO DE DADOS MYSQL
# ----------------------------------------------------------------------
echo ""
echo "--- [1/5] Banco de Dados MySQL (container: trackcommerce-bd) ---"
DB_NAME="$(perguntar "Nome do banco de dados" "${DB_NAME:-TrackCommerce}")"
DB_USER="$(perguntar "Usuário MySQL da aplicação" "${DB_USER:-trackcommerce_app}")"
DB_PASSWORD="$(perguntar_secreto "Senha do usuário MySQL (${DB_USER})" "${DB_PASSWORD:-}" "true")"
MYSQL_ROOT_PASSWORD="$(perguntar_secreto "Senha do root do MySQL" "${MYSQL_ROOT_PASSWORD:-}" "true")"
BD_BIND_IP="${BD_BIND_IP:-127.0.0.1}"
BD_EXTERNAL_PORT="${BD_EXTERNAL_PORT:-3306}"

# ----------------------------------------------------------------------
# 2. APLICAÇÃO WEB E REPOSITÓRIOS GIT
# ----------------------------------------------------------------------
echo ""
echo "--- [2/5] Aplicação Web, API e Git ---"
WEB_EXTERNAL_PORT="$(perguntar "Porta pública HTTP da aplicação Web na EC2" "${WEB_EXTERNAL_PORT:-80}")"
APP_PORT="${APP_PORT:-3333}"
AMBIENTE_PROCESSO="${AMBIENTE_PROCESSO:-producao}"

IP_SUGERIDO=""
if eh_placeholder "${AGENT_API_URL:-}"; then
    IP_EC2="$(detectar_ip_publico_ec2 || true)"
    if [ -n "$IP_EC2" ]; then
        if [ "$WEB_EXTERNAL_PORT" = "80" ]; then
            IP_SUGERIDO="http://${IP_EC2}"
        else
            IP_SUGERIDO="http://${IP_EC2}:${WEB_EXTERNAL_PORT}"
        fi
    else
        IP_SUGERIDO="http://SEU_IP_PUBLICO_EC2"
    fi
else
    IP_SUGERIDO="$(normalizar_url_api "$AGENT_API_URL")"
fi

AGENT_API_URL="$(normalizar_url_api "$(perguntar "URL pública da API para os agentes coletores" "$IP_SUGERIDO")")"

CHAVE_LAMBDA_GERADA="false"
if eh_placeholder "${API_INTERNAL_KEY:-}"; then
    API_INTERNAL_KEY="$(perguntar_secreto "Chave interna da API (API_INTERNAL_KEY usada pela Lambda ETL)" "" "true")"
    CHAVE_LAMBDA_GERADA="true"
else
    API_INTERNAL_KEY="$(perguntar_secreto "Chave interna da API (API_INTERNAL_KEY usada pela Lambda ETL)" "${API_INTERNAL_KEY}" "false")"
fi

BD_GIT_REPO="${BD_GIT_REPO:-https://github.com/TrackCommerce/TrackCommerce-BD.git}"
BD_GIT_BRANCH="$(perguntar "Branch do TrackCommerce-BD (schema SQL)" "${BD_GIT_BRANCH:-dev}")"
BD_SCHEMA_FILE="${BD_SCHEMA_FILE:-Script_BD2.sql}"
WEB_GIT_REPO="${WEB_GIT_REPO:-https://github.com/TrackCommerce/TrackCommerce-Desenvolvimento.git}"
WEB_GIT_BRANCH="$(perguntar "Branch do TrackCommerce-Desenvolvimento" "${WEB_GIT_BRANCH:-Teste}")"
JAVA_GIT_REPO="${JAVA_GIT_REPO:-https://github.com/TrackCommerce/TrackCommerce-Log.git}"
JAVA_GIT_BRANCH="$(perguntar "Branch do TrackCommerce-Log (Java)" "${JAVA_GIT_BRANCH:-dev}")"
CAPTURA_GIT_REPO="${CAPTURA_GIT_REPO:-https://github.com/TrackCommerce/TrackCommerce-Captura.git}"
CAPTURA_GIT_BRANCH="$(perguntar "Branch do TrackCommerce-Captura (pricing.py)" "${CAPTURA_GIT_BRANCH:-dev}")"

if perguntar_sim_nao "Os repositórios no GitHub são privados (precisam de GITHUB_TOKEN)?" "N"; then
    GITHUB_TOKEN="$(perguntar_secreto "GitHub Personal Access Token (GITHUB_TOKEN)" "${GITHUB_TOKEN:-}" "false")"
else
    GITHUB_TOKEN=""
fi

# ----------------------------------------------------------------------
# 3. AWS S3 (BUCKET GOLD)
# ----------------------------------------------------------------------
echo ""
echo "--- [3/5] AWS S3 (Bucket Gold) ---"
AWS_REGION="$(perguntar "Região AWS (ex.: us-east-1, sem letra de zona)" "${AWS_REGION:-us-east-1}")"
if [[ "$AWS_REGION" =~ ^([a-z]{2}-[a-z]+-[0-9]+)[a-z]$ ]]; then
    echo "      [AVISO] '${AWS_REGION}' é uma Zona de Disponibilidade (AZ). Ajustando automaticamente para região '${BASH_REMATCH[1]}'."
    AWS_REGION="${BASH_REMATCH[1]}"
fi

BUCKET_PADRAO=""
if ! eh_placeholder "${AWS_BUCKET_GOLD:-}"; then
    BUCKET_PADRAO="${AWS_BUCKET_GOLD}"
elif ! eh_placeholder "${AWS_BUCKET:-}"; then
    BUCKET_PADRAO="${AWS_BUCKET}"
fi
AWS_BUCKET="$(perguntar "Nome do Bucket S3 Gold" "$BUCKET_PADRAO")"
AWS_BUCKET_GOLD="$AWS_BUCKET"
BUCKET_BRONZE_PADRAO=""
if ! eh_placeholder "${AWS_BUCKET_BRONZE:-}"; then
    BUCKET_BRONZE_PADRAO="${AWS_BUCKET_BRONZE}"
fi
AWS_BUCKET_BRONZE="$(perguntar "Nome do Bucket S3 Bronze (embutido no script-escrita.py baixado pelo portal)" "$BUCKET_BRONZE_PADRAO")"
GOLD_PREFIX="$(perguntar "Prefixo interno no Bucket Gold (vazio se arquivos ficam na raiz)" "${GOLD_PREFIX:-}")"

echo "      Credenciais AWS (usadas pelos containers e embutidas no script-escrita.py das instâncias):"
if perguntar_sim_nao "Deseja informar AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY e AWS_SESSION_TOKEN no .env?" "S"; then
    AWS_ACCESS_KEY_ID="$(perguntar "AWS_ACCESS_KEY_ID" "${AWS_ACCESS_KEY_ID:-}")"
    AWS_SECRET_ACCESS_KEY="$(perguntar_secreto "AWS_SECRET_ACCESS_KEY" "${AWS_SECRET_ACCESS_KEY:-}" "false")"
    AWS_SESSION_TOKEN="$(perguntar_secreto "AWS_SESSION_TOKEN (AWS Academy / sessão temporária)" "${AWS_SESSION_TOKEN:-}" "false")"
else
    AWS_ACCESS_KEY_ID=""
    AWS_SECRET_ACCESS_KEY=""
    AWS_SESSION_TOKEN=""
fi

# ----------------------------------------------------------------------
# 4. MOTOR DE ALERTAS JAVA E PRECIFICAÇÃO DIÁRIA (PRICING)
# ----------------------------------------------------------------------
echo ""
echo "--- [4/5] Motor de Alertas Java e Precificação Diária (Cron) ---"
TELEMETRIA_MAX_MINUTOS="$(perguntar "Minutos sem telemetria para marcar Possível Downtime" "${TELEMETRIA_MAX_MINUTOS:-6}")"
DEFAULT_VALUE_PER_ESTABLISHED="$(perguntar "Valor padrão por conexão ESTABLISHED em US$ (pricing.py)" "${DEFAULT_VALUE_PER_ESTABLISHED:-0.001}")"
USAR_BANCO="true"
USAR_S3="true"

# ----------------------------------------------------------------------
# 5. INTEGRAÇÃO JIRA E SLACK (TABELA `integracao` NO MYSQL)
# ----------------------------------------------------------------------
echo ""
echo "--- [5/5] Integração Jira e Slack (salva na tabela 'integracao' do MySQL) ---"
CONFIGURAR_JIRA_BD="false"
JIRA_URL_BD=""
JIRA_EMAIL_BD=""
JIRA_TOKEN_BD=""
JIRA_PROJECT_KEY_BD=""
SLACK_WEBHOOK_BD=""
JIRA_ALVO_EMPRESA="todas"

if perguntar_sim_nao "Deseja configurar credenciais reais do Jira e/ou Slack agora?" "S"; then
    JIRA_URL_BD="$(perguntar "URL do Jira" "https://trackcommerce.atlassian.net")"
    JIRA_EMAIL_BD="$(perguntar "E-mail da conta Jira" "")"
    JIRA_TOKEN_BD="$(perguntar_secreto "Token de API real do Jira (codigo_api)" "" "false")"
    echo "      Token Jira recebido (${#JIRA_TOKEN_BD} caracteres)."
    JIRA_PROJECT_KEY_BD="$(perguntar "Chave do projeto no Jira (project key)" "NOV")"
    SLACK_WEBHOOK_BD="$(perguntar "URL do Slack Webhook (opcional — Enter para pular)" "")"
    JIRA_ALVO_EMPRESA="$(perguntar "Aplicar para 'todas' as empresas clientes ou ID específico (ex.: 2)" "todas")"

    if eh_token_jira_invalido "$JIRA_TOKEN_BD" || [ -z "$JIRA_URL_BD" ] || [ -z "$JIRA_EMAIL_BD" ] || [ -z "$JIRA_PROJECT_KEY_BD" ]; then
        echo "      [AVISO] URL, e-mail, project key ou token real do Jira não informado."
        echo "              Nenhum dado será inserido na tabela 'integracao' (USAR_JIRA=false)."
        CONFIGURAR_JIRA_BD="false"
        USAR_JIRA="false"
    else
        CONFIGURAR_JIRA_BD="true"
        if perguntar_sim_nao "Ativar abertura real de chamados no Jira (USAR_JIRA=true)?" "S"; then
            USAR_JIRA="true"
        else
            USAR_JIRA="false"
        fi
    fi
else
    USAR_JIRA="${USAR_JIRA:-false}"
fi

# ----------------------------------------------------------------------
# GRAVAÇÃO SEGURA DO .env
# ----------------------------------------------------------------------
umask 077
cat > "$ENV_FILE" <<EOF
# Gerado pelo assistente configurar-credenciais.sh em $(date '+%Y-%m-%d %H:%M:%S')
TZ=${TZ:-America/Sao_Paulo}

# Banco de Dados MySQL
MYSQL_ROOT_PASSWORD=${MYSQL_ROOT_PASSWORD}
DB_NAME=${DB_NAME}
DB_USER=${DB_USER}
DB_PASSWORD=${DB_PASSWORD}
BD_BIND_IP=${BD_BIND_IP}
BD_EXTERNAL_PORT=${BD_EXTERNAL_PORT}
BD_GIT_REPO=${BD_GIT_REPO}
BD_GIT_BRANCH=${BD_GIT_BRANCH}
BD_SCHEMA_FILE=${BD_SCHEMA_FILE}

# Aplicação Web Node.js/Express
AMBIENTE_PROCESSO=${AMBIENTE_PROCESSO}
WEB_EXTERNAL_PORT=${WEB_EXTERNAL_PORT}
APP_PORT=${APP_PORT}
AGENT_API_URL=${AGENT_API_URL}
API_INTERNAL_KEY=${API_INTERNAL_KEY}
WEB_GIT_REPO=${WEB_GIT_REPO}
WEB_GIT_BRANCH=${WEB_GIT_BRANCH}
WEB_AUTO_PULL=${WEB_AUTO_PULL:-false}

# Motor de Alertas + Relatório Mensal Java
JAVA_GIT_REPO=${JAVA_GIT_REPO}
JAVA_GIT_BRANCH=${JAVA_GIT_BRANCH}
JAVA_AUTO_PULL=${JAVA_AUTO_PULL:-false}
USAR_BANCO=${USAR_BANCO}
USAR_S3=${USAR_S3}
USAR_JIRA=${USAR_JIRA}
TELEMETRIA_MAX_MINUTOS=${TELEMETRIA_MAX_MINUTOS}

# Precificação Diária Python (pricing.py)
CAPTURA_GIT_REPO=${CAPTURA_GIT_REPO}
CAPTURA_GIT_BRANCH=${CAPTURA_GIT_BRANCH}
CAPTURA_AUTO_PULL=${CAPTURA_AUTO_PULL:-false}
DEFAULT_VALUE_PER_ESTABLISHED=${DEFAULT_VALUE_PER_ESTABLISHED}

# GitHub Token (opcional)
GITHUB_TOKEN=${GITHUB_TOKEN}

# AWS S3 (Buckets Gold e Bronze)
AWS_REGION=${AWS_REGION}
AWS_BUCKET=${AWS_BUCKET}
AWS_BUCKET_GOLD=${AWS_BUCKET_GOLD}
AWS_BUCKET_BRONZE=${AWS_BUCKET_BRONZE}
GOLD_PREFIX=${GOLD_PREFIX}
AWS_ACCESS_KEY_ID=${AWS_ACCESS_KEY_ID}
AWS_SECRET_ACCESS_KEY=${AWS_SECRET_ACCESS_KEY}
AWS_SESSION_TOKEN=${AWS_SESSION_TOKEN}
EOF
chmod 600 "$ENV_FILE"
echo ""
echo "[OK] Arquivo ${ENV_FILE} salvo com permissão restrita (chmod 600)."

if [ "$CHAVE_LAMBDA_GERADA" = "true" ]; then
    echo "     [ANOTE] API_INTERNAL_KEY configurada: ${API_INTERNAL_KEY}"
    echo "             Use este mesmo valor na variável API_INTERNAL_KEY da AWS Lambda (ETL)."
fi

# Exporta dados do Jira/Slack em arquivo temporário seguro (usado pelo setup-ec2.sh após o BD subir)
gravar_tmp_jira() {
    local destino="$1"
    umask 077
    {
        printf 'CONFIGURAR_JIRA_BD=%q\n' "$CONFIGURAR_JIRA_BD"
        printf 'JIRA_URL_BD=%q\n' "$JIRA_URL_BD"
        printf 'JIRA_EMAIL_BD=%q\n' "$JIRA_EMAIL_BD"
        printf 'JIRA_TOKEN_BD=%q\n' "$JIRA_TOKEN_BD"
        printf 'JIRA_PROJECT_KEY_BD=%q\n' "$JIRA_PROJECT_KEY_BD"
        printf 'SLACK_WEBHOOK_BD=%q\n' "$SLACK_WEBHOOK_BD"
        printf 'JIRA_ALVO_EMPRESA=%q\n' "$JIRA_ALVO_EMPRESA"
    } > "$destino"
    chmod 600 "$destino"
}

if [ -n "$JIRA_TMP_OUT" ]; then
    gravar_tmp_jira "$JIRA_TMP_OUT"
fi

if [ "$MODO" = "apenas-env" ]; then
    exit 0
fi

# Modo standalone: já recarrega containers e aplica Jira/Slack no MySQL
cd "$SCRIPT_DIR"
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    if perguntar_sim_nao "Deseja aplicar as alterações nos containers agora (docker compose up -d)?" "S"; then
        docker compose up -d
        sincronizar_usuario_bd_mysql || true
        if [ "$CONFIGURAR_JIRA_BD" = "true" ]; then
            TMP_JIRA_LOCAL="$(mktemp /tmp/tc-jira-XXXXXX.env)"
            trap 'rm -f "$TMP_JIRA_LOCAL"' EXIT
            gravar_tmp_jira "$TMP_JIRA_LOCAL"
            aplicar_integracao_jira_mysql "$TMP_JIRA_LOCAL"
            rm -f "$TMP_JIRA_LOCAL"
        fi
        docker compose ps
    fi
fi
