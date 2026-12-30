#!/bin/bash
# doctor.sh — read-only health report for the proxy-mode WARP lane.
set -u

SCRIPT_PATH="${BASH_SOURCE[0]:-}"
if command -v readlink >/dev/null 2>&1; then
  SCRIPT_PATH="$(readlink -f "$SCRIPT_PATH" 2>/dev/null || printf '%s' "$SCRIPT_PATH")"
fi
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"

if [ -f "$SCRIPT_DIR/lib.sh" ]; then
  # shellcheck source=/dev/null
  . "$SCRIPT_DIR/lib.sh"
fi

: "${OUC_BRAND:=opencode-unlimited}"
: "${OUC_HOME:=$HOME/.local/share/opencode-unlimited}"
: "${OUC_STATE_DIR:=$OUC_HOME}"

ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }

HARD=0

find_real_binary() {
  if [ -n "${OUC_REAL_BIN:-}" ] && [ -x "${OUC_REAL_BIN}" ]; then
    printf '%s' "$OUC_REAL_BIN"
    return 0
  fi
  if [ -r "$OUC_HOME/real-opencode.path" ]; then
    local line=""
    IFS= read -r line < "$OUC_HOME/real-opencode.path" || true
    if [ -n "$line" ] && [ -x "$line" ]; then
      printf '%s' "$line"
      return 0
    fi
  fi
  if [ -x "$HOME/.opencode/bin/opencode" ]; then
    printf '%s' "$HOME/.opencode/bin/opencode"
    return 0
  fi
  local cand=""
  if command -v opencode >/dev/null 2>&1; then
    cand="$(command -v opencode)"
  fi
  if [ -n "$cand" ] && [ -x "$cand" ] && [ "$cand" != "$HOME/.local/bin/opencode" ]; then
    if ! grep -q 'zen-lane' "$cand" 2>/dev/null; then
      printf '%s' "$cand"
      return 0
    fi
  fi
  return 1
}

find_warp_binary() {
  if [ -n "${OUC_WARP_BIN:-}" ] && [ -x "${OUC_WARP_BIN}" ]; then
    printf '%s' "$OUC_WARP_BIN"
    return 0
  fi
  if type ouc_find_warp >/dev/null 2>&1; then
    local w=""
    w="$(ouc_find_warp 2>/dev/null || true)"
    if [ -n "$w" ] && [ -x "$w" ]; then
      printf '%s' "$w"
      return 0
    fi
  fi
  if command -v warp-cli >/dev/null 2>&1; then
    command -v warp-cli
    return 0
  fi
  local p
  for p in /usr/bin/warp-cli /usr/local/bin/warp-cli "$HOME/.local/bin/warp-cli"; do
    if [ -x "$p" ]; then
      printf '%s' "$p"
      return 0
    fi
  done
  return 1
}

resolve_port() {
  local port=""
  if type ouc_warp_port >/dev/null 2>&1; then
    port="$(ouc_warp_port 2>/dev/null || true)"
    if [ -z "$port" ]; then
      local w=""
      w="$(find_warp_binary 2>/dev/null || true)"
      port="$(ouc_warp_port "${w:-}" 2>/dev/null || true)"
    fi
  fi
  case "${port:-}" in
    ''|*[!0-9]*) port=40000 ;;
  esac
  printf '%s' "$port"
}

trace_field() {
  local name="$1" text="$2" v=""
  if type ouc_trace_field >/dev/null 2>&1; then
    v="$(ouc_trace_field "$text" "$name" 2>/dev/null | head -n 1 || true)"
    [ -n "$v" ] || v="$(ouc_trace_field "$name" "$text" 2>/dev/null | head -n 1 || true)"
  fi
  if [ -z "$v" ]; then
    v="$(printf '%s\n' "$text" | sed -n "s/^${name}=//p" | head -n 1)"
  fi
  printf '%s' "$v"
}

