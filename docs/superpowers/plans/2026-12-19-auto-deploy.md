# Auto-Deploy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Construir um repositório público reutilizável (`wescleyj/Auto-Deploy`) que oferece dois modos de CI/CD via GitHub Actions Reusable Workflows — `app` (para aplicações isoladas, como `portifolio` e projetos futuros) e `stack` (para o monorepo `vps-infra`, atualizando apenas os serviços alterados) — com zero credenciais persistentes na VPS, rede externa `caddy-network` e templates prontos.

**Architecture:** Toda a lógica de deploy em bash fica isolada em `scripts/deploy-app.sh` e `scripts/deploy-stack.sh` para poder ser testada localmente com TDD usando repositórios Git temporários e mocks de `docker`. Os Reusable Workflows (`.github/workflows/deploy-app.yml` e `.github/workflows/deploy-stack.yml`) executam esses scripts via SSH usando `VPS_HOST` e `VPS_SSH_KEY` e passam o `GITHUB_TOKEN` transitório apenas via `http.extraheader` durante o `git clone`/`git fetch`. A pasta `templates/` fornece os arquivos prontos para copiar para novos projetos (`app`), para o `vps-infra` (`stack`) e para o `caddy-docker-proxy` (`Dockerfile` com `xcaddy` mantendo Cloudflare + CrowdSec).

**Tech Stack:** GitHub Actions (`workflow_call`), Bash (`set -euo pipefail`), Docker Compose v2, `git`, `base64`, `gh` CLI (para `setup-repo.sh`), Python 3 (apenas para validação YAML nos testes se `PyYAML` estiver disponível).

**Spec:** Alinhamento da conversa atual (2026-12-19) — repositório público `wescleyj/Auto-Deploy` com modos `app` e `stack`, rede `caddy-network`, SSH `ubuntu:2222`, `portifolio` excluído do modo `stack`.

## Global Constraints

- Repositório público `wescleyj/Auto-Deploy` (conta pessoal GitHub): **zero IP hardcoded, zero chaves ou tokens** em qualquer arquivo.
- Rede Docker externa padrão: `caddy-network` (containers não expõem portas no host).
- Usuário SSH padrão `ubuntu`, porta padrão `2222` (ambos sobrescrevíveis via inputs/secrets).
- Autenticação Git na VPS via `GITHUB_TOKEN` transitório (`GIT_ASKPASS` / `http.extraheader`), sem gravar credenciais em `.git/config` ou no disco da VPS.
- Modo `stack` deve suportar `exclude_services` (padrão `portifolio`) para que apps hospedados em `/opt` com repositório próprio não sejam tocados pelo deploy do monorepo `vps-infra`.
- Compatível com Linux ARM64 (Oracle Cloud Ubuntu 26.04) e bash padrão (sem dependências extras além de `git`, `docker`, `base64`).

## Review Focus

1. Primeiro deploy de repo privado sem diretório prévio na VPS: clone automático usando token transitório sem vazar o token no `.git/config` — coberto em `tests/test_deploy.sh` (Task 1).
2. Push no monorepo `vps-infra` alterando apenas `README.md` ou `portifolio/`: nenhum serviço deve ser reiniciado e `portifolio` respeita `exclude_services` — coberto em `tests/test_deploy.sh` (Task 1).
3. Preservação de arquivos locais não rastreados (`.env`, `data/`) durante `git reset --hard` — coberto em `tests/test_deploy.sh` (Task 1).
4. Alteração apenas no `caddy/Caddyfile`: deve recarregar o Caddy sem derrubar outros serviços (como Vaultwarden/Authentik) — coberto em `tests/test_deploy.sh` (Task 1).
5. `setup-repo.sh` chamado sem argumentos obrigatórios ou com arquivo de chave inexistente: falha clara antes de chamar `gh` — coberto em `tests/test_setup_repo.sh` (Task 4).

---

### Task 1: Scripts de deploy testáveis (`deploy-app.sh` e `deploy-stack.sh`)

**Files:**
- Create: `scripts/deploy-app.sh`
- Create: `scripts/deploy-stack.sh`
- Test: `tests/test_deploy.sh`

