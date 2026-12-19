#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 - "$ROOT_DIR" <<'PY'
import os
import re
import sys
import yaml

root = sys.argv[1]

def load_yaml(rel_path):
    full = os.path.join(root, rel_path)
    assert os.path.isfile(full), f"Missing file: {rel_path}"
    with open(full, "r", encoding="utf-8") as f:
        data = yaml.safe_load(f)
    assert isinstance(data, dict), f"Invalid YAML mapping in {rel_path}"
    return data

# 1. Validate reusable workflows
app_wf = load_yaml(".github/workflows/deploy-app.yml")
app_on = app_wf.get(True) or app_wf.get("on")
assert isinstance(app_on, dict) and "workflow_call" in app_on, "deploy-app.yml must trigger on workflow_call"
app_wc = app_on["workflow_call"]
assert app_wc["inputs"]["ssh_user"]["default"] == "ubuntu", "deploy-app.yml ssh_user default must be ubuntu"
assert app_wc["inputs"]["ssh_port"]["default"] == 2222, "deploy-app.yml ssh_port default must be 2222"
assert app_wc["secrets"]["VPS_HOST"]["required"] is True, "deploy-app.yml VPS_HOST must be required"
assert app_wc["secrets"]["VPS_SSH_KEY"]["required"] is True, "deploy-app.yml VPS_SSH_KEY must be required"
print("PASS: .github/workflows/deploy-app.yml valid")

stack_wf = load_yaml(".github/workflows/deploy-stack.yml")
stack_on = stack_wf.get(True) or stack_wf.get("on")
assert isinstance(stack_on, dict) and "workflow_call" in stack_on, "deploy-stack.yml must trigger on workflow_call"
stack_wc = stack_on["workflow_call"]
assert stack_wc["inputs"]["ssh_user"]["default"] == "ubuntu", "deploy-stack.yml ssh_user default must be ubuntu"
assert stack_wc["inputs"]["ssh_port"]["default"] == 2222, "deploy-stack.yml ssh_port default must be 2222"
assert stack_wc["inputs"]["exclude_services"]["default"] == "portifolio", "deploy-stack.yml exclude_services default must be portifolio"
assert stack_wc["secrets"]["VPS_HOST"]["required"] is True, "deploy-stack.yml VPS_HOST must be required"
assert stack_wc["secrets"]["VPS_SSH_KEY"]["required"] is True, "deploy-stack.yml VPS_SSH_KEY must be required"
print("PASS: .github/workflows/deploy-stack.yml valid")

# 2. Validate templates
tpl_app = load_yaml("templates/app/.github/workflows/deploy.yml")
assert tpl_app["jobs"]["deploy"]["uses"] == "wescleyj/Auto-Deploy/.github/workflows/deploy-app.yml@main"
assert tpl_app["jobs"]["deploy"]["secrets"] == "inherit"
print("PASS: templates/app/.github/workflows/deploy.yml valid")

tpl_stack = load_yaml("templates/stack/.github/workflows/deploy.yml")
assert tpl_stack["jobs"]["deploy"]["uses"] == "wescleyj/Auto-Deploy/.github/workflows/deploy-stack.yml@main"
assert tpl_stack["jobs"]["deploy"]["with"]["exclude_services"] == "portifolio"
assert tpl_stack["jobs"]["deploy"]["secrets"] == "inherit"
tpl_stack_on = tpl_stack.get(True) or tpl_stack.get("on")
assert "force_service" in tpl_stack_on["workflow_dispatch"]["inputs"]
print("PASS: templates/stack/.github/workflows/deploy.yml valid")

tpl_compose = load_yaml("templates/app/docker-compose.yml")
assert tpl_compose["networks"]["caddy-network"]["external"] is True
for svc_name, svc_cfg in tpl_compose["services"].items():
    assert "ports" not in svc_cfg, f"Template service {svc_name} must not expose host ports"
print("PASS: templates/app/docker-compose.yml valid")

assert os.path.isfile(os.path.join(root, "templates/app/.env.example")), "Missing templates/app/.env.example"
caddy_df_path = os.path.join(root, "templates/caddy-docker-proxy/Dockerfile")
assert os.path.isfile(caddy_df_path), "Missing templates/caddy-docker-proxy/Dockerfile"
with open(caddy_df_path, "r", encoding="utf-8") as f:
    caddy_df = f.read()
for mod in ("caddy-docker-proxy", "caddy-dns/cloudflare", "caddy-crowdsec-bouncer"):
    assert mod in caddy_df, f"Missing module {mod} in templates/caddy-docker-proxy/Dockerfile"
print("PASS: templates/app/.env.example and templates/caddy-docker-proxy/Dockerfile valid")

# 3. Security scan: no hardcoded IPv4 addresses or private keys outside tests/
ipv4_re = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")
privkey_re = re.compile(r"BEGIN [A-Z ]*PRIVATE KEY")
for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = [d for d in dirnames if d not in (".git", "tests")]
    for fname in filenames:
        full = os.path.join(dirpath, fname)
        rel = os.path.relpath(full, root)
        try:
            with open(full, "r", encoding="utf-8") as f:
                content = f.read()
        except UnicodeDecodeError:
            continue
        assert not privkey_re.search(content), f"Private key marker found in {rel}"
        assert not ipv4_re.search(content), f"Hardcoded IPv4 address found in {rel}"
print("PASS: No hardcoded IPv4 or private keys found")
PY
