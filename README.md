# TrackCommerce — Setup EC2 (Docker Compose)

Ambiente containerizado pronto para subir a plataforma **TrackCommerce** em uma instância **AWS EC2 (Ubuntu 22.04/24.04)** com 4 containers integrados em rede interna (`trackcommerce-net`):

| Container | Tecnologia | Função |
| --- | --- | --- |
| `trackcommerce-bd` | MySQL 8.0 | Banco `TrackCommerce` persistente em volume, inicializado com `Script_BD2.sql` |
| `trackcommerce-web` | Node.js 20 + Git | Portal Web + API Express (porta `80 -> 3333`), conectado ao `trackcommerce-bd` |
| `trackcommerce-java` | JDK 21 + Maven + Cron | Motor de alertas (`* * * * *`, 1 em 1 min) + Relatório mensal PDF (`0 2 1 * *`, dia 1º às 02:00 BRT) |
| `trackcommerce-pricing` | Python 3.12 + Cron | Precificação diária `pricing.py` (`0 0 * * *`, todo dia às 00:00:00 BRT) em RAM sobre o Bucket Gold |

---

## 1. Primeiro Deploy na EC2 (Assistente Interativo)

1. Copie a pasta `setup-EC2/` para a EC2 (via `scp` ou `git`).
2. Execute o provisionamento interativo — ele cria o usuário `trackcommerce` (`sudo`), aloca **8 GB de memória Swap (`/swapfile`)** persistente (recomendado para EC2 com 30 GB de EBS rodando MySQL + Node + Java/Maven), instala Docker + Docker Compose, **pede todas as credenciais** (MySQL, IP/API, GitHub opcional, AWS S3 / AWS Academy, Jira e Slack), sobe os 3 containers e já grava Jira/Slack direto na tabela `integracao` do MySQL:

```bash
sudo bash setup-ec2.sh
```

> **Dica:** Para atualizar credenciais depois (ex.: quando vencer a sessão da AWS Academy ou trocar o token do Jira/Slack), rode:
> ```bash
> cd /home/trackcommerce/setup-EC2
> ./configurar-credenciais.sh
> ```
> Se precisar rodar sem perguntas (automação com `.env` já preenchido): `sudo bash setup-ec2.sh --nao-interativo`.

---

## 2. Como Atualizar a Aplicação Sem Recriar Tudo

Os repositórios são clonados automaticamente na primeira execução dentro de `./apps/` (montados nos containers):

- **Atualizar a Aplicação Web (`git pull` + `npm install` + restart):**
  ```bash
  ./atualizar-web.sh
  # ou trocando de branch:
  ./atualizar-web.sh main
  ```
- **Entrar manualmente no container Web para dar `git pull`:**
  ```bash
  docker exec -it trackcommerce-web bash
  git pull
  exit
  docker compose restart trackcommerce-web
  ```
- **Atualizar Alertas e Relatório Java (`git pull` + `mvn clean package`):**
  ```bash
  ./atualizar-java.sh
  # ou apontando para outra branch (ex.: dev, onde está o codigo-relatorio antes do merge em Teste):
  ./atualizar-java.sh dev
  ```
- **Atualizar Precificação Diária Python (`git pull` do `pricing.py`):**
  ```bash
  ./atualizar-pricing.sh
  # ou apontando para outra branch:
  ./atualizar-pricing.sh main
  ```
- **Se precisar atualizar credenciais (ex.: novas chaves da AWS Academy, token do Jira ou Webhook do Slack):**
  ```bash
  ./configurar-credenciais.sh
  ```
  *(O assistente mantém como padrão os valores atuais do `.env`, recarrega os containers com `docker compose up -d` e atualiza a tabela `integracao` no MySQL sem apagar seus dados.)*

---

## 3. Comandos Úteis de Operação e Logs

