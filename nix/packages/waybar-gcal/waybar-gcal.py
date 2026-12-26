"""The bar clock, with Google Calendar behind it.

This replaces waybar's own clock module rather than sitting beside it, because
waybar's clock tooltip can only render its own month grid: it has no hook for
outside data. So the time, the month grid and the agenda are all drawn here.

Two rules follow from that. The time must print even when the calendar cannot
be read, or a dead network stops the clock. And the agenda is cached, so a
poll every few seconds does not mean an API call every few seconds.

The agenda comes from `gcalcli agenda --tsv`, whose columns are stable but
positional, so the header row maps names to indexes. That TSV always prints
ISO dates and 24-hour times, whatever `--military` says, and an all-day event
has an empty time field.
"""

import calendar
import html
import json
import os
import subprocess
import tempfile
from datetime import datetime, timedelta
from pathlib import Path

GCALCLI = "@gcalcli@"

# How long a read of the calendar is reused. waybar polls far more often than
# this to keep the clock honest; only the agenda is cached.
CACHE_TTL = timedelta(minutes=2)

# Longest event title on the bar. Past this the clock stops being the clock.
MAX_TITLE = 24

# How close an event has to be before it joins the time on the bar.
SOON = timedelta(minutes=60)

# Days past the end of the month to read, so "tomorrow" still has events on
# the last day of a month.
LOOKAHEAD = 2


# --------------------------------------------------------------------------
# Reading the calendar


def signed_in():
    """Whether gcalcli has an OAuth token.

    gcalcli keeps it in its platformdirs data dir, and still reads one legacy
    path. Without this check the first failure is an EOFError traceback from
    gcalcli asking for a client ID, which says nothing useful on a tooltip.
    """
    data_home = os.environ.get("XDG_DATA_HOME") or "~/.local/share"
    candidates = [
        Path(data_home).expanduser() / "gcalcli" / "oauth",
        Path("~/.gcalcli_oauth").expanduser(),
    ]
    return any(path.exists() for path in candidates)


def read_agenda(now):
    """Return events for this month and the next few days, earliest first.

    The range covers the whole month because the tooltip marks every day that
    has something on it, not only the days in the agenda below the grid.

    Raises subprocess.SubprocessError or OSError when gcalcli fails.
    """
    start = now.date().replace(day=1)
    next_month = (start + timedelta(days=31)).replace(day=1)
    end = max(next_month, now.date() + timedelta(days=LOOKAHEAD))
    proc = subprocess.run(
        [
            GCALCLI,
            "--nocolor",
            "agenda",
            "--tsv",
            "--nodeclined",
            "--details",
            "location",
            start.isoformat(),
            end.isoformat(),
        ],
        capture_output=True,
        text=True,
        timeout=30,
        check=True,
        # Without a token gcalcli asks for a client ID on stdin. Closed stdin
        # makes it fail now instead of hanging until the timeout.
        stdin=subprocess.DEVNULL,
    )
    lines = [line for line in proc.stdout.splitlines() if line.strip()]
    if not lines:
        return []
    header = lines[0].split("\t")
    events = []
    for line in lines[1:]:
        event = parse_event(dict(zip(header, line.split("\t"))))
        if event:
            events.append(event)
    events.sort(key=lambda event: event["start"])
    return events


def parse_event(row):
    """One TSV row as an event, or None when its start does not parse."""

    def instant(day_field, time_field):
        day = row.get(day_field, "").strip()
        clock_time = row.get(time_field, "").strip()
        if not day:
            return None, False
        try:
            if clock_time:
                return (
                    datetime.strptime(f"{day} {clock_time}", "%Y-%m-%d %H:%M"),
                    False,
                )
            return datetime.strptime(day, "%Y-%m-%d"), True
        except ValueError:
            return None, False

    start, all_day = instant("start_date", "start_time")
    if start is None:
        return None
    end, _ = instant("end_date", "end_time")
    return {
        "start": start,
        "end": end if end and end > start else start,
        "all_day": all_day,
        "title": row.get("title", "").strip() or "(no title)",
        "location": row.get("location", "").strip(),
    }


# --------------------------------------------------------------------------
# Cache. Stale events beat no events: one failed poll should not empty the
# tooltip, so a read error returns whatever the cache holds and says so.


def cache_path():
    runtime = os.environ.get("XDG_RUNTIME_DIR") or tempfile.gettempdir()
    return Path(runtime) / "waybar-gcal.json"


def read_cache():
    try:
        raw = json.loads(cache_path().read_text())
        return [
            {
                **event,
                "start": datetime.fromisoformat(event["start"]),
                "end": datetime.fromisoformat(event["end"]),
            }
            for event in raw["events"]
        ]
    except (OSError, ValueError, KeyError, TypeError):
        return None


def write_cache(events):
    payload = {
        "events": [
            {
                **event,
                "start": event["start"].isoformat(),
                "end": event["end"].isoformat(),
            }
            for event in events
        ]
    }
    try:
        path = cache_path()
        # Written beside the target and moved into place, so a poll that reads
        # while this writes never sees half a file.
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(payload))
        tmp.replace(path)
    except OSError:
        pass


