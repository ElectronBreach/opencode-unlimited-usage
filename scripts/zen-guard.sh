#!/usr/bin/env bash
# zen-guard — standalone proxy-mode limit guard for stock OpenCode.
set -u

SCRIPT_PATH="${BASH_SOURCE[0]}"
if command -v readlink >/dev/null 2>&1; then
    SCRIPT_PATH="$(readlink -f "$SCRIPT_PATH" 2>/dev/null || printf '%s' "$SCRIPT_PATH")"
fi
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"

# Source shared helpers when present.
if [ -f "$SCRIPT_DIR/lib.sh" ]; then
    # shellcheck source=/dev/null
    . "$SCRIPT_DIR/lib.sh"
fi

# Fallbacks for standalone/test environments.
: "${OUC_HOME:=${XDG_DATA_HOME:-$HOME/.local/share}/opencode-unlimited}"
: "${OUC_STATE_DIR:=$OUC_HOME/guard}"
: "${OUC_OFFSETS_FILE:=$OUC_STATE_DIR/offsets.json}"

if ! command -v ouc_log >/dev/null 2>&1; then
    ouc_log() { printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" >> "$OUC_STATE_DIR/guard.log"; }
fi
for _fn in ouc_trace_proxy ouc_trace_field ouc_ip_key ouc_find_warp ouc_warp_port; do
    if ! declare -F "$_fn" >/dev/null 2>&1; then
        eval "$_fn() { :; }"
    fi
done

ONCE=0
DRY_RUN=0
FROM_START=0
LOG_FILE=""
COOLDOWN="${OUC_GUARD_COOLDOWN:-75}"
INTERVAL="${OUC_GUARD_INTERVAL:-15}"

usage() {
    cat <<'EOF'
Usage: zen-guard.sh [--once] [--dry-run] [--from-start] [--log-file PATH] [--help]
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --once) ONCE=1 ;;
        --dry-run) DRY_RUN=1 ;;
        --from-start) FROM_START=1 ;;
        --log-file)
            shift
            LOG_FILE="${1:-}"
            ;;
        --help|-h) usage; exit 0 ;;
        *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

if [ -n "${OUC_GUARD_LOG_FILE:-}" ] && [ -z "$LOG_FILE" ]; then
    LOG_FILE="$OUC_GUARD_LOG_FILE"
fi

mkdir -p "$OUC_STATE_DIR"
GUARD_LOG="$OUC_STATE_DIR/guard.log"
GUARD_JSON="$OUC_STATE_DIR/guard.json"
OFFSETS_FILE="${OUC_OFFSETS_FILE:-$OUC_STATE_DIR/offsets.json}"
LOCK_FILE="$OUC_STATE_DIR/guard.lock"

