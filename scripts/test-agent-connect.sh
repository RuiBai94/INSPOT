#!/bin/bash
# End-to-end verification of INSPOT Agent Connect:
# - Loopback security guards (Host / Origin / default read-only 403)
# - Legacy /api/* backward compatibility
# - CLI structured JSON output for all commands
# - MCP stdio JSON-RPC 2.0 handshake, tools/list, tools/call (including inline keyframe images & legacy aliases), resources/read
# - Authorized import on an isolated temporary test library (never mutates user's real library)
set -euo pipefail

cd "$(dirname "$0")/.."

AGENT_BIN="$HOME/Library/Application Support/INSPOT/bin/inspo-agent"
if [ ! -x "$AGENT_BIN" ]; then
    echo "FAIL: inspo-agent binary missing at $AGENT_BIN. Run bash scripts/build-agent.sh first." >&2
    exit 1
fi

echo "=== Part 1: Live Read-Only & Security Verification against running INSPOT (127.0.0.1:41597) ==="
python3 - "$AGENT_BIN" <<'PYEOF'
import json, os, shutil, subprocess, sys, tempfile, urllib.request, urllib.error

BIN = sys.argv[1]
API = "http://127.0.0.1:41597"
results = []

def record(name, ok, detail):
    results.append((name, ok, detail))
    print(f"[{'PASS' if ok else 'FAIL'}] {name}: {detail}", flush=True)

def run_cli(*args, env_extra=None):
    env = os.environ.copy()
    if env_extra:
        env.update(env_extra)
    p = subprocess.run([BIN, *args, "--compact"], capture_output=True, text=True, env=env, timeout=30)
    data = None
    try:
        data = json.loads(p.stdout)
    except Exception:
        pass
    return p.returncode, data, p.stdout, p.stderr

