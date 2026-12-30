#!/usr/bin/env bash
# install.sh — OpenCode Unlimited (proxy-mode WARP rotation) installer.
#
# Targets stock OpenCode v2.7.0 on Linux/WSL2. WARP must already be in
# WarpProxy mode on 127.0.0.1 (port discovered from `warp-cli --accept-tos
# settings`). No sudo, no iptables, no systemd system units, no TUN mode.
set -euo pipefail

OUC_HOME="${XDG_DATA_HOME:-$HOME/.local/share}/opencode-unlimited"
OUC_RAW_BASE="${OUC_RAW_BASE:-https://raw.githubusercontent.com/ElectronBreach/opencode-unlimited-usage/v2}"

say()  { printf '  %s\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$*"; }
die()  { bad "$*"; exit 1; }

# ---- refuse root -----------------------------------------------------------
if [ "$(id -u)" -eq 0 ]; then
  echo "refuse root: run install.sh as your normal user, not root" >&2
  exit 1
fi

# ---- platform + required tools ---------------------------------------------
case "$(uname -s)" in
  Linux) ;;
  *) die "linux required (this tool targets Linux/WSL2)" ;;
esac
for c in python3 curl bash; do
  command -v "$c" >/dev/null 2>&1 || die "$c required"
done

# ---- systemctl --user (warn, continue) ------------------------------------
HAVE_SYSTEMCTL=0
if command -v systemctl >/dev/null 2>&1; then
  if systemctl --user show-environment >/dev/null 2>&1; then
    HAVE_SYSTEMCTL=1
  else
    warn "systemctl --user unavailable — guard service will not auto-start; continuing"
  fi
else
  warn "systemctl not found — guard service cannot be installed; continuing"
fi

mkdir -p "$OUC_HOME/scripts" "$HOME/.local/bin"

# ---- resolve local script dir (local clone) -------------------------------
SCRIPT_DIR=""
if [ -n "${BASH_SOURCE[0]:-}" ]; then
  d="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)"
  if [ -n "$d" ] && [ -d "$d/scripts" ]; then
    SCRIPT_DIR="$d"
  fi
fi

FILES=(lib.sh zen-hop.sh zen-guard.sh zen-lane.sh doctor.sh db-clean.py)
COMMAND_FILES=(rotate-ip.md ip-status.md reset-limit.md)

copy_or_fetch() {
  local f="$1"
  if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/scripts/$f" ]; then
    cp "$SCRIPT_DIR/scripts/$f" "$OUC_HOME/scripts/$f"
  else
    curl -fsSL "$OUC_RAW_BASE/scripts/$f" -o "$OUC_HOME/scripts/$f" \
      || die "could not fetch $f"
  fi
  case "$f" in
    *.sh|*.py) chmod +x "$OUC_HOME/scripts/$f" ;;
  esac
}

copy_command_or_fetch() {
  local f="$1"
  mkdir -p "$OUC_HOME/commands"
  if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/commands/$f" ]; then
    cp "$SCRIPT_DIR/commands/$f" "$OUC_HOME/commands/$f"
  else
    curl -fsSL "$OUC_RAW_BASE/commands/$f" -o "$OUC_HOME/commands/$f" \
      || die "could not fetch commands/$f"
  fi
}

# ---- copy lib.sh first, then source it ------------------------------------
copy_or_fetch lib.sh
# shellcheck source=/dev/null
. "$OUC_HOME/scripts/lib.sh"

# defensive fallbacks if lib.sh lacks helpers (other worker may be in flight)
if ! type ouc_find_warp >/dev/null 2>&1; then
  ouc_find_warp() {
    if [ -n "${OUC_WARP_BIN:-}" ] && [ -x "${OUC_WARP_BIN}" ]; then
      printf '%s\n' "$OUC_WARP_BIN"; return 0
    fi
    if command -v warp-cli >/dev/null 2>&1; then
      command -v warp-cli; return 0
    fi
    for p in /usr/bin/warp-cli /usr/local/bin/warp-cli "$HOME/.local/bin/warp-cli"; do
      [ -x "$p" ] && { printf '%s\n' "$p"; return 0; }
    done
    return 1
  }
fi
if ! type ouc_warp_port >/dev/null 2>&1; then
  ouc_warp_port() {
    local w="${1:-}" out port
    [ -n "$w" ] || w="$(ouc_find_warp 2>/dev/null || true)"
    [ -n "${w:-}" ] || { printf '40000\n'; return 0; }
    out="$("$w" --accept-tos settings 2>/dev/null || "$w" settings 2>/dev/null || true)"
    port="$(printf '%s\n' "$out" | grep -iE 'proxy.*port|port.*proxy' | grep -oE '[0-9]{2,5}' | head -n 1 || true)"
    [ -n "${port:-}" ] || port=40000
    printf '%s\n' "$port"
  }