glog() { printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" >> "$GUARD_LOG"; }

REGEX='FreeUsageLimitError|provider\.free-limit|FreeLimitGoActiveError|provider\.go-active|Free usage limit|QuotaExceeded|quota[_ ]?exceeded|usage[_ ]?limit|go-upsell'

# Build list of logs to scan.
LOGS=()
if [ -n "$LOG_FILE" ]; then
    LOGS+=("$LOG_FILE")
else
    LOGS+=("$HOME/.local/share/opencode/log/opencode.log")
    LOGS+=("$HOME/.local/share/opencode/log/opencode-local.log")
fi

EXISTING_LOGS=()
for f in "${LOGS[@]}"; do
    [ -f "$f" ] && EXISTING_LOGS+=("$f")
done

read_offset() {
    # args: file size
    python3 - "$OFFSETS_FILE" "$(basename "$1")" "$2" "$FROM_START" <<'PY'
import json, sys
path, key, size, from_start = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
size = int(size)
try:
    with open(path) as f:
        data = json.load(f)
except Exception:
    data = {}
if key in data and isinstance(data[key], int):
    off = data[key]
else:
    off = 0 if from_start == "1" else size
if off < 0 or off > size:
    off = 0
print(off)
PY
}

write_offset() {
    # args: basename size
    python3 - "$OFFSETS_FILE" "$1" "$2" <<'PY'
import json, os, sys
path, key, value = sys.argv[1], sys.argv[2], int(sys.argv[3])
try:
    with open(path) as f:
        data = json.load(f)
except Exception:
    data = {}
data[key] = value
tmp = path + ".tmp"
os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
with open(tmp, "w") as f:
    json.dump(data, f)
os.replace(tmp, path)
PY
}

read_guard_field() {
    # args: field default
    python3 - "$GUARD_JSON" "$1" "$2" <<'PY'
import json, sys
path, field, default = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    with open(path) as f:
        data = json.load(f)
    value = data.get(field, default)
    print("" if value is None else value)
except Exception:
    print(default)
PY
}

write_guard_state() {
    # args: now ok old new
    python3 - "$GUARD_JSON" "$1" "$2" "$3" "$4" <<'PY'
import json, os, sys
path, now, ok, old, new = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
try:
    with open(path) as f:
        data = json.load(f)
except Exception:
    data = {}
data["last_rotation_at"] = int(now)
data["last_ok"] = (ok == "true")
data["last_old"] = old
data["last_new"] = new
tmp = path + ".tmp"
with open(tmp, "w") as f:
    json.dump(data, f)
os.replace(tmp, path)
PY
}

parse_json_field() {
    # args: text field
    printf '%s' "$1" | python3 -c '
import json, sys
txt = sys.stdin.read()
field = sys.argv[1]
try:
    start = txt.find("{")
    end = txt.rfind("}")
    obj = json.loads(txt[start:end + 1])
    value = obj.get(field, "")
    print("" if value is None else value)
except Exception:
    print("")
' "$2" 2>/dev/null
}

run_hop() {
    local out rc
    out="$("$SCRIPT_DIR/zen-hop.sh" --json 2>&1)"
    rc=$?
    HOP_RC=$rc
    HOP_OUT=$out
    HOP_OK="false"
    HOP_OLD="$(parse_json_field "$out" "oldIp")"
    HOP_NEW="$(parse_json_field "$out" "newIp")"
    local ok
    ok="$(parse_json_field "$out" "ok")"
    if [ "$rc" -eq 0 ] && [ "$ok" = "True" -o "$ok" = "true" ]; then
        HOP_OK="true"
    fi
}

run_db_clean() {
    local out
    out="$("$SCRIPT_DIR/db-clean.py" --since-hours 48 --json 2>&1)" || true
    glog "db-clean: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-500)"
}

scan_logs() {
    WALL=0
    for f in ${EXISTING_LOGS[@]+"${EXISTING_LOGS[@]}"}; do
        [ -f "$f" ] || continue
        size=$(wc -c < "$f" 2>/dev/null || echo 0)
        size=${size// /}
        off=$(read_offset "$f" "$size")
        # Cap to 8MB.
        if [ $((size - off)) -gt 8388608 ]; then
            off=$((size - 8388608))
        fi
        if [ "$size" -gt "$off" ]; then
            if tail -c +$((off + 1)) "$f" 2>/dev/null | head -c 8388608 | grep -Eq "$REGEX"; then
                WALL=1
            fi
        fi
        write_offset "$(basename "$f")" "$size"
    done
}

do_rotation() {
    local now last age
    now=$(date +%s)
    last=$(read_guard_field "last_rotation_at" "0")
    last=${last:-0}
    age=$((now - last))

    if [ "$WALL" -ne 1 ]; then
        return 0
    fi

    if [ "$age" -lt "$COOLDOWN" ]; then
        glog "wall seen but in cooldown (${age}s < ${COOLDOWN}s)"
        if [ "$ONCE" -eq 1 ]; then
            echo "wall detected; cooldown ${age}s/${COOLDOWN}s"
        fi
        return 0
    fi

    # Acquire lock if flock is available.
    if command -v flock >/dev/null 2>&1; then
        exec 9>"$LOCK_FILE"
        if ! flock -n 9; then
            glog "another guard instance holds the lock; skipping"
            if [ "$ONCE" -eq 1 ]; then
                echo "wall detected; lock busy"
            fi
            return 0
        fi
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        glog "wall detected; dry-run: no rotation performed"
        if [ "$ONCE" -eq 1 ]; then
            echo "wall detected (dry-run): no rotation performed"
        fi
        return 0
    fi

    glog "wall detected; rotating"
    run_hop
    if [ "$HOP_OK" = "true" ]; then
        glog "hop ok: ${HOP_OLD:-?} -> ${HOP_NEW:-?}"
        run_db_clean
        write_guard_state "$now" "true" "${HOP_OLD:-}" "${HOP_NEW:-}"
        glog "rotation recorded (ok=true)"
        if [ "$ONCE" -eq 1 ]; then
            echo "rotated: ${HOP_OLD:-?} -> ${HOP_NEW:-?}"
        fi
    else
        glog "hop failed (rc=${HOP_RC}): $(printf '%s' "$HOP_OUT" | tr '\n' ' ' | cut -c1-300)"
        write_guard_state "$now" "false" "${HOP_OLD:-}" "${HOP_NEW:-}"
        glog "rotation recorded (ok=false); cooldown reset"
        if [ "$ONCE" -eq 1 ]; then
            echo "wall detected; hop failed"
        fi
    fi
}

if [ "$ONCE" -eq 1 ]; then
    scan_logs
    if [ "$WALL" -eq 1 ]; then
        do_rotation
    else
        glog "scan complete: no wall detected"
        echo "ok: no wall detected"
    fi
    exit 0
fi

# Loop mode.
trap 'exit 0' TERM INT
glog "zen-guard up (interval ${INTERVAL}s, cooldown ${COOLDOWN}s)"
while true; do
    scan_logs
    if [ "$WALL" -eq 1 ]; then
        do_rotation
    fi
    sleep "$INTERVAL"
done