#!/bin/bash
set -euo pipefail

# ==============================================================================
# TrackCommerce — Provisionamento Completo e Interativo de EC2 (Ubuntu/Debian)
#
# O que este script faz:
#   1. Cria o usuário `trackcommerce` com privilégios `sudo` (e acesso SSH/Docker).
#   2. Aloca e ativa 8 GB de memória Swap (`/swapfile`) persistente no `/etc/fstab`.
#   3. Instala dependências (git, curl, openssl, Docker Engine, Docker Compose v2).
#   4. Configura fuso horário (America/Sao_Paulo) e prepara /home/trackcommerce/setup-EC2.
#   5. Executa o assistente interativo pedindo credenciais (BD, AWS S3, GitHub, Jira, Slack).
#   6. Sobe os 4 containers (BD, Web, Java+Cron, Pricing+Cron) como usuário `trackcommerce`.
#   7. Aplica automaticamente as credenciais do Jira/Slack na tabela `integracao` do MySQL.
#
# Uso:
#   sudo bash setup-ec2.sh                    # Provisionamento completo + assistente interativo + up
#   sudo bash setup-ec2.sh --sem-subir        # Provisiona + configura credenciais, sem subir containers
#   sudo bash setup-ec2.sh --nao-interativo   # Usa .env existente (ou .env.example) sem perguntas
# ==============================================================================

USUARIO_APP="trackcommerce"
SWAP_ARQUIVO="/swapfile"
SWAP_TAMANHO_GB="${SWAP_TAMANHO_GB:-8}"
ORIGEM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DESTINO_DIR="/home/${USUARIO_APP}/setup-EC2"
SUBIR_COMPOSE="true"
INTERATIVO="true"

for arg in "$@"; do
    case "$arg" in
        --sem-subir) SUBIR_COMPOSE="false" ;;
        --nao-interativo) INTERATIVO="false" ;;
        *)
            echo "[ERRO] Argumento desconhecido: $arg"
            echo "Uso: sudo bash setup-ec2.sh [--sem-subir] [--nao-interativo]"
            exit 1
            ;;
    esac
done

if [ "$EUID" -ne 0 ]; then
    echo "[ERRO] Execute este script como root ou com sudo: sudo bash setup-ec2.sh"
    exit 1
fi

TMP_JIRA=""
limpar_temp() {
    if [ -n "$TMP_JIRA" ] && [ -f "$TMP_JIRA" ]; then
        rm -f "$TMP_JIRA"
    fi
}
trap limpar_temp EXIT

echo "======================================================================"
echo "  TrackCommerce — Setup EC2 (Usuário + Docker + Credenciais + Compose)"
echo "======================================================================"

# 1. Criar usuário trackcommerce com sudo
if id -u "$USUARIO_APP" >/dev/null 2>&1; then
    echo "[1/8] Usuário '$USUARIO_APP' já existe."
else
    echo "[1/8] Criando usuário '$USUARIO_APP'..."
    useradd -m -s /bin/bash "$USUARIO_APP"
fi

usermod -aG sudo "$USUARIO_APP"

# Configura sudo sem bloqueio interativo (validado via visudo)
SUDOERS_ARQ="/etc/sudoers.d/90-${USUARIO_APP}"
echo "${USUARIO_APP} ALL=(ALL) NOPASSWD:ALL" > "$SUDOERS_ARQ"
chmod 0440 "$SUDOERS_ARQ"
visudo -cf "$SUDOERS_ARQ" >/dev/null

# Copia chave SSH do usuário que invocou sudo (ex.: ubuntu) para permitir login SSH direto como trackcommerce
USUARIO_SSH_ORIGEM="${SUDO_USER:-ubuntu}"
if [ -n "$USUARIO_SSH_ORIGEM" ] && [ "$USUARIO_SSH_ORIGEM" != "$USUARIO_APP" ]; then
    CHAVE_ORIGEM="/home/${USUARIO_SSH_ORIGEM}/.ssh/authorized_keys"
    if [ -f "$CHAVE_ORIGEM" ]; then
        mkdir -p "/home/${USUARIO_APP}/.ssh"
        cp -f "$CHAVE_ORIGEM" "/home/${USUARIO_APP}/.ssh/authorized_keys"
        chown -R "${USUARIO_APP}:${USUARIO_APP}" "/home/${USUARIO_APP}/.ssh"
        chmod 700 "/home/${USUARIO_APP}/.ssh"
        chmod 600 "/home/${USUARIO_APP}/.ssh/authorized_keys"
        echo "      Chaves SSH copiadas de '${USUARIO_SSH_ORIGEM}' para '${USUARIO_APP}'."
    fi
fi

# Opção interativa de definir senha para o usuário Linux trackcommerce
if [ "$INTERATIVO" = "true" ] && [ -r /dev/tty ]; then
    resp_senha=""
    read -r -p "      Deseja definir/alterar a senha Linux do usuário '${USUARIO_APP}'? [s/N]: " resp_senha </dev/tty
    if [[ "${resp_senha^^}" =~ ^(S|SIM|Y|YES)$ ]]; then
        passwd "$USUARIO_APP" </dev/tty
    fi