def cache_is_fresh():
    try:
        written = datetime.fromtimestamp(cache_path().stat().st_mtime)
    except OSError:
        return False
    return datetime.now() - written < CACHE_TTL


def load_events(now):
    """Return (events, problem).

    problem is None, or a short line for the tooltip when the calendar could
    not be read just now.
    """
    if cache_is_fresh():
        cached = read_cache()
        if cached is not None:
            return cached, None

    if not signed_in():
        return read_cache() or [], "Not signed in. Run gcalcli-init."

    try:
        events = read_agenda(now)
    except (subprocess.SubprocessError, OSError) as err:
        # The last line of a traceback carries the error; the rest is frames
        # that do not fit on a tooltip.
        stderr = (getattr(err, "stderr", "") or "").strip()
        lines = [line for line in stderr.splitlines() if line.strip()]
        reason = lines[-1][:200] if lines else str(err)[:200]
        return read_cache() or [], reason

    write_cache(events)
    return events, None


# --------------------------------------------------------------------------
# Rendering


def clock(moment):
    """A 12-hour time with no leading zero: 2:30 PM."""
    return moment.strftime("%I:%M %p").lstrip("0")


def countdown(delta):
    """A short relative time: in 25m, in 2h 5m, in 3h."""
    minutes = max(0, int(delta.total_seconds() // 60))
    hours, minutes = divmod(minutes, 60)
    if not hours:
        return f"in {minutes}m"
    if minutes:
        return f"in {hours}h {minutes}m"
    return f"in {hours}h"


def trim(title):
    """Shorten a title to fit the bar, then make it safe for pango."""
    if len(title) > MAX_TITLE:
        title = title[: MAX_TITLE - 1].rstrip() + "…"
    return html.escape(title)


def running(event, now):
    return not event["all_day"] and event["start"] <= now < event["end"]


def bar_text(now, events, problem):
    """The clock, and the next event when it is close enough to matter.

    A stale agenda still counts down correctly, because an event that was
    read ten minutes ago has not moved. So a read problem does not hide the
    event; it only adds the "error" class beside the state class.
    """
    stamp = f"{now.strftime('%a %d %b')}  {clock(now)}"
    classes = ["error"] if problem else []

    live = [event for event in events if running(event, now)]
    if live:
        event = live[0]
        text = f"{stamp} · {trim(event['title'])} to {clock(event['end'])}"
        return text, ["now"] + classes

    later = [
        event for event in events if not event["all_day"] and event["start"] > now
    ]
    if later and later[0]["start"] - now <= SOON:
        event = later[0]
        text = f"{stamp} · {trim(event['title'])} {countdown(event['start'] - now)}"
        return text, ["soon"] + classes

    return stamp, ["idle"] + classes


def month_grid(now, events):
    """This month, today underlined, days with events in bold."""
    calendar.setfirstweekday(calendar.SUNDAY)
    busy = {
        event["start"].day
        for event in events
        if (event["start"].year, event["start"].month) == (now.year, now.month)
    }

    # 7 columns of 2 characters, 1 space between: 20 wide.
    title = f"{calendar.month_name[now.month]} {now.year}".center(20)
    lines = [f"<b>{title}</b>", calendar.weekheader(2)]
    for week in calendar.monthcalendar(now.year, now.month):
        cells = []
        for day in week:
            if day == 0:
                cells.append("  ")
                continue
            cell = f"{day:2d}"
            if day in busy:
                cell = f"<b>{cell}</b>"
            if day == now.day:
                cell = f"<u>{cell}</u>"
            cells.append(cell)
        lines.append(" ".join(cells))
    return "\n".join(lines)


def day_list(now, events):
    """Today and tomorrow, one line per event."""
    lines = []
    for offset, heading in ((0, "Today"), (1, "Tomorrow")):
        day = now.date() + timedelta(days=offset)
        on_day = [event for event in events if event["start"].date() == day]
        if not on_day:
            continue
        if lines:
            lines.append("")
        lines.append(f"<b>{heading}</b>")
        for event in on_day:
            mark = "→" if running(event, now) else " "
            when = "all day" if event["all_day"] else clock(event["start"])
            line = f"{mark} {when:>8}  {html.escape(event['title'])}"
            if event["location"]:
                line += f"  <i>{html.escape(event['location'])}</i>"
            lines.append(line)
    return lines


def tooltip(now, events, problem):
    blocks = [f"<tt>{month_grid(now, events)}</tt>"]
    days = day_list(now, events)
    blocks.append("\n".join(days) if days else "Nothing today or tomorrow")
    if problem:
        blocks.append(f"<i>{html.escape(problem)}</i>")
    return "\n\n".join(blocks)


def main():
    now = datetime.now()
    events, problem = load_events(now)
    text, classes = bar_text(now, events, problem)
    print(
        json.dumps(
            {
                "text": text,
                "tooltip": tooltip(now, events, problem),
                "class": classes,
            }
        )
    )


if __name__ == "__main__":
    main()