**Interfaces:**
- Produces:
  - `scripts/deploy-app.sh` — lê env vars `REPO_URL`, `BRANCH` (default `main`), `APP_DIR`, `COMPOSE_FILE` (default `docker-compose.yml`), `GITHUB_TOKEN` (opcional), `PRUNE_IMAGES` (default `false`); faz clone (se `APP_DIR/.git` não existir) ou `git fetch` + `git reset --hard origin/<BRANCH>` com `http.extraheader` transitório quando `GITHUB_TOKEN` estiver definido, e executa `docker compose -f <COMPOSE_FILE> up -d --build --remove-orphans`.
  - `scripts/deploy-stack.sh` — lê env vars `REPO_URL`, `BRANCH` (default `main`), `STACK_DIR`, `EXCLUDE_SERVICES` (default `portifolio`, separado por vírgula), `PREV_COMMIT` (opcional), `GITHUB_TOKEN` (opcional); atualiza o clone preservando `.env` e `data/`, identifica subpastas alteradas via `git diff --name-only <PREV_COMMIT> HEAD`, ignora arquivos na raiz e serviços em `EXCLUDE_SERVICES`, recarrega o Caddy (`docker compose exec caddy caddy reload --config /etc/caddy/Caddyfile` com fallback para `up -d`) quando apenas `caddy/Caddyfile` mudar, e executa `docker compose up -d --build --remove-orphans` apenas nas demais subpastas com `docker-compose.yml`.

- [ ] **Step 1: Write the failing test suite `tests/test_deploy.sh`**
  - Cenário 1: primeiro deploy em `APP_DIR` inexistente clona `origin/main`, executa `docker compose -f docker-compose.yml up -d --build --remove-orphans`, e não grava `GITHUB_TOKEN` em `.git/config`.
  - Cenário 2: deploy subsequente em `APP_DIR` preserva `.env` e `data/keep.txt` (não rastreados) após `git reset --hard` e atualiza arquivo rastreado.
  - Cenário 3: `deploy-stack.sh` com alteração apenas em `README.md` e `portifolio/docker-compose.yml` não executa `docker compose` em nenhum serviço.
  - Cenário 4: `deploy-stack.sh` com alteração apenas em `caddy/Caddyfile` recarrega o Caddy sem tocar em `vaultwarden/` ou `authentik/`.
  - Cenário 5: `deploy-stack.sh` com alteração em `homepage/config/settings.yaml` roda `docker compose up -d --build --remove-orphans` somente em `homepage/`.

- [ ] **Step 2: Run test to verify it fails**
  - Run: `bash tests/test_deploy.sh`
  - Expected: FAIL (scripts ainda não existem).

- [ ] **Step 3: Implement `scripts/deploy-app.sh` and `scripts/deploy-stack.sh`**
  - Usar `set -euo pipefail`, `chmod +x`, helper de autenticação via `GIT_AUTH_HEADER="Authorization: Basic $(printf 'x-access-token:%s' "$GITHUB_TOKEN" | base64 | tr -d '\n')"` passado apenas com `git -c http.https://github.com/.extraheader=...` (nunca gravado em `.git/config`).
  - No `deploy-stack.sh`, checar `git diff --name-only "$BEFORE" HEAD` e filtrar diretórios de primeiro nível que contenham `docker-compose.yml` (ou `compose.yml`) e não estejam em `EXCLUDE_SERVICES`.

- [ ] **Step 4: Run test to verify it passes**
  - Run: `bash tests/test_deploy.sh`
  - Expected: PASS (todos os 5 cenários OK).

- [ ] **Step 5: Commit**
  - `git add scripts/deploy-app.sh scripts/deploy-stack.sh tests/test_deploy.sh && git commit -m "feat: add testable deploy-app and deploy-stack scripts"`

---

### Task 2: Reusable Workflows (`.github/workflows/`)

**Files:**
- Create: `.github/workflows/deploy-app.yml`
- Create: `.github/workflows/deploy-stack.yml`
- Test: `tests/test_workflows.sh`