fi

# 2. Alocar e ativar 8 GB de memória Swap (ideal para EC2 com 30 GB de EBS)
echo "[2/8] Verificando memória Swap (${SWAP_TAMANHO_GB} GB em ${SWAP_ARQUIVO})..."
if swapon --show=NAME --noheadings 2>/dev/null | grep -qx "$SWAP_ARQUIVO"; then
    echo "      Swap ${SWAP_ARQUIVO} já está ativo."
else
    ESPACO_LIVRE_KB="$(df --output=avail / | tail -n 1 | tr -dc '0-9')"
    MINIMO_LIVRE_KB="$(( (SWAP_TAMANHO_GB + 2) * 1024 * 1024 ))"
    if [ -n "$ESPACO_LIVRE_KB" ] && [ "$ESPACO_LIVRE_KB" -lt "$MINIMO_LIVRE_KB" ]; then
        echo "      [AVISO] Espaço livre em '/' insuficiente para alocar ${SWAP_TAMANHO_GB} GB com margem de segurança. Pulando criação de swap."
    else
        if [ -f "$SWAP_ARQUIVO" ]; then
            swapoff "$SWAP_ARQUIVO" 2>/dev/null || true
            rm -f "$SWAP_ARQUIVO"
        fi

        echo "      Alocando ${SWAP_TAMANHO_GB} GB em ${SWAP_ARQUIVO}..."
        if ! fallocate -l "${SWAP_TAMANHO_GB}G" "$SWAP_ARQUIVO" 2>/dev/null; then
            dd if=/dev/zero of="$SWAP_ARQUIVO" bs=1M count="$((SWAP_TAMANHO_GB * 1024))" status=progress
        fi

        chmod 600 "$SWAP_ARQUIVO"
        mkswap "$SWAP_ARQUIVO" >/dev/null
        swapon "$SWAP_ARQUIVO"

        if ! grep -qE "^${SWAP_ARQUIVO}[[:space:]]" /etc/fstab; then
            echo "${SWAP_ARQUIVO} none swap sw 0 0" >> /etc/fstab
        fi

        cat > /etc/sysctl.d/99-trackcommerce-swap.conf <<'EOF'
vm.swappiness=10
vm.vfs_cache_pressure=50
EOF
        sysctl -p /etc/sysctl.d/99-trackcommerce-swap.conf >/dev/null 2>&1 || true
        echo "      Swap de ${SWAP_TAMANHO_GB} GB ativado e persistido no /etc/fstab."
    fi
fi

# 3. Atualizar pacotes e instalar dependências básicas
echo "[3/8] Instalando dependências do sistema (git, curl, openssl, ca-certificates, tzdata)..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    gnupg \
    lsb-release \
    git \
    openssl \
    tzdata

if command -v timedatectl >/dev/null 2>&1; then
    timedatectl set-timezone America/Sao_Paulo || true
fi

# 4. Instalar Docker Engine e Docker Compose Plugin (v2)
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    echo "[4/8] Docker e Docker Compose já instalados: $(docker --version) | $(docker compose version)"
else
    echo "[4/8] Instalando Docker Engine e Docker Compose v2..."
    install -m 0755 -d /etc/apt/keyrings
    # shellcheck disable=SC1091
    . /etc/os-release
    DISTRO_ID="${ID:-ubuntu}"
    CODENAME="${VERSION_CODENAME:-jammy}"

    curl -fsSL "https://download.docker.com/linux/${DISTRO_ID}/gpg" | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg

    echo \
      "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${DISTRO_ID} ${CODENAME} stable" \
      > /etc/apt/sources.list.d/docker.list

    apt-get update -y
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi

systemctl enable --now docker
usermod -aG docker "$USUARIO_APP"
echo "      Usuário '$USUARIO_APP' adicionado ao grupo 'docker'."

# 5. Copiar arquivos de setup-EC2 para /home/trackcommerce/setup-EC2
echo "[5/8] Preparando diretório de execução em ${DESTINO_DIR}..."
mkdir -p "$DESTINO_DIR"
if [ "$ORIGEM_DIR" != "$DESTINO_DIR" ]; then
    cp -a "${ORIGEM_DIR}/." "$DESTINO_DIR/"
fi

