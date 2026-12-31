import datetime as dt
import unittest

from sync import open_db, parse, sync_once

NOW = dt.datetime(2026, 12, 30, 12, tzinfo=dt.timezone.utc)


def message(id, ago, text="hi"):
    return {"id": id, "conversation": "Ana", "sender": "Ana", "date": (NOW - dt.timedelta(minutes=ago)).strftime("%Y-%m-%dT%H:%M:%SZ"), "text": text, "type": "text"}


def phone(messages):
    """Answers like the phone: the newest 100 in the range."""
    def read(since, before):
        hit = sorted((m for m in messages if since <= parse(m["date"]) <= before), key=lambda m: m["date"], reverse=True)[:100]
        return {"messages": hit, "more": len(hit) == 100}
    return read


def count(db):
    return db.execute("SELECT count(*) FROM messages").fetchone()[0]


class SyncTests(unittest.TestCase):
    def test_first_run_copies_everything_in_range_however_tightly_packed(self):
        everything = [message(f"g{i}", 20 * 1440 + i / 150 if i < 150 else i * 47) for i in range(730)]
        in_range = sum(parse(m["date"]) >= NOW - dt.timedelta(days=30) for m in everything)
        db = open_db(":memory:")
        self.assertEqual(sync_once(db, phone(everything), 30, NOW), in_range)
        self.assertEqual(count(db), in_range)

    def test_later_runs_copy_only_what_is_new(self):
        everything = [message("1", 300), message("2", 1)]
        db, asked = open_db(":memory:"), []
        sync_once(db, phone(everything), 30, NOW)
        everything[1]["text"] = "edited"
        everything += [message("late", 30), message("3", -1)]
        self.assertEqual(sync_once(db, lambda s, b: asked.append(s) or phone(everything)(s, b), 30, NOW + dt.timedelta(minutes=2)), 2)
        self.assertEqual(asked[0], NOW - dt.timedelta(hours=1))
        self.assertEqual(count(db), 4)
        self.assertEqual(db.execute("SELECT text FROM messages WHERE id = '2'").fetchone()[0], "edited")

    def test_a_failed_run_is_done_again_in_full(self):
        everything, calls = [message(f"g{i}", i * 60) for i in range(250)], []

        def flaky(since, before):
            calls.append(1)
            if len(calls) == 2:
                raise OSError("offline")
            return phone(everything)(since, before)
        db = open_db(":memory:")
        with self.assertRaises(OSError):
            sync_once(db, flaky, 30, NOW)
        self.assertEqual(count(db), 100)
        sync_once(db, phone(everything), 30, NOW)
        self.assertEqual(count(db), 250)


if __name__ == "__main__":
    unittest.main()