fi

for f in "${FILES[@]}"; do
  [ "$f" = "lib.sh" ] && continue
  copy_or_fetch "$f"
done
for f in "${COMMAND_FILES[@]}"; do
  copy_command_or_fetch "$f"
done

# ---- find warp-cli; abort with exact instructions if missing --------------
WARP_BIN=""
if ! WARP_BIN="$(ouc_find_warp 2>/dev/null)"; then
  WARP_BIN=""
fi
if [ -z "${WARP_BIN:-}" ] || [ ! -x "$WARP_BIN" ]; then
  die "warp-cli not found. Install Cloudflare WARP first:
  https://pkg.cloudflareclient.com/
  Then re-run this installer."
fi

# ---- check WarpProxy mode; do not change WARP mode ------------------------
SETTINGS_OUT="$("$WARP_BIN" --accept-tos settings 2>/dev/null || true)"
if ! printf '%s\n' "$SETTINGS_OUT" | grep -qi 'WarpProxy'; then
  echo "WARP is not in proxy mode. Run these, then re-run installer:" >&2
  echo "  warp-cli --accept-tos mode proxy" >&2
  echo "  warp-cli --accept-tos proxy port 40000" >&2
  echo "  warp-cli --accept-tos connect" >&2
  exit 1
fi

# ---- warn if not connected; continue --------------------------------------
STATUS_OUT="$("$WARP_BIN" --accept-tos status 2>/dev/null || true)"
if ! printf '%s\n' "$STATUS_OUT" | grep -qi 'Connected'; then
  warn "WARP status is not Connected. Installation continues; connect before use:"
  echo "  warp-cli --accept-tos connect"
fi

PORT="$(ouc_warp_port "$WARP_BIN" 2>/dev/null || true)"
[ -n "${PORT:-}" ] || PORT=40000
case "$PORT" in ''|*[!0-9]*) PORT=40000 ;; esac

# ---- detect real opencode binary -----------------------------------------
REAL=""
if [ -n "${OUC_REAL_BIN:-}" ] && [ -x "${OUC_REAL_BIN}" ]; then
  REAL="$OUC_REAL_BIN"
elif [ -x "$HOME/.opencode/bin/opencode" ]; then
  REAL="$HOME/.opencode/bin/opencode"
else
  if command -v opencode >/dev/null 2>&1; then
    CAND="$(command -v opencode)"
    if command -v readlink >/dev/null 2>&1; then
      RESOLVED="$(readlink -f "$CAND" 2>/dev/null || printf '%s' "$CAND")"
    else
      RESOLVED="$CAND"
    fi
    SHIM_PATH="$HOME/.local/bin/opencode"
    if [ "$RESOLVED" != "$SHIM_PATH" ] && ! printf '%s' "$RESOLVED" | grep -q 'zen-lane'; then
      REAL="$RESOLVED"
    fi
  fi
fi

if [ -z "${REAL:-}" ] || [ ! -x "$REAL" ]; then
  die "real opencode binary not found. Install OpenCode first (https://opencode.ai/install) or set OUC_REAL_BIN."
fi
REAL="$(readlink -f "$REAL" 2>/dev/null || printf '%s' "$REAL")"
printf '%s\n' "$REAL" > "$OUC_HOME/real-opencode.path"

# ---- backup existing ~/.local/bin/opencode --------------------------------
SHIM="$HOME/.local/bin/opencode"
if [ -e "$SHIM" ] || [ -L "$SHIM" ]; then
  if [ -L "$SHIM" ]; then
    target="$(readlink "$SHIM" 2>/dev/null || true)"
    printf 'symlink:%s\n' "$target" > "$OUC_HOME/original-opencode.path"
  elif [ -f "$SHIM" ]; then
    if ! grep -q 'zen-lane' "$SHIM" 2>/dev/null; then
      cp "$SHIM" "$OUC_HOME/original-opencode.bin"
      printf 'file:original-opencode.bin\n' > "$OUC_HOME/original-opencode.path"
    fi
  fi
fi

