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

# 2. Security scan: no hardcoded IPv4 addresses or private keys outside tests/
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
