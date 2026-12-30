#!/usr/bin/env bash
# uninstall.sh — remove OpenCode Unlimited (proxy-mode) user install.
# No sudo. Leaves WARP (proxy mode) and opencode data/sessions untouched.
set -u

OUC_HOME="${XDG_DATA_HOME:-$HOME/.local/share}/opencode-unlimited"
SHIM="$HOME/.local/bin/opencode"

say()  { printf '  %s\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }

echo ""
echo "  removing OpenCode Unlimited (proxy-mode)…"
echo ""

# ---- stop/disable guard user unit -----------------------------------------
UNIT_FILE="$HOME/.config/systemd/user/opencode-unlimited-guard.service"
PORT=""
if [ -f "$UNIT_FILE" ]; then
  PORT="$(grep -oE 'OUC_WARP_PORT=[0-9]+' "$UNIT_FILE" 2>/dev/null | head -n 1 | cut -d= -f2 || true)"
fi
if command -v systemctl >/dev/null 2>&1; then
  systemctl --user disable --now opencode-unlimited-guard.service >/dev/null 2>&1 || true
fi
rm -f "$UNIT_FILE"
if command -v systemctl >/dev/null 2>&1; then
  systemctl --user daemon-reload >/dev/null 2>&1 || true
fi
[ -n "${PORT:-}" ] || PORT=40000
case "$PORT" in ''|*[!0-9]*) PORT=40000 ;; esac

# ---- resolve real opencode binary -----------------------------------------
REAL=""
if [ -f "$OUC_HOME/real-opencode.path" ]; then
  candidate="$(head -n 1 "$OUC_HOME/real-opencode.path" 2>/dev/null || true)"
  [ -n "${candidate:-}" ] && [ -x "$candidate" ] && REAL="$candidate"
fi
if [ -z "${REAL:-}" ] && [ -x "$HOME/.opencode/bin/opencode" ]; then
  REAL="$HOME/.opencode/bin/opencode"
fi
if [ -z "${REAL:-}" ] && command -v opencode >/dev/null 2>&1; then
  cand="$(command -v opencode)"
  res="$(readlink -f "$cand" 2>/dev/null || printf '%s' "$cand")"
  if ! printf '%s' "$res" | grep -q 'zen-lane'; then
    REAL="$res"
  fi
fi

# ---- restore shim only if it currently references zen-lane ----------------
if [ -f "$SHIM" ] && grep -q 'zen-lane' "$SHIM" 2>/dev/null; then
  restored=0
  if [ -f "$OUC_HOME/original-opencode.path" ]; then
    rec="$(head -n 1 "$OUC_HOME/original-opencode.path" 2>/dev/null || true)"
    case "$rec" in
      symlink:*)
        target="${rec#symlink:}"
        if [ -n "$target" ]; then
          ln -sfn "$target" "$SHIM" && restored=1
        fi
        ;;
      file:original-opencode.bin)
        if [ -f "$OUC_HOME/original-opencode.bin" ]; then
          cp "$OUC_HOME/original-opencode.bin" "$SHIM" && chmod +x "$SHIM" && restored=1
        fi
        ;;
    esac
  fi
  if [ "$restored" -eq 0 ]; then
    if [ -x "$HOME/.opencode/bin/opencode" ]; then
      ln -sfn "$HOME/.opencode/bin/opencode" "$SHIM" && restored=1
    fi
  fi
  [ "$restored" -eq 1 ] && ok "opencode entry restored" || warn "could not restore opencode entry"
fi

# ---- remove our OpenCode slash commands ------------------------------------
CMD_DIR="$HOME/.config/opencode/command"
for name in rotate-ip ip-status reset-limit; do
  f="$CMD_DIR/$name.md"
  if [ -f "$f" ] && grep -q "$OUC_HOME" "$f" 2>/dev/null; then
    rm -f "$f" && ok "command removed: /$name"
  fi
done

# ---- remove hop/doctor symlinks if they point into OUC_HOME ---------------
for link in "$HOME/.local/bin/opencode-unlimited-hop" "$HOME/.local/bin/opencode-unlimited-doctor"; do
  if [ -L "$link" ]; then
    tgt="$(readlink "$link" 2>/dev/null || true)"
    case "$tgt" in
      "$OUC_HOME"*) rm -f "$link" ;;
    esac
  fi
done

# ---- best-effort unset opencode service env if proxy matches --------------
if [ -n "${REAL:-}" ] && [ -x "$REAL" ]; then
  envout="$(timeout 15 "$REAL" service get env 2>/dev/null || true)"
  if printf '%s\n' "$envout" | grep -q "127.0.0.1:$PORT"; then
    for key in HTTPS_PROXY https_proxy HTTP_PROXY http_proxy ALL_PROXY all_proxy NO_PROXY no_proxy; do
      timeout 15 "$REAL" service unset env "$key" >/dev/null 2>&1 || true
    done
    ok "opencode service proxy env cleared"
  else
    warn "opencode service env does not point at 127.0.0.1:$PORT; left untouched"
  fi
fi

# ---- remove install dir ---------------------------------------------------
rm -rf "$OUC_HOME" && ok "removed $OUC_HOME"

# ---- stale root leftover note ---------------------------------------------
if [ -e /usr/local/bin/opencode-unlimited-keeper ]; then
  echo "note: stale root leftover /usr/local/bin/opencode-unlimited-keeper exists;"
  echo "      remove with: sudo rm -f /usr/local/bin/opencode-unlimited-keeper"
fi

echo ""
ok "done. WARP (proxy mode) and opencode data/sessions untouched."
echo ""