**Interfaces:**
- Consumes: `scripts/deploy-app.sh` e `scripts/deploy-stack.sh` (Task 1).
- Produces:
  - `.github/workflows/deploy-app.yml` (`on: workflow_call`):
    - inputs: `app_name` (string, optional, default `""` -> usa nome do repo), `app_dir` (string, optional, default `"/opt/<app_name>"`), `branch` (string, optional, default `"main"`), `compose_file` (string, optional, default `"docker-compose.yml"`), `ssh_user` (string, optional, default `"ubuntu"`), `ssh_port` (number, optional, default `2222`), `prune_images` (boolean, optional, default `false`).
    - secrets: `VPS_HOST` (required), `VPS_SSH_KEY` (required).
    - permissions: `contents: read`.
  - `.github/workflows/deploy-stack.yml` (`on: workflow_call`):
    - inputs: `stack_dir` (string, optional, default `"/opt"`), `branch` (string, optional, default `"main"`), `exclude_services` (string, optional, default `"portifolio"`), `ssh_user` (string, optional, default `"ubuntu"`), `ssh_port` (number, optional, default `2222`).
    - secrets: `VPS_HOST` (required), `VPS_SSH_KEY` (required).
    - permissions: `contents: read`.

- [ ] **Step 1: Write the failing workflow validation test `tests/test_workflows.sh`**
  - Valida sintaxe YAML dos workflows em `.github/workflows/`, presença de `workflow_call`, ausência de IPs hardcoded (regex IPv4) e ausência de tokens/chaves literais.

- [ ] **Step 2: Run test to verify it fails**
  - Run: `bash tests/test_workflows.sh`
  - Expected: FAIL (workflows ainda não existem).

- [ ] **Step 3: Implement `.github/workflows/deploy-app.yml` and `.github/workflows/deploy-stack.yml`**
  - Ambos usam `appleboy/ssh-action@v1.2.0` (ou execução SSH padrão com `ssh-agent` nativo e `StrictHostKeyChecking=accept-new`) e passam `GITHUB_TOKEN`, `REPO_URL`, `BRANCH`, etc. via `env` seguro (sem interpolar `github.event` diretamente no shell) executando o script correspondente enviado ou lido via stdin.

- [ ] **Step 4: Run test to verify it passes**
  - Run: `bash tests/test_workflows.sh`
  - Expected: PASS.

- [ ] **Step 5: Commit**
  - `git add .github/workflows/ tests/test_workflows.sh && git commit -m "feat: add reusable deploy-app and deploy-stack workflows"`

---

### Task 3: Templates prontos (`templates/`)

**Files:**
- Create: `templates/app/.github/workflows/deploy.yml`
- Create: `templates/app/docker-compose.yml`
- Create: `templates/app/.env.example`
- Create: `templates/stack/.github/workflows/deploy.yml`
- Create: `templates/caddy-docker-proxy/Dockerfile`
- Modify: `tests/test_workflows.sh`

**Interfaces:**
- Consumes: workflows definidos na Task 2 (`wescleyj/Auto-Deploy/.github/workflows/deploy-app.yml@main` e `deploy-stack.yml@main`).
- Produces: templates prontos para copiar para `portifolio`, novos apps, `vps-infra` e `caddy`.

- [ ] **Step 1: Extend `tests/test_workflows.sh` with template & compose checks**
  - Validar YAML de `templates/app/.github/workflows/deploy.yml`, `templates/stack/.github/workflows/deploy.yml` e `docker compose -f templates/app/docker-compose.yml config` (verificando rede externa `caddy-network` e zero portas publicadas no host).

- [ ] **Step 2: Run test to verify it fails**
  - Run: `bash tests/test_workflows.sh`
  - Expected: FAIL (templates ainda não existem).

