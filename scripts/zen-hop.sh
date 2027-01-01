#!/usr/bin/env bash
# zen-hop — manual WARP identity rotation for proxy mode.
set -u

SCRIPT_PATH="${BASH_SOURCE[0]}"
if command -v readlink >/dev/null 2>&1; then
    SCRIPT_PATH="$(readlink -f "$SCRIPT_PATH" 2>/dev/null || printf '%s' "$SCRIPT_PATH")"
fi
SCRIPT_DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd)"
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

JSON=0

usage() {
    cat <<'USAGE'
Usage: zen-hop.sh [--json] [--help]

Rotate the current Cloudflare WARP registration/proxy identity.
USAGE
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --json) JSON=1 ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done

WARP="$(ouc_find_warp)"
if [ -z "$WARP" ]; then
    if [ "$JSON" -eq 1 ]; then
        printf '%s\n' '{"ok":false,"error":"warp-cli not found"}'
    else
        echo "zen-hop: warp-cli not found" >&2
    fi
    exit 1
fi

warp() {
    "$WARP" --accept-tos "$@"
}

fail_now() {
    local msg="$1"
    warp connect >/dev/null 2>&1 || true
    mkdir -p "$OUC_STATE_DIR"
    python3 - "$OUC_STATE_FILE" "$msg" <<'PY' 2>/dev/null
import json
import os
import sys

path = sys.argv[1]
msg = sys.argv[2]
try:
    with open(path, "r", encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    data = {}

if not isinstance(data, dict):
    data = {}
data["lastRotation"] = {"ok": False, "error": msg}
os.makedirs(os.path.dirname(path), exist_ok=True)
fd, tmp = __import__("tempfile").mkstemp(dir=os.path.dirname(path))
with os.fdopen(fd, "w", encoding="utf-8") as f:
    json.dump(data, f)
    f.flush()
    os.fsync(f.fileno())
os.replace(tmp, path)
PY

    if [ "$JSON" -eq 1 ]; then
        python3 -c 'import json,sys; print(json.dumps({"ok":False,"error":sys.argv[1]}))' "$msg"
    else
        echo "zen-hop: $msg" >&2
    fi
    exit 1
}

# Ensure WARP is connected.
if ! warp status 2>/dev/null | grep -q 'Connected'; then
    warp connect >/dev/null 2>&1 || true
    connected=0
    for _ in 1 2 3 4 5; do
        sleep 1.5
        if warp status 2>/dev/null | grep -q 'Connected'; then
            connected=1
            break
        fi
    done
    if [ "$connected" -ne 1 ]; then
        fail_now "warp is not connected"
    fi
fi

PORT="$(ouc_warp_port)"
if [ -z "$PORT" ]; then
    fail_now "WARP is not in WarpProxy mode; run: warp-cli --accept-tos mode proxy, warp-cli --accept-tos proxy port $OUC_DEFAULT_WARP_PORT, warp-cli --accept-tos connect"
fi

# Baseline trace.
baseline_body="$(ouc_trace_proxy "$PORT" 2>/dev/null)" || baseline_body=""
if [ -z "$baseline_body" ]; then
    fail_now "baseline trace through proxy failed"
fi

baseline_warp="$(ouc_trace_field "$baseline_body" warp)"
baseline_ip="$(ouc_trace_field "$baseline_body" ip)"
case "$baseline_warp" in
    on|plus) ;;
    *) fail_now "baseline trace is not warp=on/plus" ;;
esac
if [ -z "$baseline_ip" ]; then
    fail_now "baseline trace has no ip"
fi

old_ip="$baseline_ip"
old_key="$(ouc_ip_key "$old_ip")"
if [ -z "$old_key" ]; then
    fail_now "could not normalize baseline ip"
fi

# Load hop count.
OLD_HOPS="$(python3 - "$OUC_STATE_FILE" <<'PY' 2>/dev/null
import json
import sys

path = sys.argv[1]
try:
    with open(path, "r", encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    data = {}
if not isinstance(data, dict):
    data = {}
value = data.get("hops", 0)
try:
    print(int(value))
except (TypeError, ValueError):
    print(0)
PY
)"
OLD_HOPS="${OLD_HOPS:-0}"
case "$OLD_HOPS" in
    ''|*[!0-9]*) OLD_HOPS=0 ;;
esac

FOUND_IP=""
FOUND_KEY=""
METHOD=""
ACCEPT_MODE="strict"

FOUND_PREFIX=""

ip_differs() {
    # strict: new /64 prefix; relaxed: any new full /128 exit.
    if [ "$1" = "strict" ]; then
        [ -n "$2" ] && [ "$2" != "$old_key" ]
    else
        [ -n "$2" ] && [ "$2" != "$old_ip" ]
    fi
}

identity_matches() {
    # strict: compare /64 keys; relaxed: compare full exit IPs.
    if [ "$1" = "strict" ]; then
        [ -n "$2" ] && [ "$2" = "$FOUND_PREFIX" ]
    else
        [ -n "$3" ] && [ "$3" = "$FOUND_IP" ]
    fi
}