mkdir -p "${DESTINO_DIR}/apps" "${DESTINO_DIR}/logs/java" "${DESTINO_DIR}/logs/pricing"
chmod +x "${DESTINO_DIR}/setup-ec2.sh" \
         "${DESTINO_DIR}/configurar-credenciais.sh" \
         "${DESTINO_DIR}/atualizar-aws.sh" \
         "${DESTINO_DIR}/atualizar-bd-schema.sh" \
         "${DESTINO_DIR}/atualizar-web.sh" \
         "${DESTINO_DIR}/atualizar-java.sh" \
         "${DESTINO_DIR}/atualizar-pricing.sh" \
         "${DESTINO_DIR}/bd/init/02-permissoes.sh" \
         "${DESTINO_DIR}/web/entrypoint.sh" \
         "${DESTINO_DIR}/java/entrypoint.sh" \
         "${DESTINO_DIR}/java/run-alertas.sh" \
         "${DESTINO_DIR}/java/run-relatorio.sh" \
         "${DESTINO_DIR}/pricing/entrypoint.sh" \
         "${DESTINO_DIR}/pricing/run-pricing.sh"

# 6. Assistente interativo de credenciais (BD, AWS S3, Git, Jira, Slack)
echo "[6/8] Configurando credenciais e variáveis de ambiente..."
if [ "$INTERATIVO" = "true" ] && [ -r /dev/tty ]; then
    TMP_JIRA="$(mktemp /tmp/tc-jira-setup-XXXXXX.env)"
    chmod 600 "$TMP_JIRA"
    bash "${DESTINO_DIR}/configurar-credenciais.sh" --apenas-env --jira-out "$TMP_JIRA"
elif [ ! -f "${DESTINO_DIR}/.env" ]; then
    cp "${DESTINO_DIR}/.env.example" "${DESTINO_DIR}/.env"
    chmod 600 "${DESTINO_DIR}/.env"
    echo "      [AVISO] Modo não interativo: ${DESTINO_DIR}/.env criado a partir do .env.example."
else
    echo "      Arquivo ${DESTINO_DIR}/.env já existe e será preservado."
fi

# Sincronizar schema inicial do MySQL direto do GitHub (TrackCommerce-BD) antes de subir os containers
echo "      Sincronizando schema do banco de dados a partir do GitHub (TrackCommerce-BD)..."
if ! bash "${DESTINO_DIR}/atualizar-bd-schema.sh"; then
    echo "      [AVISO] Não foi possível baixar o schema do GitHub; mantendo ${DESTINO_DIR}/bd/init/01-schema.sql local."
fi

chown -R "${USUARIO_APP}:${USUARIO_APP}" "$DESTINO_DIR"

# 7. Subir os containers com Docker Compose como usuário trackcommerce
if [ "$SUBIR_COMPOSE" = "false" ]; then
    echo "[7/8] Modo --sem-subir ativo. Para subir depois, execute:"
    echo "      su - ${USUARIO_APP} -c 'cd ${DESTINO_DIR} && docker compose up -d --build'"
    exit 0
fi

echo "[7/8] Subindo containers com Docker Compose como usuário '${USUARIO_APP}'..."
su - "$USUARIO_APP" -c "sg docker -c 'cd ${DESTINO_DIR} && docker compose up -d --build'"

# 8. Sincronizar usuário da aplicação e credenciais Jira/Slack no MySQL após o banco ficar saudável
echo "[8/8] Finalizando permissões do usuário da aplicação e integrações no banco de dados..."
bash "${DESTINO_DIR}/configurar-credenciais.sh" --sincronizar-bd || echo "      [AVISO] Não foi possível sincronizar o usuário MySQL agora; rode './configurar-credenciais.sh --sincronizar-bd' depois."
if [ -n "$TMP_JIRA" ] && [ -f "$TMP_JIRA" ]; then
    bash "${DESTINO_DIR}/configurar-credenciais.sh" --aplicar-jira "$TMP_JIRA"
    rm -f "$TMP_JIRA"
    TMP_JIRA=""
fi

echo ""
echo "======================================================================"
echo "  Setup concluído! Status atual dos containers:"
echo "======================================================================"
su - "$USUARIO_APP" -c "sg docker -c 'cd ${DESTINO_DIR} && docker compose ps'"

echo ""
echo "IMPORTANTE — Para gerenciar os containers, troque primeiro para o usuário '${USUARIO_APP}':"
echo "  sudo su - ${USUARIO_APP}"
echo "  cd ${DESTINO_DIR}"
echo ""
echo "Comandos úteis (já como usuário '${USUARIO_APP}'):"
echo "  ./atualizar-aws.sh               # Atualizar somente chaves AWS Academy (.env + recarregar containers)"
echo "  ./configurar-credenciais.sh      # Atualizar chaves AWS Academy, Jira, Slack ou senhas"
echo "  ./atualizar-bd-schema.sh         # git pull do Script_BD2.sql (TrackCommerce-BD) para bd/init/"
echo "  ./atualizar-web.sh               # git pull + npm install + restart da Web"
echo "  ./atualizar-java.sh              # git pull + mvn package dos JARs Java"
echo "  ./atualizar-pricing.sh           # git pull do pricing.py (TrackCommerce-Captura)"
echo "  docker compose ps"
echo "  docker compose logs -f trackcommerce-web"
echo "  tail -f logs/java/alertas.log"
echo "  tail -f logs/pricing/pricing.log"
