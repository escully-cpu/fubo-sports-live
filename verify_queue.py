#!/usr/bin/env python3
"""List cards that MUST be verified now, for run_verify.sh's urgent pass.

  python3 verify_queue.py [days]   # default 3

A card is urgent when it airs (or its date range is running) within `days` days
and it has no data-verified stamp from the last `days` days. Prints one line per card;
prints nothing when the queue is empty. Exit code is always 0.
"""
import re, sys
from datetime import date, timedelta

MON = ["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"]
ITEM = re.compile(r'<div class="item ([^"]*)"([^>]*)>\s*<div class="date">([^<]*)</div>\s*<div class="title">(.*?)</div>\s*<div class="network">(.*?)</div>', re.S)
LABEL = re.compile(r'<div class="month-label">(\w+) <span>(\d{4})</span>')

def span(d, year):
    """(start, end) dates of a card's date text, or None."""
    d = d.lstrip("~").strip()
    m = re.match(r"([A-Z][a-z]{2})[a-z]*\s+(\d{1,2})(?:\s*[–-]\s*(?:([A-Z][a-z]{2})[a-z]*\s+)?(\d{1,2}))?", d)
    if not m or m.group(1) not in MON:
        return None
    sm = MON.index(m.group(1)) + 1
    try:
        start = date(year, sm, int(m.group(2)))
        em = MON.index(m.group(3)) + 1 if m.group(3) else sm
        end = date(year + (1 if em < sm else 0), em, int(m.group(4))) if m.group(4) else start
    except ValueError:
        return None
    return start, end

def queue(html, today, days=3):
    out, year = [], today.year
    for m in re.finditer(LABEL.pattern + "|" + ITEM.pattern, html, re.S):
        if m.group(1) and m.group(3) is None:
            year = int(m.group(2)); continue
        attrs, d, title = m.group(4), m.group(5), re.sub(r"<[^>]+>", "", re.sub(r"<span.*?</span>|<div.*?</div>", "", m.group(6), flags=re.S)).strip()
        sp = span(d, year)
        if not sp or sp[1] < today or sp[0] > today + timedelta(days=days):
            continue
        v = re.search(r'data-verified="([^"]+)"', attrs)
        fresh = False
        if v:
            try: fresh = (today - date.fromisoformat(v.group(1))).days < days
            except ValueError: pass
        if not fresh:
            out.append((sp[0], d.strip(), title))
    return sorted(out)

if __name__ == "__main__":
    days = int(sys.argv[1]) if len(sys.argv) > 1 else 3
    for _, d, t in queue(open("index.html", encoding="utf-8").read(), date.today(), days):
        print(f"{d} | {t}")
