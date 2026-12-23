# Auto-Deploy

Repositório central de **Reusable Workflows** do GitHub Actions para deploy automático na VPS sem precisar entrar via SSH a cada alteração.

> **Por que este repositório precisa ser público?**  
> Em contas pessoais do GitHub, Reusable Workflows (`workflow_call`) só podem ser chamados por outros repositórios (inclusive os seus **privados**) se o repositório central for **público**. Por isso, **não há nenhum IP, chave ou token hardcoded aqui** — tudo entra via secrets (`VPS_HOST`, `VPS_SSH_KEY` e `VPS_HOST_KEY`).

---

## Como funciona

Dois modos de deploy prontos:

| Modo | Workflow | Uso ideal |
|---|---|---|
| **App** | `.github/workflows/deploy-app.yml` | Projetos isolados em `/opt/<repo>` (ex.: `portifolio` e apps futuros). Faz clone/pull e `docker compose up -d --build --remove-orphans`. |
| **Stack** | `.github/workflows/deploy-stack.yml` | Monorepo `vps-infra` em `/opt`. Detecta via `git diff` apenas as subpastas alteradas, ignora `exclude_services` (padrão: `portifolio`) e, quando `caddy/` muda, valida o Caddyfile (com um site de teste que importa `protected_config`, para checar também os snippets) e recria o container do Caddy (sem `caddy reload`, que removeria os sites vindos das labels). Se a validação falhar, o deploy falha, o Caddy em execução não é tocado e a última pasta `caddy/` que funcionou é restaurada. Um serviço que falha não impede os demais: o deploy termina com erro, lista o que falhou e tenta de novo no próximo push. |

**Segurança na VPS:**
- Os repositórios privados são clonados/atualizados usando o `GITHUB_TOKEN` temporário do GitHub Actions via `http.extraheader` — **nenhuma credencial Git é salva em `.git/config` ou no disco da VPS**.
- Arquivos locais não rastreados (`.env`, `data/`) são preservados durante `git reset --hard`.
- O deploy só conecta se a chave do servidor for a do secret `VPS_HOST_KEY`. Ela é pública, mas fica em secret porque permite achar o IP da VPS em buscadores como o Shodan.
- Só um deploy roda por vez na VPS, de qualquer repositório: os demais esperam até 15 minutos.
- Arquivos `.env.example` e `.md` não disparam deploy de serviço. Mudanças em `<serviço>/config/` recriam o container.
- Porta SSH padrão: **`2222`** (usuário padrão: `ubuntu`).

---

## 1. Setup único na VPS

1. Criar a rede externa compartilhada (se ainda não existir):
   ```bash
   docker network create caddy-network
   ```
2. **Antes de mudar o SSH para a porta `2222`**, libere **TCP 2222** na **Security List da VCN** (painel da Oracle) e no `iptables` do Ubuntu, para não se trancar para fora.
3. Gerar uma chave SSH dedicada para o GitHub Actions e autorizar a `.pub` em `~/.ssh/authorized_keys` na VPS:
   ```bash
   ssh-keygen -t ed25519 -f ~/.ssh/github_deploy -C "github-actions-deploy" -N ""
   ```
   Cole o conteúdo de `~/.ssh/github_deploy.pub` em `~/.ssh/authorized_keys` na VPS.

---

## 2. Ativar em um App novo (ou no `portifolio`)

1. Copie `templates/app/.github/workflows/deploy.yml` para `.github/workflows/deploy.yml` no repositório do projeto (e, se for projeto novo, copie também `templates/app/docker-compose.yml` e `templates/app/.env.example`).
2. Cadastre os secrets em 1 comando usando o `gh` CLI:
   ```bash
   ./scripts/setup-repo.sh wescleyj/<nome-do-repo> <IP_DA_VPS> ~/.ssh/github_deploy
   ```
   *(Use `--dry-run` no final para simular antes.)*
3. Dê `git push` na branch `main`.

---

## 3. Ativar no monorepo `vps-infra` (modo Stack)

1. Copie `templates/stack/.github/workflows/deploy.yml` para `.github/workflows/deploy.yml` no `vps-infra` (ele já vem com `exclude_services: portifolio` e botão manual `workflow_dispatch` com `force_service`).
2. Cadastre os secrets:
   ```bash
   ./scripts/setup-repo.sh wescleyj/vps-infra <IP_DA_VPS> ~/.ssh/github_deploy
   ```
3. Dê `git push` na `main`: apenas os serviços com arquivos alterados serão atualizados.

---

## 4. Migrar o Caddy para `caddy-docker-proxy`

O arquivo `templates/caddy-docker-proxy/Dockerfile` já mantém seus módulos atuais (`cloudflare`, `caddy-cloudflare-ip` e `caddy-crowdsec-bouncer/http`) e adiciona o `caddy-docker-proxy/v2`. Depois de rebuildar o Caddy com ele, basta descomentar o bloco `labels:` no `docker-compose.yml` de cada app:

```yaml
labels:
  caddy: meuapp.seudominio.com
  caddy.reverse_proxy: "{{upstreams 3000}}"
```

---

## Atualizar o que os repositórios usam

Tudo é fixado por commit, então mudar a `main` daqui não afeta ninguém até a referência ser trocada:

1. Commit com a mudança em `scripts/`.
2. Commit nos workflows, com `ref:` apontando para o commit 1.
3. Commit em `templates/` e, depois, nos repositórios que usam o deploy, com `uses: ...@<commit 2>`.

---

## Testes locais

```bash
bash tests/test_ssh_exec.sh && bash tests/test_deploy.sh && bash tests/test_workflows.sh && bash tests/test_setup_repo.sh
```

## Autor

Wescley Júnior — [wescley.dev](https://wescley.dev)