def http_req(method, path, headers=None, payload=None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    hdrs = dict(headers or {})
    if data is not None:
        hdrs["Content-Type"] = "application/json"
    req = urllib.request.Request(f"{API}{path}", data=data, headers=hdrs, method=method)
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", errors="replace")
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, {"raw": raw}

# 1. Backward compatibility of legacy Chrome Extension endpoints
code, ping = http_req("GET", "/api/ping")
record("Legacy /api/ping", code == 200 and ping.get("app") == "INSPOT", json.dumps(ping))

code_c, cols = http_req("GET", "/api/collections")
record("Legacy /api/collections", code_c == 200 and isinstance(cols, list), f"count={len(cols) if isinstance(cols, list) else -1}")

# 2. Security: browser Origin rejected on /api/v1/*
code_o, resp_o = http_req("GET", "/api/v1/health", headers={"Origin": "https://evil.example.com"})
record("Security: Origin rejected on /api/v1/*", code_o == 403 and resp_o.get("error", {}).get("code") == "ORIGIN_NOT_ALLOWED", f"status={code_o}")

# 3. Security: non-loopback Host rejected (DNS rebinding guard)
code_h, resp_h = http_req("GET", "/api/v1/health", headers={"Host": "attacker.example.com:41597"})
record("Security: Non-loopback Host rejected", code_h == 403 and resp_h.get("error", {}).get("code") == "INVALID_HOST", f"status={code_h}")

# 4. CLI doctor & health
rc, doc, _, _ = run_cli("doctor")
record("CLI doctor", rc == 0 and doc and doc.get("ok") is True, f"checks={len(doc['data']['checks']) if doc and doc.get('data') else 0}")

rc, health, _, _ = run_cli("health")
perms = (health or {}).get("data", {}).get("permissions", {})
record("CLI health (default read-only)", rc == 0 and perms.get("readOnly") is True and perms.get("allowWrite") is False, json.dumps(perms))

# 5. CLI folders
rc, folders, _, _ = run_cli("folders")
f_list = (folders or {}).get("data", {}).get("folders", [])
record("CLI folders", rc == 0 and folders and folders.get("ok") is True and len(f_list) > 0, f"folders={len(f_list)}")

# 6. CLI selection
rc, sel, _, _ = run_cli("selection")
record("CLI selection", rc == 0 and sel and sel.get("ok") is True and "view" in sel.get("data", {}), f"view={sel['data']['view'] if sel and sel.get('data') else None}, selected={sel['data']['selectedCount'] if sel and sel.get('data') else -1}")

# 7. CLI search (all, image, video)
rc, search_all, _, _ = run_cli("search", "--limit", "10")
items = (search_all or {}).get("data", {}).get("items", [])
record("CLI search (all)", rc == 0 and search_all and search_all.get("ok") is True, f"total={search_all['data']['total'] if search_all and search_all.get('data') else -1}, page={len(items)}")

rc_img, search_img, _, _ = run_cli("search", "--kind", "image", "--limit", "5")
img_items = (search_img or {}).get("data", {}).get("items", [])
record("CLI search (images)", rc_img == 0 and search_img and search_img.get("ok") is True, f"images={len(img_items)}")

rc_vid, search_vid, _, _ = run_cli("search", "--kind", "video", "--limit", "5")
vid_items = (search_vid or {}).get("data", {}).get("items", [])
record("CLI search (videos)", rc_vid == 0 and search_vid and search_vid.get("ok") is True, f"videos={len(vid_items)}")

# 8. CLI asset detail + similar
sample_id = (img_items[0]["id"] if img_items else (items[0]["id"] if items else None))
if sample_id:
    rc_a, detail, _, _ = run_cli("asset", sample_id, "--ensure-thumbnail")
    record("CLI asset detail", rc_a == 0 and detail and detail.get("ok") is True and detail["data"]["id"] == sample_id, f"name={detail['data']['name'][:40] if detail and detail.get('data') else None}")

    rc_s, sim, _, _ = run_cli("similar", sample_id, "--limit", "5")
    sim_data = (sim or {}).get("data", {})
    record("CLI similar assets", rc_s == 0 and sim and sim.get("ok") is True, f"count={sim_data.get('count')}, strategy={sim_data.get('strategy')}")

    # 9. CLI export (to temp dir with metadata manifest)
    tmp_export = tempfile.mkdtemp(prefix="inspo-agent-export-")
    try:
        rc_e, exp, _, _ = run_cli("export", "--ids", sample_id, "--dest", tmp_export, "--with-metadata")
        exp_data = (exp or {}).get("data", {})
        manifest_ok = bool(exp_data.get("manifestPath")) and os.path.exists(exp_data["manifestPath"])
        file_ok = exp_data.get("exportedCount", 0) >= 1 and os.path.exists(exp_data["items"][0]["exportedPath"])
        record("CLI export + manifest.json", rc_e == 0 and file_ok and manifest_ok, f"exported={exp_data.get('exportedCount')}, manifest={manifest_ok}")
    finally:
        shutil.rmtree(tmp_export, ignore_errors=True)
else:
    record("CLI asset/similar/export", True, "Skipped (library currently empty)")

# 10. CLI video keyframes
if vid_items:
    vid_id = vid_items[0]["id"]
    rc_k, kf, _, _ = run_cli("keyframes", vid_id, "--count", "3", "--max-width", "320")
    kf_data = (kf or {}).get("data", {})
    frames = kf_data.get("frames", [])
    frames_exist = len(frames) >= 1 and all(os.path.exists(f["path"]) for f in frames)
    record("CLI video keyframes", rc_k == 0 and kf and kf.get("ok") is True and frames_exist, f"engine={kf_data.get('engine')}, frames={len(frames)}")
else:
    record("CLI video keyframes", True, "Skipped (no video assets in library)")

# 11. Security: CLI import blocked in default read-only mode
rc_imp, imp_resp, _, _ = run_cli("import", "--link-url", "https://example.com")
imp_code = (imp_resp or {}).get("error", {}).get("code")
record("Security: CLI import blocked by default (read-only)", rc_imp == 3 and imp_code == "WRITE_NOT_AUTHORIZED", f"exit={rc_imp}, code={imp_code}")

# 12. Full live MCP stdio session (primary inspot_* + backward-compatible insposhelf_* aliases)
mcp_requests = [
    {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "e2e-agent", "version": "1.0"}}},
    {"jsonrpc": "2.0", "method": "notifications/initialized"},
    {"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}},
    {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "inspot_health", "arguments": {}}},
    {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "inspot_list_folders", "arguments": {}}},
    {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "inspot_search_assets", "arguments": {"limit": 3}}},
    {"jsonrpc": "2.0", "id": 6, "method": "resources/read", "params": {"uri": "inspot://selection"}},
    {"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": "inspot_import_assets", "arguments": {"linkUrl": "https://example.com"}}},
    {"jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": {"name": "insposhelf_health", "arguments": {}}},
    {"jsonrpc": "2.0", "id": 10, "method": "resources/read", "params": {"uri": "insposhelf://selection"}},
]
if vid_items:
    mcp_requests.append({
        "jsonrpc": "2.0", "id": 8, "method": "tools/call",
        "params": {"name": "inspot_get_video_keyframes", "arguments": {"id": vid_items[0]["id"], "count": 2, "maxWidth": 240, "includeImages": True}}
    })