ip_key() {
  local ip="$1" v=""
  if type ouc_ip_key >/dev/null 2>&1; then
    v="$(ouc_ip_key "$ip" 2>/dev/null | head -n 1 || true)"
  fi
  if [ -z "$v" ]; then
    case "$ip" in
      *:*) v="$(printf '%s' "$ip" | cut -d: -f1-4)" ;;
      *) v="$ip" ;;
    esac
  fi
  printf '%s' "$v"
}

REAL="$(find_real_binary 2>/dev/null || true)"
PORT="$(resolve_port)"
WARP="$(find_warp_binary 2>/dev/null || true)"

STATE_FILE="${OUC_STATE_FILE:-}"
if [ -z "$STATE_FILE" ]; then
  for cand in "${OUC_STATE_DIR:-}/state.json" "$OUC_HOME/guard/state.json" "$OUC_HOME/state.json" "${OUC_STATE_DIR:-}/guard/state.json"; do
    if [ -n "$cand" ] && [ -f "$cand" ]; then
      STATE_FILE="$cand"
      break
    fi
  done
fi

echo ""
echo "  ============================="
echo "  $OUC_BRAND — doctor"
echo "  ============================="
echo ""

echo "── install ──"
if [ -d "$OUC_HOME" ]; then
  ok "OUC_HOME exists: $OUC_HOME"
else
  warn "OUC_HOME missing: $OUC_HOME"
fi

REAL_PATH_FILE="$OUC_HOME/real-opencode.path"
if [ -r "$REAL_PATH_FILE" ]; then
  RP_FIRST=""
  IFS= read -r RP_FIRST < "$REAL_PATH_FILE" || true
  if [ -n "$RP_FIRST" ] && [ -x "$RP_FIRST" ]; then
    ok "real-opencode.path: $RP_FIRST"
  else
    warn "real-opencode.path not executable: ${RP_FIRST:-<empty>}"
  fi
else
  warn "real-opencode.path unreadable"
fi

SHIM="$HOME/.local/bin/opencode"
if [ -e "$SHIM" ]; then
  if grep -q 'zen-lane' "$SHIM" 2>/dev/null; then
    ok "shim references zen-lane"
  else
    bad "shim does not reference zen-lane"
    HARD=1
  fi
else
  bad "shim missing: $SHIM"
  HARD=1
fi

for tool in opencode-unlimited-hop opencode-unlimited-doctor; do
  if [ -e "$HOME/.local/bin/$tool" ]; then
    ok "$tool present"
  else
    warn "$tool missing"
  fi
done

echo "── opencode ──"
if [ -n "$REAL" ]; then
  VER_OUT="$(timeout 10 "$REAL" --version 2>&1 || true)"
  if [ -n "$VER_OUT" ]; then
    ok "version: $VER_OUT"
  else
    warn "version: no output"
  fi
else
  bad "real opencode binary missing"
  HARD=1
fi

echo "── warp ──"
if [ -n "$WARP" ] && [ -x "$WARP" ]; then
  ok "warp-cli: $WARP"
  STATUS_LINE="$("$WARP" --accept-tos status 2>/dev/null | head -n 1 || true)"
  [ -n "$STATUS_LINE" ] || STATUS_LINE="$("$WARP" status 2>/dev/null | head -n 1 || true)"
  info "status: ${STATUS_LINE:-<none>}"
  SETTINGS_OUT="$("$WARP" --accept-tos settings 2>/dev/null || "$WARP" settings 2>/dev/null || true)"
  if printf '%s\n' "$SETTINGS_OUT" | grep -qi 'WarpProxy'; then
    ok "settings: WarpProxy"
  else
    warn "settings: WarpProxy not indicated"
  fi
  SETTINGS_PORT="$(printf '%s\n' "$SETTINGS_OUT" | grep -iE 'proxy.*port|port.*proxy' | grep -oE '[0-9]{2,5}' | head -n 1 || true)"
  if [ -n "$SETTINGS_PORT" ]; then
    if [ "$SETTINGS_PORT" = "$PORT" ]; then
      ok "port: $SETTINGS_PORT"
    else
      warn "port: settings=$SETTINGS_PORT expected=$PORT"
    fi
  else
    warn "port: not found in settings"
  fi
