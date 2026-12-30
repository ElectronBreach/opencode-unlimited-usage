#!/usr/bin/env bash
# Shared helpers for opencode-unlimited proxy-mode tooling.
# Pure/read-only: no state mutations, safe under `set -u`.

OUC_BRAND="opencode-unlimited"
OUC_HOME="${OUC_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode-unlimited}"
OUC_STATE_DIR="$OUC_HOME/guard"
OUC_STATE_FILE="$OUC_STATE_DIR/state.json"
OUC_OFFSETS_FILE="$OUC_STATE_DIR/offsets.json"
OUC_DEFAULT_WARP_PORT=40000

ouc_log() {
    printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" >&2
}

ouc_find_warp() {
    if [ -n "${OUC_WARP_BIN:-}" ] && [ -x "${OUC_WARP_BIN}" ]; then
        printf '%s\n' "${OUC_WARP_BIN}"
        return 0
    fi
    if command -v warp-cli >/dev/null 2>&1; then
        command -v warp-cli
        return 0
    fi
    local candidate
    for candidate in /usr/bin/warp-cli /usr/local/bin/warp-cli "$HOME/.local/bin/warp-cli"; do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    printf '\n'
    return 0
}

ouc_warp_port() {
    if [ -n "${OUC_WARP_PORT:-}" ]; then
        printf '%s\n' "${OUC_WARP_PORT}"
        return 0
    fi

    local warp settings port
    warp="${1:-}"
    [ -n "$warp" ] || warp="$(ouc_find_warp)"
    [ -n "$warp" ] || { printf '\n'; return 0; }

    settings="$("$warp" --accept-tos settings 2>/dev/null)" || settings=""

    if printf '%s\n' "$settings" | grep -q 'WarpProxy'; then
        port="$(printf '%s\n' "$settings" | sed -n 's/.*WarpProxy on port \([0-9][0-9]*\).*/\1/p' | head -n 1)"
        if [ -n "$port" ]; then
            printf '%s\n' "$port"
        else
            printf '%s\n' "40000"
        fi
    else
        printf '\n'
    fi
    return 0
}

ouc_trace_proxy() {
    local port="${1:-}"
    if [ -z "$port" ]; then
        port="$(ouc_warp_port)"
    fi
    [ -n "$port" ] || return 1
    curl -fsS -m 10 --noproxy '' -x "http://127.0.0.1:${port}" \
        https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null
}

ouc_trace_field() {
    local body="${1:-}" key="${2:-}"
    printf '%s\n' "$body" | awk -F= -v k="$key" '
        $1 == k { sub(/^[^=]*=/, ""); print; exit }
    '
}

ouc_ip_key() {
    python3 - "$1" <<'PY' 2>/dev/null
import sys
import ipaddress

raw = (sys.argv[1] or "").strip()
try:
    ip = ipaddress.ip_address(raw)
except ValueError:
    print("")
    raise SystemExit(0)

if isinstance(ip, ipaddress.IPv6Address):
    print(":".join(part.lstrip("0") or "0" for part in ip.exploded.split(":")[:4]))
else:
    print(str(ip))
PY
}

ouc_now_ms() {
    date +%s%3N
}

ouc_now_s() {
    date +%s
}
