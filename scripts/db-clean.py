#!/usr/bin/env python3
"""Clean OpenCode limit-error residue from its SQLite database.

Stdlib only. Never deletes session_v2 rows or normal chat messages.
"""
import argparse
import json
import os
import sqlite3
import sys
import time

PATTERNS = (
    "%provider.free-limit%",
    "%FreeUsageLimitError%",
    "%go-upsell%",
    "%provider.go-active%",
    "%FreeLimitGoActiveError%",
    "%Free usage limit%",
)
KV_KEYS = ("free-limit", "go-upsell", "free_usage_limit", "usage_limit", "quota_exceeded")


def parse_args():
    p = argparse.ArgumentParser(
        prog="db-clean.py",
        description="Remove OpenCode free-limit/upsell residue from a database.",
    )
    p.add_argument("target", nargs="?", help="path to opencode.db")
    p.add_argument("--db", dest="db", help="path to opencode.db (overrides target)")
    p.add_argument("--since-hours", type=int, default=48, metavar="N")
    p.add_argument("--all", action="store_true", help="ignore the time cutoff")
    p.add_argument("--dry-run", action="store_true")
    p.add_argument("--json", action="store_true")
    return p.parse_args()


def emit_error(args, db, message):
    if args.json:
        print(json.dumps({"ok": False, "db": db, "error": message}))
    else:
        print(f"error: {message}", file=sys.stderr)
    sys.exit(1)


def table_exists(conn, name):
    row = conn.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (name,)
    ).fetchone()
    return row is not None


def column_exists(conn, table, column):
    if not table_exists(conn, table):
        return False
    rows = conn.execute(f"PRAGMA table_info({table})").fetchall()
    return any(r[1] == column for r in rows)


def cutoff_for(args):
    return int(time.time() * 1000) - args.since_hours * 3600 * 1000


def has_time_index(conn):
    row = conn.execute(
        "SELECT 1 FROM sqlite_master WHERE type='index' "
        "AND name='session_message_time_created_idx'"
    ).fetchone()
    return row is not None


def like_or_clause(column="data"):
    return "(" + " OR ".join(f"{column} LIKE ?" for _ in PATTERNS) + ")"


def idle_query_sql(args, has_cutoff_col, use_index=False):
    if (not args.all) and has_cutoff_col:
        index_clause = "INDEXED BY session_message_time_created_idx " if use_index else ""
        return (
            "SELECT id, session_id, data FROM session_message "
            + index_clause
            + "WHERE time_created >= ? AND type='idle' AND "
            + like_or_clause()
            + " ORDER BY id"
        )
    return (
        "SELECT id, session_id, data FROM session_message "
        "WHERE type='idle' AND "
        + like_or_clause()
        + " ORDER BY id"
    )


def error_query_sql(args, has_cutoff_col, use_index=False):
    if (not args.all) and has_cutoff_col:
        index_clause = "INDEXED BY session_message_time_created_idx " if use_index else ""
        return (
            "SELECT id, session_id FROM session_message "
            + index_clause
            + "WHERE time_created >= ? AND json_valid(data) "
            "AND json_extract(data, '$.finish')='error' AND "
            + like_or_clause()
            + " ORDER BY id"
        )
    return (
        "SELECT id, session_id FROM session_message "
        "WHERE json_valid(data) AND json_extract(data, '$.finish')='error' AND "
        + like_or_clause()
        + " ORDER BY id"
    )


def event_like_clause():
    return "(" + " OR ".join(f"data LIKE ?" for _ in PATTERNS) + ")"


def collect_sessions(rows, idx=1):
    seen = set()
    out = []
    for row in rows:
        sid = row[idx]
        if sid is not None and sid not in seen:
            seen.add(sid)
            out.append(sid)
    return out


def merge_sessions(*lists):
    seen = set()
    out = []
    for lst in lists:
        for sid in lst:
            if sid not in seen:
                seen.add(sid)
                out.append(sid)
    return out


def count_rows(conn, table):
    if not table_exists(conn, table):
        return 0
    return conn.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]