else
  warn "warp-cli not found"
fi

echo "── proxy trace ──"
PROXY_TRACE=""
if type ouc_trace_proxy >/dev/null 2>&1; then
  PROXY_TRACE="$(ouc_trace_proxy "$PORT" 2>/dev/null || true)"
  [ -n "$PROXY_TRACE" ] || PROXY_TRACE="$(ouc_trace_proxy 2>/dev/null || true)"
fi
if [ -z "$PROXY_TRACE" ]; then
  PROXY_TRACE="$(curl -fsS -m 10 --noproxy '' -x "http://127.0.0.1:$PORT" https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
fi

PROXY_WARP="$(trace_field warp "$PROXY_TRACE")"
PROXY_IP="$(trace_field ip "$PROXY_TRACE")"
PROXY_COLO="$(trace_field colo "$PROXY_TRACE")"
if [ -n "$PROXY_IP" ]; then
  PROXY_KEY="$(ip_key "$PROXY_IP")"
else
  PROXY_KEY=""
fi

if [ "$PROXY_WARP" = "on" ] || [ "$PROXY_WARP" = "plus" ]; then
  if [ -n "$PROXY_IP" ]; then
    ok "proxy trace: warp=$PROXY_WARP ip=$PROXY_IP colo=${PROXY_COLO:-?} /64=${PROXY_KEY:-?}"
  else
    bad "proxy trace: warp=$PROXY_WARP but ip missing"
    HARD=1
  fi
else
  bad "proxy trace: warp=${PROXY_WARP:-<none>} (expected on or plus)"
  HARD=1
  [ -n "$PROXY_IP" ] && info "ip=${PROXY_IP}"
fi

echo "── direct trace (info) ──"
DIRECT_TRACE="$(curl -fsS -m 10 --noproxy '*' https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
DIRECT_IP="$(trace_field ip "$DIRECT_TRACE")"
DIRECT_WARP="$(trace_field warp "$DIRECT_TRACE")"
if [ -n "$DIRECT_IP" ]; then
  info "direct ip=${DIRECT_IP} warp=${DIRECT_WARP:-?}"
else
  warn "direct trace unavailable"
fi

echo "── guard ──"
GUARD_STATUS="$(systemctl --user is-active opencode-unlimited-guard.service 2>/dev/null || true)"
if [ "$GUARD_STATUS" = "active" ]; then
  ok "guard service: active"
else
  warn "guard service: ${GUARD_STATUS:-inactive}"
fi

if [ -n "$STATE_FILE" ] && [ -f "$STATE_FILE" ]; then
  ok "state file: $STATE_FILE"
  python3 - "$STATE_FILE" <<'PY'
import json, sys

path = sys.argv[1]
try:
    d = json.load(open(path))
except Exception as e:
    print(f"    state unreadable: {e}")
    sys.exit(0)

if not isinstance(d, dict):
    print("    state is not a JSON object")
    sys.exit(0)

def get(*keys):
    for key in keys:
        if key in d and d.get(key) is not None:
            return d.get(key)
    return None

hops = get("hops", "rotations", "hop_count")
current = get("current", "current_ip", "current_v6")
blacklist = get("blacklist", "burned", "blocked")
if isinstance(blacklist, list):
    blacklist_count = len(blacklist)
elif blacklist is None:
    blacklist_count = "?"
else:
    blacklist_count = blacklist

print(f"    hops={hops if hops is not None else '?'} current={current if current not in (None, '') else '?'} blacklist={blacklist_count}")