- [ ] **Step 3: Create the template files**
  - `templates/app/.github/workflows/deploy.yml`: ~10 linhas chamando `wescleyj/Auto-Deploy/.github/workflows/deploy-app.yml@main` com `secrets: inherit`.
  - `templates/app/docker-compose.yml`: serviço sem `ports:`, `restart: unless-stopped`, conectado à rede externa `caddy-network` e bloco de `labels` do `caddy-docker-proxy` comentado (pronto para ativar quando migrar o Caddy).
  - `templates/app/.env.example`: variáveis básicas de exemplo.
  - `templates/stack/.github/workflows/deploy.yml`: ~12 linhas chamando `wescleyj/Auto-Deploy/.github/workflows/deploy-stack.yml@main` com `exclude_services: portifolio` e `secrets: inherit`.
  - `templates/caddy-docker-proxy/Dockerfile`: baseado no `caddy/Dockerfile` atual do usuário (`cloudflare`, `caddy-cloudflare-ip`, `caddy-crowdsec-bouncer/http`) + `github.com/lucaslorentz/caddy-docker-proxy/v2`.

- [ ] **Step 4: Run test to verify it passes**
  - Run: `bash tests/test_workflows.sh`
  - Expected: PASS.

- [ ] **Step 5: Commit**
  - `git add templates/ tests/test_workflows.sh && git commit -m "feat: add app, stack, and caddy-docker-proxy templates"`

---

### Task 4: Script `scripts/setup-repo.sh` (cadastro de secrets via `gh`)

**Files:**
- Create: `scripts/setup-repo.sh`
- Test: `tests/test_setup_repo.sh`

**Interfaces:**
- Produces: `scripts/setup-repo.sh <owner/repo> <vps_host> <ssh_key_path> [--dry-run]` — valida argumentos e existência do arquivo de chave privada antes de chamar `gh secret set VPS_HOST` e `gh secret set VPS_SSH_KEY`.

- [ ] **Step 1: Write the failing test `tests/test_setup_repo.sh`**
  - Cenário 1: sem argumentos -> exit != 0 e exibe uso.
  - Cenário 2: caminho de chave SSH inexistente -> exit != 0 com mensagem clara.
  - Cenário 3: `--dry-run` com chave temporária válida -> exit 0, imprime comandos que seriam executados sem chamar `gh` e sem imprimir o conteúdo da chave privada.

- [ ] **Step 2: Run test to verify it fails**
  - Run: `bash tests/test_setup_repo.sh`
  - Expected: FAIL.

- [ ] **Step 3: Implement `scripts/setup-repo.sh`**
  - `set -euo pipefail`, `chmod +x`, validação de `<owner/repo>`, `<vps_host>`, arquivo `<ssh_key_path>` legível e suporte a `--dry-run`.

- [ ] **Step 4: Run test to verify it passes**
  - Run: `bash tests/test_setup_repo.sh`
  - Expected: PASS.

- [ ] **Step 5: Commit**
  - `git add scripts/setup-repo.sh tests/test_setup_repo.sh && git commit -m "feat: add gh secret setup helper script"`

---

### Task 5: `.gitignore` e `README.md` em PT-BR

**Files:**
- Create: `.gitignore`
- Create: `README.md`

- [ ] **Step 1: Create `.gitignore`**
  - Ignorar `.env`, `*.key`, `*.pem`, `*.age`, `tmp/`, `.DS_Store`.

- [ ] **Step 2: Create `README.md`**
  - Guia direto em PT-BR com:
    1. Setup único na VPS (rede `caddy-network`, chave SSH de deploy adicionada em `~/.ssh/authorized_keys`).
    2. Como ativar em um **app novo ou no `portifolio`** (copiar `templates/app/` + rodar `scripts/setup-repo.sh`).
    3. Como ativar no **`vps-infra`** (copiar `templates/stack/.github/workflows/deploy.yml` + `exclude_services: portifolio`).
    4. Como migrar para **`caddy-docker-proxy`** usando `templates/caddy-docker-proxy/Dockerfile` sem perder Cloudflare nem CrowdSec.

- [ ] **Step 3: Run full verification suite**
  - Run: `bash tests/test_deploy.sh && bash tests/test_workflows.sh && bash tests/test_setup_repo.sh`
  - Expected: PASS em todos os testes.

- [ ] **Step 4: Commit**
  - `git add .gitignore README.md && git commit -m "docs: add usage guide and gitignore"`
