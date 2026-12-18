#!/bin/bash
# Exercise real plugin clients with disposable profiles. Never start a model turn or call a tool.
set -euo pipefail
umask 077
if [[ $# != 1 || "$1" != /* || ! -x "$1" ]]; then
    echo "Usage: $0 /absolute/path/to/chevron7-cli" >&2
    exit 2
fi
root=$(cd "$(dirname "$0")/../../.." && pwd -P)
box=$(mktemp -d /private/tmp/chevron7-hosts.XXXXXXXX)
trap 'rm -rf "$box"' EXIT
cd "$box"
mkdir -p home codex claude workspace repo/plugins repo/.agents/plugins repo/.claude-plugin
cp "$root/.agents/plugins/marketplace.json" repo/.agents/plugins/
cp "$root/.claude-plugin/marketplace.json" repo/.claude-plugin/
cp -R "$root/plugins/chevron7" repo/plugins/
cd workspace

# Neither host should inherit accounts, project settings, API keys, or the real home.
env -i PATH="$PATH" HOME="$box/home" CFFIXED_USER_HOME="$box/home" \
    CODEX_HOME="$box/codex" CLAUDE_CONFIG_DIR="$box/claude" \
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_TELEMETRY=1 \
    /usr/bin/python3 -B - "$1" <<'PY'
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import time

repo = Path.cwd().parent / "repo"
plugin = repo / "plugins/chevron7"
helper = str(Path(sys.argv[1]).resolve())
args = ["mcp", "--inbox"]


def run(*command):
    proc = subprocess.run(command, timeout=30, text=True, stdout=subprocess.PIPE)
    if proc.returncode:
        print(proc.stdout, file=sys.stderr)
        proc.check_returncode()
    return proc.stdout


run("claude", "plugin", "validate", "--strict", str(repo / ".claude-plugin/marketplace.json"))
run("claude", "plugin", "validate", "--strict", "--profile", "directory", str(plugin))
path = plugin / "mcp.json"
config = json.loads(path.read_text())
assert set(config["mcpServers"]) == {"chevron7"}
server = config["mcpServers"]["chevron7"]
assert server == {
    "type": "stdio",
    "command": "/Applications/Chevron7.app/Contents/Helpers/chevron7",
    "args": args,
}, server
# The staged plugin runs the candidate. Some hosts filter inherited variables.
server["command"] = helper
server["env"] = {"HOME": os.environ["HOME"], "CFFIXED_USER_HOME": os.environ["HOME"]}
path.write_text(json.dumps(config))

run("codex", "plugin", "marketplace", "add", str(repo))
run("codex", "plugin", "add", "chevron7@chevron7", "--json")
available = json.loads(run("codex", "mcp", "list", "--json"))
matches = [s for s in available if s["name"] == "chevron7" and s["enabled"]]
assert len(matches) == 1, "Codex did not discover exactly one Chevron7 MCP server"
transport = matches[0]["transport"]
assert transport["command"] == helper and transport["args"] == args
proc = subprocess.Popen(["codex", "app-server", "--stdio"], stdin=subprocess.PIPE,
                        stdout=subprocess.PIPE, bufsize=0)


def request(number, method, params):
    message = {"jsonrpc": "2.0", "id": number, "method": method, "params": params}
    proc.stdin.write(json.dumps(message).encode() + b"\n")
    deadline = time.monotonic() + 20
    while select.select([proc.stdout], [], [], max(0, deadline - time.monotonic()))[0]:
        line = proc.stdout.readline()
        assert line, "Codex app-server exited before replying"
        response = json.loads(line)
        if response.get("id") == number:
            assert "result" in response, response.get("error")
            return response["result"]
    raise TimeoutError(method)


try:
    request(1, "initialize", {"clientInfo": {"name": "chevron7-smoke", "version": "1"},
                              "capabilities": {"experimentalApi": True}})
    proc.stdin.write(b'{"jsonrpc":"2.0","method":"initialized","params":{}}\n')
    result = request(2, "mcpServerStatus/list", {"serverName": "chevron7", "detail": "toolsAndAuthOnly"})
    tools = next(s["tools"] for s in result["data"] if s["name"] == "chevron7")
    assert set(tools) == {
        "chevron7_status", "chevron7_choose_document", "chevron7_inspect", "chevron7_validate",
        "chevron7_sign",
        "chevron7_job_get", "chevron7_job_cancel", "chevron7_job_save",
    }, sorted(tools)
finally:
    proc.stdin.close()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait(timeout=5)
print("Codex installed the plugin and discovered eight scoped tools.")

run("claude", "plugin", "marketplace", "add", str(repo))
run("claude", "plugin", "install", "chevron7@chevron7")
entry = next(p for p in json.loads(run("claude", "plugin", "list", "--json"))
             if p["id"] == "chevron7@chevron7" and p["enabled"])
assert entry["mcpServers"]["chevron7"]["command"] == helper
assert entry["mcpServers"]["chevron7"]["args"] == args
# Claude checks stdio only in trusted folders. This profile and the empty folder are disposable.
profile = Path(os.environ["CLAUDE_CONFIG_DIR"]) / ".claude.json"
settings = json.loads(profile.read_text())
settings["projects"] = {str(Path.cwd()): {"hasTrustDialogAccepted": True}}
profile.write_text(json.dumps(settings))
health = run("claude", "mcp", "get", "plugin:chevron7:chevron7")
assert "✔ Connected" in health, health
print("Claude Code validated and installed the plugin and connected to its MCP server.")
PY