last = get("lastRotation", "last_rotation", "lastHop", "last_hop")
if isinstance(last, dict):
    okv = last.get("ok", last.get("success", "?"))
    method = last.get("method", last.get("mode", "?"))
    old = last.get("oldIp", last.get("old", last.get("old_ip", last.get("from", "?"))))
    new = last.get("newIp", last.get("new", last.get("new_ip", last.get("to", "?"))))
    if not okv and last.get("error"):
        print(f"    lastRotation: ok={okv} error={last.get('error')}")
    else:
        print(f"    lastRotation: ok={okv} method={method} {old} -> {new}")
elif last is not None:
    print(f"    lastRotation: {last}")
else:
    okv = get("lastRotationOk", "last_rotation_ok")
    method = get("lastRotationMethod", "last_rotation_method")
    old = get("lastRotationOld", "last_rotation_old", "old", "old_ip")
    new = get("lastRotationNew", "last_rotation_new", "new", "new_ip")
    if any(v is not None for v in (okv, method, old, new)):
        print(f"    lastRotation: ok={okv if okv is not None else '?'} method={method if method is not None else '?'} {old if old is not None else '?'} -> {new if new is not None else '?'}")
    else:
        print("    lastRotation: (not recorded)")
PY
else
  warn "state file not found"
fi

GUARD_LOG=""
for cand in "${OUC_STATE_DIR:-}/guard.log" "$OUC_HOME/guard/guard.log" "$OUC_HOME/guard.log" "${OUC_STATE_DIR:-}/guard/guard.log"; do
  if [ -n "$cand" ] && [ -f "$cand" ]; then
    GUARD_LOG="$cand"
    break
  fi
done
if [ -n "$GUARD_LOG" ]; then
  ok "guard log: $GUARD_LOG"
  info "tail:"
  tail -n 5 "$GUARD_LOG" 2>/dev/null | sed 's/^/    /'
else
  warn "guard log not found (expected under $OUC_HOME)"
fi

echo "── opencode service env ──"
if [ -n "$REAL" ]; then
  SERVICE_STATUS="$(timeout 10 "$REAL" service status 2>/dev/null || true)"
  if printf '%s\n' "$SERVICE_STATUS" | grep -qiE 'running|active'; then
    ok "service status: running"
  else
    warn "service status: stopped or unknown (config still checked)"
  fi
  SERVICE_ENV="$(timeout 10 "$REAL" service get env 2>/dev/null || true)"
  if printf '%s\n' "$SERVICE_ENV" | grep -i 'HTTPS_PROXY' | grep -q "127.0.0.1:$PORT"; then
    ok "service env HTTPS_PROXY contains 127.0.0.1:$PORT"
  else
    warn "service env HTTPS_PROXY missing 127.0.0.1:$PORT"
  fi
else
  warn "service env check skipped: no real binary"
fi

echo "── data ──"
for p in "$HOME/.local/share/opencode/log" "$HOME/.local/share/opencode/log/opencode.log"; do
  if [ -e "$p" ]; then
    if [ -d "$p" ]; then
      ok "log dir exists: $p"
      find "$p" -maxdepth 1 -type f -printf '    %f %s bytes\n' 2>/dev/null || true
    else
      ok "log file: $p ($(stat -c%s "$p" 2>/dev/null || echo '?') bytes)"
    fi
  else
    warn "missing: $p"
  fi
done

DB="$HOME/.local/share/opencode/opencode.db"
if [ -e "$DB" ]; then
  if [ -r "$DB" ]; then
    ok "db: $DB ($(stat -c%s "$DB" 2>/dev/null || echo '?') bytes, readable)"
  else
    warn "db unreadable: $DB"
  fi
else
  warn "db missing: $DB"
fi

echo ""
if [ "$HARD" -eq 0 ]; then
  ok "doctor: OK"
  exit 0
else
  bad "doctor: HARD FAILURES DETECTED"
  exit 1
fi