# ---- write shim atomically -------------------------------------------------
TMP_SHIM="$(mktemp "$HOME/.local/bin/.opencode.XXXXXX")"
cat > "$TMP_SHIM" <<EOF
#!/usr/bin/env bash
exec "$OUC_HOME/scripts/zen-lane.sh" "\$@"
EOF
chmod 755 "$TMP_SHIM"
mv -f "$TMP_SHIM" "$SHIM"

# ---- symlinks for hop + doctor -------------------------------------------
ln -sfn "$OUC_HOME/scripts/zen-hop.sh" "$HOME/.local/bin/opencode-unlimited-hop"
ln -sfn "$OUC_HOME/scripts/doctor.sh"  "$HOME/.local/bin/opencode-unlimited-doctor"

# ---- install OpenCode slash commands --------------------------------------
CMD_DIR="$HOME/.config/opencode/command"
mkdir -p "$CMD_DIR"
for f in "${COMMAND_FILES[@]}"; do
  if [ -f "$OUC_HOME/commands/$f" ]; then
    tmp_cmd="$(mktemp "$CMD_DIR/.opencode-unlimited.XXXXXX")"
    sed "s|@@OUC_HOME@@|$OUC_HOME|g" "$OUC_HOME/commands/$f" > "$tmp_cmd"
    chmod 644 "$tmp_cmd"
    mv -f "$tmp_cmd" "$CMD_DIR/$f"
    ok "command installed: /${f%.md}"
  else
    warn "command template missing: $f"
  fi
done

# ---- configure opencode service env via real binary -----------------------
set_env() {
  local key="$1" val="$2"
  if timeout 15 "$REAL" service set env "$key" "$val" >/dev/null 2>&1; then
    ok "set $key"
  else
    warn "failed to set $key (continuing)"
  fi
}
set_env HTTPS_PROXY "http://127.0.0.1:$PORT"
set_env https_proxy "http://127.0.0.1:$PORT"
set_env HTTP_PROXY "http://127.0.0.1:$PORT"
set_env http_proxy "http://127.0.0.1:$PORT"
set_env ALL_PROXY "http://127.0.0.1:$PORT"
set_env all_proxy "http://127.0.0.1:$PORT"
set_env NO_PROXY "localhost,127.0.0.1,::1"
set_env no_proxy "localhost,127.0.0.1,::1"

STATUS="$(timeout 15 "$REAL" service status 2>/dev/null || true)"
if printf '%s\n' "$STATUS" | grep -qiE 'running|active'; then
  timeout 20 "$REAL" service restart >/dev/null 2>&1 \
    || warn "service restart failed (best effort)"
fi

# ---- user systemd unit for guard -----------------------------------------
UNIT_DIR="$HOME/.config/systemd/user"
UNIT_FILE="$UNIT_DIR/opencode-unlimited-guard.service"
mkdir -p "$UNIT_DIR"
cat > "$UNIT_FILE" <<EOF
[Unit]
Description=OpenCode Unlimited guard (proxy-mode WARP rotation)
After=network-online.target

[Service]
Type=simple
Environment=OUC_HOME=$OUC_HOME
Environment=OUC_WARP_PORT=$PORT
ExecStart=/bin/bash $OUC_HOME/scripts/zen-guard.sh
Restart=always
RestartSec=15

[Install]
WantedBy=default.target
EOF

if [ "$HAVE_SYSTEMCTL" -eq 1 ]; then
  systemctl --user daemon-reload >/dev/null 2>&1 || warn "daemon-reload failed"
  if systemctl --user enable --now opencode-unlimited-guard.service >/dev/null 2>&1; then
    ok "guard service enabled"
  else
    warn "could not enable/start guard service"
  fi
  if command -v loginctl >/dev/null 2>&1; then
    loginctl enable-linger "$USER" >/dev/null 2>&1 || true
  fi
else
  warn "systemctl --user unavailable; guard unit written but not started"
fi

# ---- final checks ---------------------------------------------------------
if timeout 15 "$SHIM" --version >/dev/null 2>&1; then
  ok "opencode shim responds"
else
  warn "opencode --version did not succeed (may need first-run setup)"
fi
if [ -x "$HOME/.local/bin/opencode-unlimited-doctor" ]; then
  "$HOME/.local/bin/opencode-unlimited-doctor" >/dev/null 2>&1 || true
fi

echo ""
ok "installed to $OUC_HOME"
say "next: opencode   (restart opencode to load the new slash commands)"
say "slash: /rotate-ip · /reset-limit · /ip-status"
say "hop:  opencode-unlimited-hop"
say "doc:  opencode-unlimited-doctor"
say "uninstall: run uninstall.sh from the repo (or fetch from v2 branch)"
