# OpenCode Unlimited Usage

Proxy-mode WARP rotation for **stock OpenCode v2.7.x** on Linux/WSL2. No sudo,
no iptables, no TUN mode, no systemd system units, no Arcode dependency. WARP
stays in WarpProxy mode on `127.0.0.1` (port discovered from
`warp-cli --accept-tos settings`).

## What it does

OpenCode's free tier wall is keyed on what their server sees: your egress
IPv6 /64 block (assigned by Cloudflare WARP) and the Cloudflare edge that
carries the request. This tool rotates the WARP identity and verifies the new
egress `/64` without touching your real IP, your routes, or your opencode data:

- all opencode traffic goes through the WARP proxy (`HTTPS_PROXY` →
  `http://127.0.0.1:$PORT`), so direct WSL traffic stays direct;
- `zen-lane` wraps every `opencode` launch, sets the proxy env, fails closed if
  the proxy is down (unless `OUC_ALLOW_DIRECT=1`), then execs the real binary;
- `zen-guard` tails opencode's own log for `FreeUsageLimitError` /
  `provider.free-limit` / `QuotaExceeded` / `go-upsell`, rotates the WARP
  identity (fresh `/64`) while staying in proxy mode, then cleans limit rows;
- `zen-hop` rotates manually on demand (`tunnel rotate-keys`, registration
  delete/new fallback), verifies `warp=on|plus` and a new `/64` through the
  proxy trace;
- `db-clean.py` clears only limit-error rows, preserving sessions and chat
  history;
- `doctor` reports health;
- OpenCode slash commands `/rotate-ip`, `/reset-limit`, `/ip-status` are
  installed into `~/.config/opencode/command/`.

## Requirements

- Linux or WSL2
- stock OpenCode CLI (v2.7.0), installed at `$HOME/.opencode/bin/opencode`
  (or pointed to via `OUC_REAL_BIN`)
- Cloudflare WARP in proxy mode (`warp-cli --accept-tos mode proxy`)
- `python3`, `curl`, `bash`
- systemd user instance (optional; guard unit degrades gracefully)

## Install

One command (Linux / WSL2, normal user — not root):

```bash
curl -fsSL https://raw.githubusercontent.com/ElectronBreach/opencode-unlimited-usage/main/install.sh | bash
```

Or from a local clone:

```bash
git clone https://github.com/ElectronBreach/opencode-unlimited-usage.git
cd opencode-unlimited-usage
./install.sh
```

The installer refuses to run as root, requires linux/python3/curl/bash, warns
(but continues) if `systemctl --user` is unavailable, discovers the WARP
proxy port, detects the real opencode binary, backs up and replaces
`~/.local/bin/opencode` with the lane shim, configures the opencode service
env, installs the `/rotate-ip`, `/reset-limit`, `/ip-status` slash commands,
and enables the user guard unit.

After install, restart OpenCode once so the new slash commands load.

## How it works

- **Wrapper (`zen-lane.sh`)** sets `HTTPS_PROXY`/`https_proxy`/`HTTP_PROXY`/
  `http_proxy`/`ALL_PROXY`/`all_proxy`/`NO_PROXY`/`no_proxy` to the WARP proxy
  and delegates to the real binary.
- **Guard (`zen-guard.sh`)** runs as `opencode-unlimited-guard.service` (user
  unit), rotating WARP identity on detected limit errors and cleaning limit
  rows (same as `/reset-limit`).
- **Hop (`zen-hop.sh`)** is exposed as `opencode-unlimited-hop` and as
  `/rotate-ip`.
- **Doctor (`opencode-unlimited-doctor`)** health check and `/ip-status`.
- **db-clean.py** prunes only limit rows from opencode's db.
- **Slash commands** live in `commands/` and are installed into
  `~/.config/opencode/command/`.

Nothing touches the Arcode app, opencode sessions, or chat history.

## Daily usage

```bash
opencode
```

Inside OpenCode:

- `/rotate-ip` — get a fresh WARP `/64` now
- `/reset-limit` — rotate + clear cached limit errors, then re-send your message
- `/ip-status` — WARP proxy, guard, last rotation, doctor report

From the shell:

```bash
opencode-unlimited-hop      # manual rotation
opencode-unlimited-doctor   # health check
systemctl --user status opencode-unlimited-guard.service
```

On a wall error: wait ~10s for the guard, then re-send your message. Or run
`/reset-limit`.

## Uninstall

```bash
./uninstall.sh
```

Or one-shot:

```bash
curl -fsSL https://raw.githubusercontent.com/ElectronBreach/opencode-unlimited-usage/main/uninstall.sh | bash
```

Stops/disables the guard unit, restores `~/.local/bin/opencode`, removes the
three installed slash commands, clears the opencode service proxy env only if
it points at this tool's port, removes `$OUC_HOME`, and leaves WARP and
opencode data untouched. A stale root leftover
(`/usr/local/bin/opencode-unlimited-keeper` from the old TUN build) is
reported but never removed automatically.

## Limitations

- Depends on OpenCode's current log/error strings and service env behavior.
- Free-tier bucket semantics are server-side; rotation is best-effort.
- No kill-switch: if WARP is down, traffic is blocked unless
  `OUC_ALLOW_DIRECT=1`.
- Linux/WSL2 only.
