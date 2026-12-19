#!/usr/bin/env python3
"""Independent stdio client smoke. Never calls the app or uses real documents."""
import json
import pathlib
import select
import subprocess
import sys
import tempfile

helper = pathlib.Path(sys.argv[1]).resolve()
for args in [["version", "--json"], ["--version", "--json"]]:
    result = subprocess.run([str(helper), *args], capture_output=True, text=True, timeout=10)
    assert result.returncode == 0 and result.stderr == "", result
    envelope = json.loads(result.stdout)
    assert envelope["apiVersion"] == 1 and envelope["result"]["apiVersion"] == 1
help_result = subprocess.run([str(helper), "--help"], capture_output=True, text=True, timeout=10)
assert help_result.returncode == 0 and "No PIN" in help_result.stdout
invalid = subprocess.run([str(helper), "sign", "/not-read.pdf", "--output", "/not-written.pdf", "--pin", "never-log-this", "--json"], capture_output=True, text=True, timeout=10)
assert invalid.returncode == 2 and json.loads(invalid.stdout)["error"]["code"] == "INVALID_ARGUMENTS"
assert "never-log-this" not in invalid.stdout + invalid.stderr
print("CLI local help/version/JSON and PIN refusal passed")

def receive(process):
    ready, _, _ = select.select([process.stdout], [], [], 10)
    assert ready, "Timed out waiting for MCP output"
    line = process.stdout.readline()
    assert line, "MCP process ended early"
    return json.loads(line)

def send(process, message):
    process.stdin.write(json.dumps(message) + "\n")
    process.stdin.flush()

READS = {"chevron7_pdfa_check", "chevron7_status", "chevron7_inspect", "chevron7_validate"}
JOBS = {"chevron7_pdfa_convert", "chevron7_sign", "chevron7_job_get", "chevron7_job_cancel", "chevron7_job_save"}
ACCOUNT = {"chevron7_register_list", "chevron7_register_get", "chevron7_ezzk_lookup"}
CLIENT = {"name": "independent-smoke", "version": "1"}


def check_mcp(root, protocol, read_only):
    command = [str(helper), "mcp", "--root", root]
    if read_only:
        command.append("--read-only")
    process = subprocess.Popen(
        command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, text=True, bufsize=1,
    )
    try:
        # SDK 1.0 uses per-request metadata for stateless clients.
        extra = {}
        if protocol == "2026-07-28":
            extra["_meta"] = {
                "io.modelcontextprotocol/protocolVersion": protocol,
                "io.modelcontextprotocol/clientCapabilities": {},
                "io.modelcontextprotocol/clientInfo": CLIENT,
            }
        else:
            send(process, {
                "jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": {"protocolVersion": protocol, "capabilities": {}, "clientInfo": CLIENT},
            })
            response = receive(process)
            assert response["id"] == 1 and response["result"]["protocolVersion"] == protocol, response
            send(process, {"jsonrpc": "2.0", "method": "notifications/initialized"})

        send(process, {"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": extra})
        response = receive(process)
        assert response["id"] == 2, response
        tools = {tool["name"]: tool for tool in response["result"]["tools"]}
        assert set(tools) == (READS if read_only else READS | JOBS), tools
        uri = tools["chevron7_pdfa_check"]["_meta"]["ui"]["resourceUri"]
        assert uri == tools["chevron7_validate"]["_meta"]["ui"]["resourceUri"]
        # Invalid arguments keep this wire test away from the real status bridge.
        def diagnostics(number):
            send(process, {"jsonrpc": "2.0", "id": number, "method": "tools/call",
                           "params": {**extra, "name": "chevron7_status", "arguments": {"invalid": True}}})
            reply = receive(process)["result"]
            assert reply["isError"] and not reply["structuredContent"]["ok"]
            assert reply["_meta"]["chevron7/writable"] is (not read_only)
            return reply["structuredContent"]["result"]["mcpDiagnostics"]

        before = diagnostics(98)
        assert before["resourceReadCount"] == 0 and before["lastResourceReadAt"] is None
        assert before["protocolVersion"] == protocol and before["resourceReadable"]
        assert before["toolResourceUris"] == {
            name: tool.get("_meta", {}).get("ui", {}).get("resourceUri") for name, tool in tools.items()
        }
        send(process, {"jsonrpc": "2.0", "id": 100, "method": "resources/read",
                       "params": {**extra, "uri": uri}})
        card = receive(process)["result"]["contents"][0]
        assert card["mimeType"] == "text/html;profile=mcp-app"
        assert "ui/initialize" in card["text"] and "innerHTML" not in card["text"]
        if not read_only:
            for name in ("chevron7_sign", "chevron7_job_cancel", "chevron7_job_get"):
                assert tools[name]["_meta"]["ui"]["resourceUri"] == uri
            if protocol == "2025-11-25":
                subprocess.run(["node", str(pathlib.Path(__file__).with_name("card-actions.mjs"))],
                               input=card["text"], text=True, check=True, timeout=30)
        after = diagnostics(101)
        assert after["resourceReadCount"] == 1 and after["lastResourceReadAt"]
        assert [e["method"] for e in after["events"][-3:]] == ["tools/call", "resources/read", "tools/call"]
        for name, tool in tools.items():
            assert tool["inputSchema"]["additionalProperties"] is False
            if name in READS:
                assert tool["annotations"]["readOnlyHint"] is True

        # Even a regression in the allowlist must not let this test reach XPC.
        # All probe arguments include an invalid field, also for register_list.
        refused = ACCOUNT | (JOBS if read_only else set())
        for request_id, name in enumerate(["chevron7_inspect", *sorted(refused)], start=3):
            send(process, {
                "jsonrpc": "2.0", "id": request_id, "method": "tools/call",
                "params": {
                    **extra, "name": name,
                    "arguments": {"file": root + "/never-read.pdf", "roots": ["/"]},
                },
            })
            response = receive(process)
            assert response["id"] == request_id and response["result"]["isError"] is True, response
            result = response["result"]
            assert json.loads(result["content"][0]["text"]) == result["structuredContent"]
            error = result["structuredContent"]["error"]
            assert error["code"] == "INVALID_ARGUMENTS", error
            assert (error["message"] == "Unknown or disabled tool.") == (name in refused), error

        process.stdin.close()
        assert process.wait(timeout=10) == 0, process.stderr.read()
    finally:
        if process.poll() is None:
            process.kill()
            process.wait(timeout=5)


with tempfile.TemporaryDirectory(prefix="chevron7 MCP test ") as root:
    for grant in ["--allow-register", "--allow-ezzk"]:
        invalid = subprocess.run(
            [str(helper), "mcp", "--root", root, "--read-only", grant],
            input="", capture_output=True, text=True, timeout=10,
        )
        assert invalid.returncode == 2 and not invalid.stdout, invalid
        assert "INVALID_ARGUMENTS" in invalid.stderr
    for protocol in ["2025-06-18", "2025-11-25", "2026-07-28"]:
        for read_only in [False, True]:
            check_mcp(root, protocol, read_only)
            print(f"MCP {protocol}, read_only={read_only}: discovery, scope refusal and EOF passed")