```bash
# Ver status dos containers
docker compose ps

# Conferir memória RAM e Swap de 8 GB
free -h && swapon --show

# Logs da aplicação Web
docker compose logs -f trackcommerce-web

# Logs do cron de alertas (roda a cada 1 minuto)
tail -f logs/java/alertas.log

# Logs do cron de relatório mensal (dia 1º às 02:00 BRT)
tail -f logs/java/relatorio.log

# Rodar o gerador de relatório mensal manualmente (para teste ou mês específico)
docker exec trackcommerce-java /usr/local/bin/run-relatorio.sh
docker exec trackcommerce-java /usr/local/bin/run-relatorio.sh --mes 2026-11

# Rodar um ciclo de alertas manualmente
docker exec trackcommerce-java /usr/local/bin/run-alertas.sh

# Logs do cron de precificação diária (todo dia às 00:00:00 BRT)
tail -f logs/pricing/pricing.log

# Rodar a precificação diária manualmente (para teste ou data específica)
docker exec trackcommerce-pricing /usr/local/bin/run-pricing.sh
docker exec trackcommerce-pricing /usr/local/bin/run-pricing.sh --date 2026-12-02
```

---

## 4. Checklist do Que Ainda Precisa Ser Feito Manualmente na AWS / EC2

Mesmo com o Docker Compose automatizado, alguns itens externos ao container dependem da sua conta AWS e dos seus repositórios:

1. **Security Group / IAM da EC2 (AWS):**
   - Liberar entrada **TCP 80** (`0.0.0.0/0`) para acesso ao portal Web e para os agentes coletores chamarem a API (`AGENT_API_URL`).
   - Manter **TCP 22** (SSH) restrito ao seu IP.
   - **Não** abrir a porta **3306** publicamente (o MySQL já está isolado em `127.0.0.1:3306`; se precisar usar MySQL Workbench, conecte via túnel SSH).
2. **Conexão com o S3 (Bucket Gold) e AWS Price List API:**
   - Preencher `AWS_BUCKET` e `AWS_BUCKET_GOLD` (e `GOLD_PREFIX`, caso os arquivos não fiquem na raiz do bucket) no `.env`.
   - **Autenticação AWS:**
     - **Com IAM Role vinculada à EC2 (recomendado):** anexe uma Role com permissão `s3:GetObject`, `s3:PutObject`, `s3:ListBucket` no Bucket Gold e `pricing:GetProducts` (para o `pricing.py`) — na AWS Academy, use `LabInstanceProfile` — e deixe `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`/`AWS_SESSION_TOKEN` vazios no `.env`.
     - **Sem IAM Role (chaves temporárias AWS Academy):** cole `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` e `AWS_SESSION_TOKEN` no `.env` e execute `docker compose up -d` sempre que a sessão do Learner Lab expirar.
3. **Variáveis de Segurança e Integração no `.env`:**
   - Trocar `MYSQL_ROOT_PASSWORD`, `DB_PASSWORD` e `API_INTERNAL_KEY` (usar a mesma `API_INTERNAL_KEY` configurada na **AWS Lambda do ETL** para a rota `/agente/resolver-instancia`).
   - Conferir `AGENT_API_URL` com o IP público ou domínio da EC2 (ex.: `http://<IP-EC2>`).
   - Se os repositórios no GitHub forem **privados**, preencher `GITHUB_TOKEN` (Personal Access Token com permissão `Contents: Read`) no `.env`.
4. **Integrações de Alertas (Jira / Slack):**
   - Cadastrar `jira_url`, `jira_email`, `codigo_api`, `jira_project_key` e/ou `slack_webhook` na tabela `integracao` do MySQL.
   - Quando quiser ativar abertura real de chamados no Jira, alterar `USAR_JIRA=true` no `.env` e rodar `docker compose up -d`.
5. **Branches no GitHub (`Teste` vs `dev`):**
   - Atualmente o `codigo-relatorio` está na branch `dev` do `TrackCommerce-Log` e as novas telas de rede/relatório consolidado estão em branches `feat/*` do `TrackCommerce-Desenvolvimento`. Faça o merge dessas branches para `Teste` (ou ajuste `WEB_GIT_BRANCH`/`JAVA_GIT_BRANCH` no `.env`).
6. **HTTPS / Domínio (opcional para produção):**
   - Se futuramente vincular domínio próprio, adicione um proxy reverso (Nginx/Caddy + Let's Encrypt) na frente da porta `80`/`443` encaminhando para `127.0.0.1:3333`.
