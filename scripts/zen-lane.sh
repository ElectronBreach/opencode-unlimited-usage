#!/bin/bash
# zen-lane.sh — launch the real opencode binary through the WARP proxy lane.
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

# Resolve the real opencode binary without mutating anything.
REAL=""
if [ -n "${OUC_REAL_BIN:-}" ] && [ -x "${OUC_REAL_BIN}" ]; then
  REAL="$OUC_REAL_BIN"
fi

if [ -z "${REAL:-}" ] && [ -r "$OUC_HOME/real-opencode.path" ]; then
  FIRST_LINE=""
  IFS= read -r FIRST_LINE < "$OUC_HOME/real-opencode.path" || true
  if [ -n "${FIRST_LINE:-}" ] && [ -x "$FIRST_LINE" ]; then
    REAL="$FIRST_LINE"
  fi
fi

if [ -z "${REAL:-}" ] && [ -x "$HOME/.opencode/bin/opencode" ]; then
  REAL="$HOME/.opencode/bin/opencode"
fi

if [ -z "${REAL:-}" ]; then
  CAND=""
  if command -v opencode >/dev/null 2>&1; then
    CAND="$(command -v opencode)"
  fi
  if [ -n "${CAND:-}" ] && [ -x "$CAND" ] && [ "$CAND" != "$HOME/.local/bin/opencode" ]; then
    if ! grep -q 'zen-lane' "$CAND" 2>/dev/null; then
      REAL="$CAND"
    fi
  fi
fi

if [ -z "${REAL:-}" ] || [ ! -x "$REAL" ]; then
  echo "opencode-unlimited: real opencode binary not found (set OUC_REAL_BIN or install OpenCode)" >&2
  exit 1
fi

# Discover the WARP proxy port.
PORT=""
if type ouc_warp_port >/dev/null 2>&1; then
  PORT="$(ouc_warp_port 2>/dev/null || true)"
  if [ -z "${PORT:-}" ]; then
    WARP_BIN=""
    if type ouc_find_warp >/dev/null 2>&1; then
      WARP_BIN="$(ouc_find_warp 2>/dev/null || true)"
    fi
    PORT="$(ouc_warp_port "${WARP_BIN:-}" 2>/dev/null || true)"
  fi
fi
case "${PORT:-}" in
  ''|*[!0-9]*) PORT=40000 ;;
esac

# Fail closed unless the proxy port is actually open.
port_open=0
if command -v python3 >/dev/null 2>&1; then
  if python3 - "$PORT" <<'PY'
import socket, sys
port = int(sys.argv[1])
sock = socket.socket()
sock.settimeout(1)
try:
    sock.connect(("127.0.0.1", port))
except Exception:
    sys.exit(1)
finally:
    sock.close()
PY
  then
    port_open=1
  fi
else
  if timeout 2 bash -c ": >/dev/tcp/127.0.0.1/$PORT" 2>/dev/null; then
    port_open=1
  fi
fi

if [ "$port_open" -ne 1 ]; then
  if [ "${OUC_ALLOW_DIRECT:-0}" = "1" ]; then
    exec "$REAL" "$@"
  fi
  echo "opencode-unlimited: WARP proxy on 127.0.0.1:$PORT is not reachable. Start it with: warp-cli --accept-tos connect (then opencode-unlimited-doctor)" >&2
  exit 1
fi

PROXY_URL="http://127.0.0.1:$PORT"
export HTTPS_PROXY="$PROXY_URL" https_proxy="$PROXY_URL" HTTP_PROXY="$PROXY_URL" http_proxy="$PROXY_URL" ALL_PROXY="$PROXY_URL" all_proxy="$PROXY_URL"

EXISTING_NO_PROXY="${NO_PROXY:-${no_proxy:-}}"
if [ -n "${EXISTING_NO_PROXY:-}" ]; then
  NO_PROXY_VALUE="${EXISTING_NO_PROXY},localhost,127.0.0.1,::1"
else
  NO_PROXY_VALUE="localhost,127.0.0.1,::1"
fi
export NO_PROXY="$NO_PROXY_VALUE" no_proxy="$NO_PROXY_VALUE"

exec "$REAL" "$@"