wire_in = "\n".join(json.dumps(m) for m in mcp_requests) + "\n"
mcp_proc = subprocess.run([BIN, "mcp"], input=wire_in, capture_output=True, text=True, timeout=30)
mcp_lines = [l for l in mcp_proc.stdout.splitlines() if l.strip()]
by_id = {}
for line in mcp_lines:
    obj = json.loads(line)
    if "id" in obj:
        by_id[obj["id"]] = obj

init_ok = by_id.get(1, {}).get("result", {}).get("serverInfo", {}).get("name") == "inspot"
tools_ok = len(by_id.get(2, {}).get("result", {}).get("tools", [])) == 9
health_call_ok = by_id.get(3, {}).get("result", {}).get("isError") is False
folders_call_ok = by_id.get(4, {}).get("result", {}).get("isError") is False
search_call_ok = by_id.get(5, {}).get("result", {}).get("isError") is False
res_ok = bool(by_id.get(6, {}).get("result", {}).get("contents"))
imp_blocked_ok = by_id.get(7, {}).get("result", {}).get("isError") is True and "WRITE_NOT_AUTHORIZED" in by_id[7]["result"]["content"][0]["text"]
legacy_alias_ok = by_id.get(9, {}).get("result", {}).get("isError") is False and bool(by_id.get(10, {}).get("result", {}).get("contents"))

record("MCP stdio initialize + tools/list (9 tools)", init_ok and tools_ok, f"init={init_ok}, tools={len(by_id.get(2, {}).get('result', {}).get('tools', []))}")
record("MCP stdio read tools & resources/read", health_call_ok and folders_call_ok and search_call_ok and res_ok, "health/folders/search/selection OK")
record("MCP stdio legacy insposhelf_* alias compat", legacy_alias_ok, "insposhelf_health & insposhelf://selection OK")
record("MCP stdio write tool blocked in read-only mode", imp_blocked_ok, "WRITE_NOT_AUTHORIZED returned")

if 8 in by_id:
    content = by_id[8].get("result", {}).get("content", [])
    img_blocks = [c for c in content if c.get("type") == "image"]
    record("MCP stdio video keyframes with inline image blocks", len(img_blocks) >= 1 and by_id[8]["result"]["isError"] is False, f"imageBlocks={len(img_blocks)}")

failed = [r for r in results if not r[1]]
print(f"\nPart 1 Summary: {len(results)-len(failed)} passed, {len(failed)} failed")
sys.exit(0 if not failed else 1)
PYEOF

echo ""
echo "=== Part 2: Isolated Authorized Write/Import Test (separate port 41598 & temp library) ==="
APP_BIN="/Applications/INSPOT.app/Contents/MacOS/INSPOT"
TEST_PORT=41598
TEST_LIB="$(mktemp -d /tmp/inspo-agent-write-test.XXXXXX)"
TEST_CFG="$TEST_LIB/agent-connect.json"
TEST_LOG="$TEST_LIB/app.log"
TEST_IMG="$TEST_LIB/sample.png"
APP_PID=""

cleanup_part2() {
    if [ -n "$APP_PID" ]; then
        kill "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
    fi
    rm -rf "$TEST_LIB"
}
trap cleanup_part2 EXIT

