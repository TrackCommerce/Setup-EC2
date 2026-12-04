#!/bin/bash
set -euo pipefail

# ==============================================================================
# TrackCommerce — Atualização Rápida de Credenciais AWS (AWS Academy / Lab)
#
# Atualiza SOMENTE AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY e AWS_SESSION_TOKEN
# no .env e recarrega trackcommerce-web, trackcommerce-java e trackcommerce-pricing
# (sem reiniciar o MySQL).
#
# Uso:
#   ./atualizar-aws.sh                     # Modo interativo (colar bloco AWS CLI ou 1 por 1)
#   ./atualizar-aws.sh --limpar            # Limpa as 3 chaves para usar a IAM Role (LabRole) da EC2
#   ./atualizar-aws.sh --arquivo creds.txt # Lê o bloco AWS CLI / .env de um arquivo
#   ./atualizar-aws.sh --sem-subir         # Atualiza apenas o .env sem rodar docker compose up -d
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/.env"

MODO="interativo"
ARQUIVO_ENTRADA=""
SUBIR_CONTAINERS="true"

while [ $# -gt 0 ]; do
    case "$1" in
        --limpar)
            MODO="limpar"
            shift
            ;;
        --arquivo)
            MODO="arquivo"
            ARQUIVO_ENTRADA="${2:-}"
            shift 2
            ;;
        --sem-subir)
            SUBIR_CONTAINERS="false"
            shift
            ;;
        -h|--help)
            sed -n '4,17p' "$0"
            exit 0
            ;;
        *)
            echo "[ERRO] Argumento desconhecido: $1"
            exit 1
            ;;
    esac
done

if [ ! -f "$ENV_FILE" ]; then
    echo "[ERRO] Arquivo ${ENV_FILE} não encontrado. Rode primeiro './configurar-credenciais.sh' ou './setup-ec2.sh'."
    exit 1
fi

