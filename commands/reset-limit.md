---
description: Rotate WARP identity and clear cached OpenCode limit errors (keeps chat history)
---
!`@@OUC_HOME@@/scripts/zen-hop.sh --json && @@OUC_HOME@@/scripts/db-clean.py --since-hours 48 --json`

The two JSON objects above are the rotation result and the database cleanup result. Reply in two lines only: old IP -> new IP and how many limit rows were cleaned. Do not call any tools and do not change files.
