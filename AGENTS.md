# Repository notes

Project: opencode-unlimited-usage (v2, proxy mode).

Layout:
- install.sh / uninstall.sh — user-level installer and remover.
- README.md — project documentation.
- commands/ — OpenCode slash command templates (`rotate-ip`, `reset-limit`,
  `ip-status`), installed into `~/.config/opencode/command/`.
- scripts/ — runtime scripts installed under `${XDG_DATA_HOME:-$HOME/.local/share}/opencode-unlimited/scripts`
  (lib.sh, zen-lane.sh, zen-guard.sh, zen-hop.sh, doctor.sh, db-clean.py).
- AGENTS.md — this file (neutral repo notes only).

Development rules:
- Keep install/uninstall idempotent and root-free.
- Validate shell scripts with `bash -n` and Python with `py_compile`.
- No sudo, iptables, systemd system units, or TUN-mode logic in v2.
- Never delete OpenCode sessions or chat history; limit-row cleanup only.