# Create a valid 8x8 PNG sample
python3 - "$TEST_IMG" <<'PYEOF'
import base64, sys
png = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAE0lEQVR42mP8z8BQz0AEYBxVSF+FABJADveWkH6oAAAAAElFTkSuQmCC")
open(sys.argv[1], "wb").write(png)
PYEOF

INSPO_LIBRARY_PATH="$TEST_LIB" \
INSPO_API_PORT="$TEST_PORT" \
INSPO_AGENT_CONFIG="$TEST_CFG" \
INSPO_AGENT_TEST_ALLOW_WRITE=1 \
"$APP_BIN" >"$TEST_LOG" 2>&1 &
APP_PID=$!

READY=0
for _ in $(seq 1 40); do
    if curl -s "http://127.0.0.1:$TEST_PORT/api/v1/health" | grep -q '"ok":true'; then
        READY=1
        break
    fi
    sleep 0.4
done
if [ "$READY" -ne 1 ]; then
    echo "FAIL: Isolated INSPOT instance did not start on port $TEST_PORT"
    cat "$TEST_LOG"
    exit 1
fi

python3 - "$AGENT_BIN" "$TEST_CFG" "$TEST_PORT" "$TEST_IMG" <<'PYEOF'
import json, os, subprocess, sys

BIN, CFG, PORT, IMG = sys.argv[1:5]
env = os.environ.copy()
env["INSPO_AGENT_CONFIG"] = CFG
env["INSPO_API_PORT"] = PORT

def run_cli(*args, extra_env=None):
    e = dict(env)
    if extra_env:
        e.update(extra_env)
    p = subprocess.run([BIN, *args, "--compact"], capture_output=True, text=True, env=e, timeout=30)
    return p.returncode, json.loads(p.stdout)

# 1. Verify write is authorized on isolated instance
rc, h = run_cli("health")
assert rc == 0 and h["data"]["permissions"]["allowWrite"] is True, f"Expected allowWrite=True: {h}"
print("[PASS] Isolated health reports allowWrite=True")

# 2. Verify client-side --read-only STILL blocks import even when server allows write
rc_ro, ro_resp = run_cli("import", "--paths", IMG, "--read-only")
assert rc_ro == 3 and ro_resp["error"]["code"] == "READ_ONLY_MODE", f"Expected READ_ONLY_MODE: {ro_resp}"
print("[PASS] Client --read-only lock blocks import even when server write is enabled")

# 3. Verify authorized local file import with tags, note, rating
rc_imp, imp = run_cli("import", "--paths", IMG, "--title", "Agent Test Swatch", "--tags", "agent,test", "--note", "Imported via Agent Connect", "--rating", "5")
assert rc_imp == 0 and imp["ok"] is True and imp["data"]["importedCount"] == 1, f"Import failed: {imp}"
asset_id = imp["data"]["items"][0]["assetId"]
print(f"[PASS] Authorized file import succeeded (assetId={asset_id})")

# 4. Verify imported asset is searchable and metadata persisted
rc_d, detail = run_cli("asset", asset_id)
assert rc_d == 0 and detail["data"]["name"] == "Agent Test Swatch" and detail["data"]["rating"] == 5 and "agent" in detail["data"]["tags"], f"Detail mismatch: {detail}"
print("[PASS] Imported asset metadata verified via CLI asset detail")

# 5. Verify link import via MCP stdio
mcp_in = "\n".join([
    json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "write-e2e", "version": "1.0"}}}),
    json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}),
    json.dumps({"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "inspot_import_assets", "arguments": {"linkUrl": "https://apple.com", "title": "Apple Design", "tags": ["web"]}}}),
]) + "\n"
p = subprocess.run([BIN, "mcp"], input=mcp_in, capture_output=True, text=True, env=env, timeout=30)
lines = [json.loads(l) for l in p.stdout.splitlines() if l.strip()]
call_res = [m for m in lines if m.get("id") == 2][0]["result"]
assert call_res["isError"] is False and call_res["structuredContent"]["importedCount"] == 1, f"MCP import failed: {call_res}"
print("[PASS] Authorized MCP stdio inspot_import_assets succeeded")

print("\nALL AGENT CONNECT E2E CHECKS PASSED!")
PYEOF
