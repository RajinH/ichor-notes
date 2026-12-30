"""Made-up notes for the demo: two people shipping Lantern, an offline maps app for hikers."""
from datetime import date, datetime, timedelta
import os
from pathlib import Path
import sqlite3

TODAY = date.today()


def day(offset: int) -> str:
    return (TODAY + timedelta(offset)).isoformat()


# Name, days since it was edited, text. Ichor imports a folder of Markdown files the first time it opens.
NOTES = [
    (day(0), 0, f"""# Ship Lantern 2.0
> Offline maps for hikers. Thursday, 10:00, no heroics.
- [x] Fix tile cache on low storage [LAN-482](https://linear.app/lantern/issue/LAN-482/tile-cache)
- [x] Overnight battery run: 6% for 9 h of tracking
- [ ] Store screenshots with @mara @{day(0)}
- [ ] Reply to App Review about location use @{day(1)}
- [ ] Release notes, first draft @launch @{day(2)}
## Rollout
Start at `5%`, then hold for a day. Mara said "ship the boring version first" and she's right."""),
    ("note-outage", 1, f"""# Tile sync outage
> 42 minutes on Tuesday night. 3% of downloads failed.
Every client retried after exactly 5 seconds, so they all came back at once.
```sql
-- Which regions gave up?
SELECT region, count(*) AS failed
FROM downloads
WHERE status = 'abandoned'
GROUP BY region ORDER BY failed DESC;
```
## Follow-ups
- [x] Turn the retry queue back on in eu-west
- [ ] Add jitter to the retry backoff @theo @{day(-1)}
- [ ] Alert when abandoned downloads pass 1% @theo @{day(3)}"""),
    ("note-launch", 2, f"""# Launch checklist
- [x] Freeze strings for translation @launch
- [x] Pricing page matches the store @launch
- [x] Load test the tile server at 4x @launch
- [ ] Press kit with five screenshots @launch @mara @{day(1)}
- [ ] Email the 1,200 beta testers @launch @{day(4)}"""),
    ("note-mara", 3, f"""# 1:1 with Mara
- [ ] Decide: hire a second Android dev, or drop Android 9? @mara @{day(6)}
- [ ] Share the retry write-up with support @mara
"I'd rather lose a week than a weekend."
- She wants the contour lines thinner at zoom 12"""),
    ("note-trail", 5, f"""# Trail test: Overland Track
- [x] Download the whole park before leaving signal
- [ ] Compare track smoothing with the Garmin @field-test @{day(12)}
- [ ] Photo of the hut sign where search failed @field-test
> Phone at 41% after day two. Old build: dead by lunch."""),
    ("note-ideas", 9, """# Ideas for 2.1
- Share a route as a QR code, no account needed
- Sunset warning when you're more than an hour from the trailhead
- Let friends follow a hike @mara
- Retry tiles in the order you'll walk through them"""),
    ("note-reading", 14, """# Reading: Release It!
> Stability patterns. Chapters 4 and 5.
- Timeouts, circuit breakers and *bulkheads* before clever retries
- "Every integration point will eventually fail"
- [ ] Try a circuit breaker around the elevation API @theo"""),
]

# Name, target (0 goes by tagged tasks), period, days until it's due.
GOALS = [("deep-work", 2, "day", None), ("gym", 3, "week", None), ("write", 4, "month", None), ("read", 24, "date", 120), ("launch", 0, "date", 4)]


def write_notes(folder: Path, today: bool = True) -> None:
    notes = folder / "notes"
    notes.mkdir(parents=True)
    for name, age, text in NOTES:
        if not today and age == 0:
            continue
        path = notes / f"{name}.md"
        path.write_text(text, encoding="utf-8")
        edited = datetime.now().timestamp() - age * 86400
        os.utime(path, (edited, edited))


def add_goals(folder: Path) -> None:
    """Call once Ichor has made its database, and quit."""
    db = sqlite3.connect(folder / "ichor.db")
    created = int((datetime.now() - timedelta(60)).timestamp() * 1000)
    for name, target, period, due in GOALS:
        db.execute("INSERT INTO goals (name, target, period, due_on, created_at) VALUES (?, ?, ?, ?, ?)",
                   (name, target, period, None if due is None else day(due), created))
    logs = {"deep-work": [1, 2, 2, 1, 2, 0, 1, 2, 2, 2, 0, 2, 1, 2], "gym": [0, 1, 0, 1, 0, 1, 0, 0, 1, 0, 1, 0, 1, 0],
            "write": [0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0], "read": [0, 4, 0, 0, 3, 0, 0, 5, 0, 0, 0, 2, 0, 1]}
    for name, counts in logs.items():
        for ago, count in enumerate(counts):
            if count:
                db.execute("INSERT INTO goal_logs SELECT id, ?, ? FROM goals WHERE name = ?", (day(-ago), count, name))
    db.commit()
    db.close()