limpar_valor() {
    local v="$1"
    v="${v//$'\r'/}"
    v="${v//$'\n'/}"
    # Remove espaços nas pontas
    v="${v#"${v%%[![:space:]]*}"}"
    v="${v%"${v##*[![:space:]]}"}"
    # Remove aspas externas simples ou duplas
    if [[ "$v" =~ ^\'(.*)\'$ ]]; then
        v="${BASH_REMATCH[1]}"
    elif [[ "$v" =~ ^\"(.*)\"$ ]]; then
        v="${BASH_REMATCH[1]}"
    fi
    printf '%s' "$v"
}

AWS_KEY_NOVA=""
AWS_SECRET_NOVA=""
AWS_TOKEN_NOVA=""

extrair_bloco_aws() {
    local linha chave valor
    while IFS= read -r linha || [ -n "$linha" ]; do
        linha="${linha%$'\r'}"
        # Permite encerrar colagem interativa com linha vazia após já ter lido chaves
        if [ "$MODO" = "interativo" ] && [ -z "${linha//[[:space:]]/}" ]; then
            if [ -n "$AWS_KEY_NOVA" ] || [ -n "$AWS_SECRET_NOVA" ] || [ -n "$AWS_TOKEN_NOVA" ]; then
                break
            fi
            continue
        fi
        # Ignora cabeçalho [default] e comentários
        [[ "$linha" =~ ^[[:space:]]*\[ ]] && continue
        [[ "$linha" =~ ^[[:space:]]*# ]] && continue
        # Remove prefixo opcional "export "
        linha="${linha#export }"
        if [[ "$linha" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=[[:space:]]*(.*)$ ]]; then
            chave="${BASH_REMATCH[1]^^}"
            valor="$(limpar_valor "${BASH_REMATCH[2]}")"
            case "$chave" in
                AWS_ACCESS_KEY_ID)     AWS_KEY_NOVA="$valor" ;;
                AWS_SECRET_ACCESS_KEY) AWS_SECRET_NOVA="$valor" ;;
                AWS_SESSION_TOKEN)     AWS_TOKEN_NOVA="$valor" ;;
            esac
        fi
    done
}

validar_credenciais_aws() {
    if [ -z "$AWS_KEY_NOVA" ] && [ -z "$AWS_SECRET_NOVA" ] && [ -z "$AWS_TOKEN_NOVA" ]; then
        return 0
    fi

    if [ -z "$AWS_KEY_NOVA" ] || [ -z "$AWS_SECRET_NOVA" ]; then
        echo "[ERRO] Informe tanto AWS_ACCESS_KEY_ID quanto AWS_SECRET_ACCESS_KEY (ou use --limpar para IAM Role)."
        return 1
    fi

    if [[ "$AWS_KEY_NOVA" =~ [[:space:]] ]] || [[ "$AWS_SECRET_NOVA" =~ [[:space:]] ]] || [[ "$AWS_TOKEN_NOVA" =~ [[:space:]] ]]; then
        echo "[ERRO] As credenciais AWS não podem conter espaços em branco."
        return 1
    fi

    local tam_key="${#AWS_KEY_NOVA}"
    local tam_secret="${#AWS_SECRET_NOVA}"
    local tam_token="${#AWS_TOKEN_NOVA}"

    if [ "$tam_key" -lt 16 ] || [ "$tam_key" -gt 32 ]; then
        echo "[ERRO] AWS_ACCESS_KEY_ID com tamanho suspeito (${tam_key} caracteres; esperado ~20). Verifique se não foi colado duplicado ou cortado."
        return 1
    fi

    if [ "$tam_secret" -ne 40 ]; then
        if [ "$tam_secret" -eq 80 ] && [ "${AWS_SECRET_NOVA:0:40}" = "${AWS_SECRET_NOVA:40:40}" ]; then
            echo "[ERRO] AWS_SECRET_ACCESS_KEY foi colado 2 vezes seguidas (80 caracteres). Cole apenas 1 cópia (40 caracteres)."
        else
            echo "[ERRO] AWS_SECRET_ACCESS_KEY com tamanho inválido (${tam_secret} caracteres; esperado 40)."
        fi
        return 1
    fi

    if [[ "$AWS_KEY_NOVA" == ASIA* ]] && [ "$tam_token" -eq 0 ]; then
        echo "[ERRO] Chaves temporárias do AWS Academy (ASIA...) exigem AWS_SESSION_TOKEN."
        return 1
    fi

    if [ "$tam_token" -gt 0 ]; then
        local repeticoes_token
        repeticoes_token="$(printf '%s' "$AWS_TOKEN_NOVA" | grep -o 'IQoJb3JpZ2lu' | wc -l || true)"
        if [ "${repeticoes_token:-0}" -ge 2 ]; then
            echo "[ERRO] AWS_SESSION_TOKEN parece ter sido colado ${repeticoes_token} vezes seguidas (${tam_token} caracteres). Cole apenas 1 cópia."
            return 1
        fi
    fi

    echo "[OK] Credenciais validadas: ACCESS_KEY=${AWS_KEY_NOVA:0:4}...${AWS_KEY_NOVA: -4} (${tam_key} chars) | SECRET (${tam_secret} chars) | SESSION_TOKEN (${tam_token} chars)."
    return 0
}

atualizar_env_aws() {
    local tmp_env
    tmp_env="$(mktemp "${SCRIPT_DIR}/.env.aws-tmp.XXXXXX")"
    chmod 600 "$tmp_env"
    trap 'rm -f "$tmp_env"' EXIT

    local achou_key="false"
    local achou_secret="false"
    local achou_token="false"
    local linha

    while IFS= read -r linha || [ -n "$linha" ]; do
        linha="${linha%$'\r'}"
        case "$linha" in
            AWS_ACCESS_KEY_ID=*)
                printf 'AWS_ACCESS_KEY_ID=%s\n' "$AWS_KEY_NOVA" >> "$tmp_env"
                achou_key="true"
                ;;
            AWS_SECRET_ACCESS_KEY=*)
                printf 'AWS_SECRET_ACCESS_KEY=%s\n' "$AWS_SECRET_NOVA" >> "$tmp_env"
                achou_secret="true"
                ;;
            AWS_SESSION_TOKEN=*)
                printf 'AWS_SESSION_TOKEN=%s\n' "$AWS_TOKEN_NOVA" >> "$tmp_env"
                achou_token="true"
                ;;
            *)
                printf '%s\n' "$linha" >> "$tmp_env"
                ;;
        esac
    done < "$ENV_FILE"

    [ "$achou_key" = "false" ] && printf 'AWS_ACCESS_KEY_ID=%s\n' "$AWS_KEY_NOVA" >> "$tmp_env"
    [ "$achou_secret" = "false" ] && printf 'AWS_SECRET_ACCESS_KEY=%s\n' "$AWS_SECRET_NOVA" >> "$tmp_env"
    [ "$achou_token" = "false" ] && printf 'AWS_SESSION_TOKEN=%s\n' "$AWS_TOKEN_NOVA" >> "$tmp_env"

    mv "$tmp_env" "$ENV_FILE"
    chmod 600 "$ENV_FILE"
    trap - EXIT
}

if [ "$MODO" = "limpar" ]; then
    AWS_KEY_NOVA=""
    AWS_SECRET_NOVA=""
    AWS_TOKEN_NOVA=""
    echo "[AWS] Limpando AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY e AWS_SESSION_TOKEN (modo IAM Role / LabRole)..."
elif [ "$MODO" = "arquivo" ]; then
    if [ -z "$ARQUIVO_ENTRADA" ] || [ ! -f "$ARQUIVO_ENTRADA" ]; then
        echo "[ERRO] Arquivo de credenciais não encontrado: ${ARQUIVO_ENTRADA:-<vazio>}"
        exit 1
    fi
    extrair_bloco_aws < "$ARQUIVO_ENTRADA"
else
    echo ""
    echo "======================================================================"
    echo "  TrackCommerce — Atualizar Credenciais AWS (AWS Academy / Lab)"
    echo "======================================================================"
    echo "Escolha como informar as credenciais:"
    echo "  [1] Colar o bloco inteiro de 'AWS Details -> AWS CLI' (Recomendado)"
    echo "  [2] Informar cada chave separadamente"
    echo "  [3] Limpar chaves do .env (usar IAM Role / LabRole da EC2)"
    read -r -p "Opção [1]: " OPCAO </dev/tty
    OPCAO="${OPCAO:-1}"

    case "$OPCAO" in
        1)
            echo ""
            echo "Cole o bloco do AWS Academy (aws_access_key_id, aws_secret_access_key, aws_session_token)"
            echo "e pressione ENTER em uma linha vazia (ou Ctrl+D) para finalizar:"
            extrair_bloco_aws </dev/tty
            ;;
        2)
            read -r -p "AWS_ACCESS_KEY_ID: " AWS_KEY_NOVA </dev/tty
            read -r -s -p "AWS_SECRET_ACCESS_KEY (40 chars): " AWS_SECRET_NOVA </dev/tty
            echo "" >/dev/tty
            read -r -s -p "AWS_SESSION_TOKEN (opcional se IAM fixa): " AWS_TOKEN_NOVA </dev/tty
            echo "" >/dev/tty
            AWS_KEY_NOVA="$(limpar_valor "$AWS_KEY_NOVA")"
            AWS_SECRET_NOVA="$(limpar_valor "$AWS_SECRET_NOVA")"
            AWS_TOKEN_NOVA="$(limpar_valor "$AWS_TOKEN_NOVA")"
            ;;
        3)
            AWS_KEY_NOVA=""
            AWS_SECRET_NOVA=""
            AWS_TOKEN_NOVA=""
            echo "[AWS] Chaves serão limpas para usar a IAM Role da EC2."
            ;;
        *)
            echo "[ERRO] Opção inválida: ${OPCAO}"
            exit 1
            ;;
    esac
fi

validar_credenciais_aws
atualizar_env_aws
echo "[OK] Arquivo ${ENV_FILE} atualizado (chmod 600) — demais configurações preservadas."

if [ "$SUBIR_CONTAINERS" = "true" ]; then
    if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        echo "[AWS] Recarregando containers com as novas credenciais (sem reiniciar o MySQL)..."
        cd "$SCRIPT_DIR"
        docker compose up -d trackcommerce-web trackcommerce-java trackcommerce-pricing
        echo "[OK] Containers atualizados!"
        echo "     Lembre-se: se usa script-escrita.py em máquinas FORA da AWS, baixe o agente novamente no portal."
    else
        echo "[AVISO] Docker Compose não disponível neste shell; rode 'docker compose up -d trackcommerce-web trackcommerce-java trackcommerce-pricing' manualmente."
    fi
fi