poll_for_new_ip() {
    # $1 = strict|relaxed. The new identity must be seen on two consecutive
    # proxy traces so a transient post-rotation identity is not recorded.
    local mode="$1" i body wfield ip2 key2 stable=0 prev=""
    for i in $(seq 1 20); do
        sleep 1.5
        body="$(ouc_trace_proxy "$PORT" 2>/dev/null)" || body=""
        [ -n "$body" ] || { prev=""; stable=0; continue; }
        wfield="$(ouc_trace_field "$body" warp)"
        ip2="$(ouc_trace_field "$body" ip)"
        key2="$(ouc_ip_key "$ip2")"
        if { [ "$wfield" = "on" ] || [ "$wfield" = "plus" ]; } \
            && ip_differs "$mode" "$ip2"; then
            if [ "$mode" = "strict" ]; then prev="$key2"; else prev="$ip2"; fi
            stable=$((stable + 1))
            if [ "$stable" -ge 2 ]; then
                FOUND_IP="$ip2"
                FOUND_KEY="$key2"
                FOUND_PREFIX="$key2"
                return 0
            fi
        else
            prev=""
            stable=0
        fi
    done
    return 1
}

# Primary rotation. First pass wants a brand-new /64; second pass accepts any
# new /128 exit because the free WARP pool reuses regional /64s constantly.
for _pass in strict relaxed; do
    for _ in 1 2 3; do
        warp tunnel rotate-keys >/dev/null 2>&1 || true
        warp connect >/dev/null 2>&1 || true
        if poll_for_new_ip "$_pass"; then
            METHOD="rotate-keys"
            ACCEPT_MODE="$_pass"
            break
        fi
        warp disconnect >/dev/null 2>&1 || true
        sleep 0.7
        warp connect >/dev/null 2>&1 || true
    done
    [ -n "$FOUND_IP" ] && break
done

# Fallback rotation.
if [ -z "$FOUND_IP" ]; then
    for _pass in strict relaxed; do
        for _ in 1 2; do
            warp disconnect >/dev/null 2>&1 || true
            warp registration delete >/dev/null 2>&1 || true
            sleep 0.9
            if ! warp registration new >/dev/null 2>&1; then
                warp register >/dev/null 2>&1 || true
            fi
            # registration new may reset mode to default; keep the proxy lane alive.
            settings_after="$(warp settings 2>/dev/null || true)"
            if ! printf '%s\n' "$settings_after" | grep -qi 'WarpProxy'; then
                warp mode proxy >/dev/null 2>&1 || true
                warp proxy port "$PORT" >/dev/null 2>&1 || true
            fi
            warp connect >/dev/null 2>&1 || true
            if poll_for_new_ip "$_pass"; then
                METHOD="registration"
                ACCEPT_MODE="$_pass"
                break
            fi
        done
        [ -n "$FOUND_IP" ] && break
    done
fi

# Final settle check: the accepted identity must still be the exit after a pause.
if [ -n "$FOUND_IP" ] && [ -n "$FOUND_KEY" ]; then
    sleep 2
    final_body="$(ouc_trace_proxy "$PORT" 2>/dev/null)" || final_body=""
    final_warp="$(ouc_trace_field "$final_body" warp)"
    final_ip="$(ouc_trace_field "$final_body" ip)"
    final_key="$(ouc_ip_key "$final_ip")"
    if { [ "$final_warp" != "on" ] && [ "$final_warp" != "plus" ]; } \
        || ! identity_matches "$ACCEPT_MODE" "$final_key" "$final_ip"; then
        FOUND_IP=""
        FOUND_KEY=""
        FOUND_PREFIX=""
        METHOD=""
    fi
fi

if [ -z "$FOUND_IP" ] || [ -z "$FOUND_KEY" ] || [ -z "$METHOD" ]; then
    fail_now "rotation failed to obtain a new warp identity"
fi

new_ip="$FOUND_IP"
new_key="$FOUND_KEY"

# Success: update state atomically.
mkdir -p "$OUC_STATE_DIR"
python3 - "$OUC_STATE_FILE" "$old_ip" "$new_ip" "$old_key" "$new_key" "$METHOD" "$OLD_HOPS" <<'PY' 2>/dev/null
import json
import os
import sys
import tempfile
import time

path = sys.argv[1]
old_ip = sys.argv[2]
new_ip = sys.argv[3]
old_key = sys.argv[4]
new_key = sys.argv[5]
method = sys.argv[6]
old_hops = int(sys.argv[7])

try:
    with open(path, "r", encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    data = {}
if not isinstance(data, dict):
    data = {}

blacklist = data.get("blacklist", [])
if not isinstance(blacklist, list):
    blacklist = []
blacklist = [str(x) for x in blacklist if x is not None]
blacklist = list(dict.fromkeys(blacklist + [old_key]))[-8:]

now = int(time.time())
data["blacklist"] = blacklist
data["hops"] = old_hops + 1
data["current"] = new_ip
data["last_hop"] = now
data["lastRotation"] = {
    "ok": True,
    "method": method,
    "oldIp": old_ip,
    "newIp": new_ip,
    "oldKey": old_key,
    "newKey": new_key,
    "at": now,
}

os.makedirs(os.path.dirname(path), exist_ok=True)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
with os.fdopen(fd, "w", encoding="utf-8") as f:
    json.dump(data, f)
    f.flush()
    os.fsync(f.fileno())
os.replace(tmp, path)
PY

hops=$((OLD_HOPS + 1))
if [ "$JSON" -eq 1 ]; then
    python3 -c 'import json,sys; print(json.dumps({"ok":True,"oldIp":sys.argv[1],"newIp":sys.argv[2],"oldKey":sys.argv[3],"newKey":sys.argv[4],"method":sys.argv[5],"hops":int(sys.argv[6])}))' \
        "$old_ip" "$new_ip" "$old_key" "$new_key" "$METHOD" "$hops"
else
    echo "rotated: $old_ip -> $new_ip ($METHOD), hops=$hops"
fi

exit 0
