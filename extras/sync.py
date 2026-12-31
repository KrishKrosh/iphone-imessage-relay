#!/usr/bin/env python3
"""Keeps a copy of your messages in a SQLite file, using nothing but the API.

    python3 sync.py [--file messages.sqlite] [--days 30] [--every 120]

Set RELAY and RELAY_KEY first. The app shows both.
"""
import argparse
import datetime as dt
import json
import os
import sqlite3
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

OVERLAP = dt.timedelta(hours=1)  # read this much again, for texts that reached the phone late
SECOND = dt.timedelta(seconds=1)


def open_db(path):
    db = sqlite3.connect(path)
    db.executescript("""
        CREATE TABLE IF NOT EXISTS messages (id TEXT PRIMARY KEY, conversation TEXT, sender TEXT, date TEXT, text TEXT, type TEXT);
        CREATE INDEX IF NOT EXISTS messages_date ON messages (date);
        CREATE TABLE IF NOT EXISTS progress (one INTEGER PRIMARY KEY CHECK (one = 1), synced_to TEXT NOT NULL);""")
    return db


def parse(date):
    return dt.datetime.fromisoformat(date.replace("Z", "+00:00"))


def sync_once(db, read, days, now):
    """Copies everything new, going back `days` the first time. Progress is saved only once all of it is in, so a failed run is simply done again."""
    last = db.execute("SELECT synced_to FROM progress").fetchone()
    since = parse(last[0]) - OVERLAP if last else now - dt.timedelta(days=days)
    before, added = now + dt.timedelta(minutes=1), 0
    while before > since:
        page = read(since, before)
        for m in page["messages"]:
            row = [m[k] for k in ("id", "conversation", "sender", "date", "text", "type")]
            added += not db.execute("SELECT 1 FROM messages WHERE id = ?", row[:1]).fetchone()
            db.execute("INSERT OR REPLACE INTO messages VALUES (?, ?, ?, ?, ?, ?)", row)
        db.commit()
        if not page["more"] or not page["messages"]:
            break
        # Start the next page a second late, so messages sharing the oldest one's second are not skipped. Always move back.
        before = min(min(parse(m["date"]) for m in page["messages"]) + SECOND, before - SECOND)
    db.execute("INSERT OR REPLACE INTO progress VALUES (1, ?)", [now.isoformat()])
    db.commit()
    return added


def api(base, key):
    def read(since, before):
        times = urllib.parse.urlencode({"since": since.isoformat(timespec="seconds"), "before": before.isoformat(timespec="seconds")})
        request = urllib.request.Request(f"{base}/messages?{times}", headers={"Authorization": f"Bearer {key}"})
        try:
            with urllib.request.urlopen(request, timeout=300) as answer:
                return json.load(answer)
        except urllib.error.HTTPError as e:
            raise OSError(json.load(e)["error"]) from None
    return read


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--file", default="messages.sqlite")
    p.add_argument("--days", type=float, default=30)
    p.add_argument("--every", type=float, default=120, help="seconds between checks")
    a = p.parse_args()
    base, key = os.environ.get("RELAY"), os.environ.get("RELAY_KEY")
    if not base or not key:
        sys.exit("Set RELAY and RELAY_KEY first. The app shows both.")
    db = open_db(a.file)
    os.chmod(a.file, 0o600)
    print(f"Copying messages to {a.file} every {a.every:g} seconds. Press Control-C to stop.", flush=True)
    while True:
        try:
            added = sync_once(db, api(base, key), a.days, dt.datetime.now(dt.timezone.utc))
            if added:
                print(time.strftime("%H:%M:%S"), f" {added} new", flush=True)
        except OSError as e:
            print(time.strftime("%H:%M:%S"), f" {e}", file=sys.stderr, flush=True)
        time.sleep(a.every)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