def main():
    args = parse_args()
    db = args.db if args.db is not None else args.target
    if db is None:
        db = os.path.expanduser("~/.local/share/opencode/opencode.db")
    db = os.path.expanduser(db)

    if not os.path.exists(db):
        emit_error(args, db, f"database not found: {db}")

    try:
        conn = sqlite3.connect(db, timeout=5)
    except sqlite3.Error as e:
        emit_error(args, db, str(e))
    conn.execute("PRAGMA busy_timeout=5000")
    conn.row_factory = None
    conn.isolation_level = None

    has_cutoff_col = column_exists(conn, "session_message", "time_created")

    try:
        # Counts for dry-run / reporting.
        use_cutoff = (not args.all) and has_cutoff_col
        use_index = use_cutoff and has_time_index(conn)
        if use_cutoff:
            c = cutoff_for(args)
            idle_params = [c, *PATTERNS]
            error_params = [c, *PATTERNS]
        else:
            idle_params = list(PATTERNS)
            error_params = list(PATTERNS)

        idle_rows = conn.execute(
            idle_query_sql(args, has_cutoff_col, use_index), idle_params
        ).fetchall() if table_exists(conn, "session_message") else []

        error_rows = conn.execute(
            error_query_sql(args, has_cutoff_col, use_index), error_params
        ).fetchall() if table_exists(conn, "session_message") else []

        events_count_sql = (
            "SELECT COUNT(*) FROM event WHERE type LIKE '%limit%' "
            "OR type LIKE '%upsell%' OR " + event_like_clause()
        )
        kv_count_sql = (
            "SELECT COUNT(*) FROM kv WHERE key IN (?,?,?,?,?) "
            "OR key LIKE '%limit%' OR key LIKE '%upsell%'"
        )

        events_count = (
            conn.execute(events_count_sql, list(PATTERNS)).fetchone()[0]
            if table_exists(conn, "event") else 0
        )
        kv_count = (
            conn.execute(kv_count_sql, KV_KEYS).fetchone()[0]
            if table_exists(conn, "kv") else 0
        )

        idle_session_ids = collect_sessions(idle_rows, 1)
        error_session_ids = collect_sessions(error_rows, 1)
        affected_sessions = merge_sessions(idle_session_ids, error_session_ids)

        before_count = count_rows(conn, "session_v2")

        if args.dry_run:
            summary = {
                "ok": True,
                "db": db,
                "dry_run": True,
                "since_hours": args.since_hours,
                "idle_fixed": len(idle_rows),
                "errors_deleted": len(error_rows),
                "events_deleted": events_count,
                "kv_deleted": kv_count,
                "sessions_updated": 0,
                "sessions": affected_sessions,
                "session_count_before": before_count,
                "session_count_after": before_count,
            }
            _finish(args, summary)
            conn.close()
            return

        # Real run.
        conn.execute("BEGIN IMMEDIATE")
        try:
            idle_fixed = 0
            for row in idle_rows:
                rid, sid, data = row[0], row[1], row[2]
                idle_fixed += 1
                if sid is not None and sid not in affected_sessions:
                    affected_sessions.append(sid)
                parsed_ok = False
                try:
                    obj = json.loads(data) if data is not None else None
                    if isinstance(obj, dict):
                        obj["outcome"] = "succeeded"
                        if "error" in obj:
                            del obj["error"]
                        new_data = json.dumps(obj, ensure_ascii=False)
                        conn.execute(
                            "UPDATE session_message SET data=? WHERE id=?", (new_data, rid)
                        )
                        parsed_ok = True
                except (json.JSONDecodeError, TypeError, ValueError):
                    parsed_ok = False
                # Count as seen regardless.
                if not parsed_ok:
                    pass

            # Re-collect affected sessions after idle (already collected).
            # Error rows.
            errors_deleted = 0
            for row in error_rows:
                rid, sid = row[0], row[1]
                conn.execute("DELETE FROM session_message WHERE id=?", (rid,))
                errors_deleted += 1
                if sid is not None and sid not in affected_sessions:
                    affected_sessions.append(sid)

            # Re-evaluate unique session list preserving first-seen order.
            # affected_sessions may have duplicates from above; dedup.
            deduped = []
            seen = set()
            for sid in affected_sessions:
                if sid not in seen:
                    seen.add(sid)
                    deduped.append(sid)
            affected_sessions = deduped

            # Update session_v2.
            sessions_updated = 0
            if table_exists(conn, "session_v2") and column_exists(
                conn, "session_v2", "idle_outcome"
            ) and affected_sessions:
                placeholders = ",".join("?" for _ in affected_sessions)
                cur = conn.execute(
                    f"UPDATE session_v2 SET idle_outcome='succeeded' "
                    f"WHERE id IN ({placeholders})",
                    affected_sessions,
                )
                sessions_updated = cur.rowcount if cur.rowcount is not None else 0

            # Events.
            if table_exists(conn, "event"):
                conn.execute(
                    "DELETE FROM event WHERE type LIKE '%limit%' "
                    "OR type LIKE '%upsell%' OR " + event_like_clause(),
                    list(PATTERNS),
                )
            # KV.
            if table_exists(conn, "kv"):
                conn.execute(
                    "DELETE FROM kv WHERE key IN (?,?,?,?,?) "
                    "OR key LIKE '%limit%' OR key LIKE '%upsell%'",
                    KV_KEYS,
                )
            events_deleted = events_count
            kv_deleted = kv_count

            after_count = count_rows(conn, "session_v2")
            if before_count != after_count:
                conn.rollback()
                emit_error(args, db, "session_v2 row count changed; rolled back")
            conn.commit()
        except Exception as e:
            try:
                conn.rollback()
            except sqlite3.Error:
                pass
            emit_error(args, db, str(e))

        summary = {
            "ok": True,
            "db": db,
            "dry_run": False,
            "since_hours": args.since_hours,
            "idle_fixed": len(idle_rows),
            "errors_deleted": errors_deleted,
            "events_deleted": events_count,
            "kv_deleted": kv_count,
            "sessions_updated": sessions_updated,
            "sessions": affected_sessions,
            "session_count_before": before_count,
            "session_count_after": after_count,
        }
        _finish(args, summary)
    finally:
        try:
            conn.close()
        except Exception:
            pass


def _finish(args, summary):
    if args.json:
        print(json.dumps(summary))
    else:
        print(f"db: {summary['db']}")
        print(f"dry_run: {summary['dry_run']}")
        print(f"since_hours: {summary['since_hours']}")
        print(f"idle_fixed: {summary['idle_fixed']}")
        print(f"errors_deleted: {summary['errors_deleted']}")
        print(f"events_deleted: {summary['events_deleted']}")
        print(f"kv_deleted: {summary['kv_deleted']}")
        print(f"sessions_updated: {summary['sessions_updated']}")
        print(f"sessions: {', '.join(summary['sessions']) if summary['sessions'] else '-'}")
        print(f"session_count_before: {summary['session_count_before']}")
        print(f"session_count_after: {summary['session_count_after']}")


if __name__ == "__main__":
    main()
