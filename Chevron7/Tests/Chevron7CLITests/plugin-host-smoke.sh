#!/bin/bash
# Exercise real plugin clients with disposable profiles. No model turns, real profiles or signing requests.
set -euo pipefail
umask 077
if [[ $# != 1 || "$1" != /* || ! -x "$1" ]]; then
    echo "Usage: $0 /absolute/path/to/chevron7-cli" >&2
    exit 2
fi
root=$(cd "$(dirname "$0")/../../.." && pwd -P)
box=$(mktemp -d /private/tmp/chevron7-hosts.XXXXXXXX)
# Codex can finish a background marketplace clone just after app-server exits.
cleanup() {
    cd / || return 1
    for delay in 0.1 0.3 1 2; do
        rm -rf -- "$box" 2>/dev/null && return 0
        sleep "$delay"
    done
    rm -rf -- "$box"
}
trap cleanup EXIT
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
skills = {"dokument", "qes", "qts", "pdfa"}
catalog = Path(helper).parents[1] / "Resources/AssistantPlugins/plugins/chevron7"
if catalog.is_dir():
    for name in skills:
        relative = Path("skills") / name / "SKILL.md"
        assert (catalog / relative).read_bytes() == (plugin / relative).read_bytes(), relative


def stream(data,params=b''):
    return b"<</Length %d "%len(data)+params+b">>\nstream\n"+data+b"\nendstream"
def fixture(file,form):
    catalog=b"<</Type /Catalog /Pages 2 0 R "+(b"/AcroForm <</Fields [5 0 R]>>" if form else b"")+b">>"
    page=b"<</Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources <<>> /Contents 4 0 R "+(b"/Annots [5 0 R]" if form else b"")+b">>"
    objects=[catalog,b"<</Type /Pages /Count 1 /Kids [3 0 R]>>",page,stream(b"0.1 0.3 0.7 rg 30 30 100 50 re f")]
    if form:
        attr=b"/Type /XObject /Subtype /Form /BBox [0 0 20 20] /Resources <<>>"
        objects += [b"<</Type /Annot /Subtype /Widget /F 4 /FT /Btn /T (Test) /P 3 0 R /Rect [20 600 40 620] /V /Yes /AS /Yes /AP <</N <</Yes 6 0 R /Off 7 0 R>>>>>>",
                    stream(b"0 g 1 1 18 18 re S 3 3 m 17 17 l 3 17 m 17 3 l S",attr),
                    stream(b"0 g 1 1 18 18 re S",attr)]
    data=b'%PDF-1.6\n%\xd0\xd1\xd2\xd3\n'
    offsets=[]
    for i,body in enumerate(objects,1):
        offsets.append(len(data))
        data+=b'%d 0 obj\n'%i+body+b'\nendobj\n'
    start=len(data)
    data+=b'xref\n0 %d\n0000000000 65535 f \n'%(len(objects)+1)+b''.join(b'%010d 00000 n \n'%n for n in offsets)
    file.write_bytes(data+b'trailer\n<</Size %d /Root 1 0 R>>\nstartxref\n%d\n%%%%EOF\n'%(len(objects)+1,start))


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
installed = Path(os.environ["CODEX_HOME"]) / "plugins/cache/chevron7/chevron7"
assert {p.parent.name for p in installed.glob("*/skills/*/SKILL.md")} == skills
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
        "chevron7_pdfa_check", "chevron7_pdfa_convert", "chevron7_sign",
        "chevron7_job_get", "chevron7_job_cancel", "chevron7_job_save",
    }, sorted(tools)
    uri = tools["chevron7_pdfa_check"]["_meta"]["ui"]["resourceUri"]
    assert uri.startswith("ui://chevron7/")
    if Path(helper).parents[1].joinpath("runtime/bin/java").exists():
        inbox = Path(os.environ["HOME"]) / "Chevron7-MCP"
        inbox.mkdir(mode=0o700, exist_ok=True)
        src = inbox / "Sample.pdf"
        out = inbox / "Copy.pdf"
        fixture(src, False)
        thread = request(3, "thread/start", {"cwd": str(Path.cwd()), "ephemeral": True})["thread"]["id"]
        base = {"threadId": thread, "server": "chevron7"}
        ui = request(4, "mcpServer/resource/read", {**base, "uri": uri})
        assert "ui/initialize" in ui["contents"][0]["text"]
        status = request(5, "mcpServer/tool/call", {**base, "tool":"chevron7_pdfa_check", "arguments":{"file":str(src)}})
        assert status["structuredContent"]["result"]["pages"] == 1, str(status)[:400]
        def convert(number, source, target):
            return request(number, "mcpServer/tool/call", {**base, "tool":"chevron7_pdfa_convert",
                "arguments":{"file":str(source),"output":str(target)}})["structuredContent"]

        converted = convert(6, src, out)
        assert converted["ok"] and converted["result"]["matches2b"], converted
        before = out.read_bytes()
        assert not convert(7, src, out)["ok"] and out.read_bytes() == before
        copy = inbox / "Same.pdf"
        assert convert(8, out, copy)["result"]["unchanged"] and copy.read_bytes() == before
        rejected = inbox / "Blocked.pdf"
        form = inbox / "Form.pdf"
        fixture(form, True)
        assert convert(9, form, rejected)["error"]["code"] == "REVIEW_REQUIRED"
        note = inbox / "note.txt"
        note.write_text("Test")
        attached = inbox / "Attached.pdf"
        run("qpdf", str(src), "--add-attachment", str(note), "--", str(attached))
        assert convert(10, attached, rejected)["error"]["code"] == "REVIEW_REQUIRED"
        assert not convert(11, src, Path.cwd() / "Outside.pdf")["ok"]
        assert not rejected.exists() and not (Path.cwd() / "Outside.pdf").exists()
        print("Codex read the UI, checked and converted the PDF, preserved a compliant copy and refused unsafe outputs.")
finally:
    proc.stdin.close()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait(timeout=5)
print("Codex installed the plugin and discovered ten scoped tools.")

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
