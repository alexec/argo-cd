#!/usr/bin/env python3
"""Build timeline.svg, the timeline of the formal verification work in #31585.

Times are US Pacific (the Mac's time zone). Edit EVENTS, then run:
    python3 -I build.py
"""
import html
import os

HERE = os.path.dirname(os.path.abspath(__file__))

# Categorical slots 1-4 of the reference palette, in fixed order, each with a shape.
KINDS = {
    "milestone": ("Milestone", "#257de0", "circle"),
    "new": ("New bugs found", "#f47230", "diamond"),
    "cause": ("Causes of reported bugs", "#00b894", "square"),
    "github": ("On GitHub", "#f2a600", "triangle"),
}

# (day, time, kind, label, detail)
EVENTS = [
    ("Mon 7 Dec", "20:45", "milestone", "Read the article. No earlier Argo CD issue about TLA+ or Lean.", ""),
    ("Mon 7 Dec", "20:51", "milestone", "Round 1 starts: 2 TLA+ agents and 1 go2lean agent", ""),
    ("Mon 7 Dec", "21:28", "new", "5 new bugs in sharding and RollingSync", "TLA+ 1, go2lean 4", 5),
    ("Mon 7 Dec", "21:28", "cause", "3 reported bugs explained: #24520, #30376, #21502", "TLA+", 3),
    ("Mon 7 Dec", "22:21", "milestone", "Go tests confirm all 8 round 1 bugs", ""),
    ("Tue 8 Dec", "09:21", "github", "#31585 opened with the 8 bugs", ""),
    ("Tue 8 Dec", "10:05", "github", "crenshaw-dev opens #31587: try the cluster cache", "maintainer"),
    ("Tue 8 Dec", "10:32", "github", "Plan posted on #31587", ""),
    ("Tue 8 Dec", "10:40", "milestone", "#31585 tracks 31 open bugs, ordered by thumbs-up", ""),
    ("Tue 8 Dec", "10:53", "milestone", "#31596: build the shared starting branch", ""),
    ("Tue 8 Dec", "13:56", "milestone", "Starting branch passes on Linux and macOS", "make fv, 8 Go tests"),
    ("Tue 8 Dec", "15:21", "milestone", "4 TLA+ groups start on machine-68", ""),
    ("Tue 8 Dec", "15:49", "cause", "Helm in parallel: 4 causes, 1 partial", "#8008 #5107 #19201 #18122 #11564", 5),
    ("Tue 8 Dec", "15:49", "new", "1 new bug: ExtractChart leaks a temporary folder", "TLA+", 1),
    ("Tue 8 Dec", "15:52", "new", "4 new bugs: 3 in the cluster cache (one cause), 1 in #7556", "TLA+", 4),
    ("Tue 8 Dec", "15:52", "cause", "Caches: #9622 cause, #7556 in part", "", 2),
    ("Tue 8 Dec", "15:57", "cause", "Sync hooks and auto-sync: 4 causes, 1 partial", "#9830 #3837 #10679 #3846 #13429", 5),
    ("Tue 8 Dec", "16:01", "cause", "Operation and refresh: 2 causes, 2 partial, 1 none", "#27875 #17155 #23765 #21902", 4),
    ("Tue 8 Dec", "16:55", "github", "Causes posted on 16 reported issues", ""),
    ("Tue 8 Dec", "18:24", "milestone", "Scorecard on #31585", ""),
    ("Tue 8 Dec", "18:41", "milestone", "Focus: cluster cache. Second, deeper pass starts", ""),
    ("Tue 8 Dec", "19:05", "github", "Reply to crenshaw-dev on #31587: 3 bugs and the fix", ""),
    ("Tue 8 Dec", "19:10", "milestone", "Focus: TLA+. Sharding and RollingSync groups start", ""),
    ("Tue 8 Dec", "19:23", "new", "3 new bugs in the cluster cache, second pass", "TLA+", 3),
    ("Tue 8 Dec", "19:23", "cause", "Cluster cache: #9339 and #29732 explained", "TLA+", 2),
    ("Tue 8 Dec", "19:32", "cause", "RollingSync and sync windows: 2 causes, 1 partial", "#30914 #29307 #29840", 3),
    ("Tue 8 Dec", "19:32", "milestone", "Round 1 bug N4 no longer applies: master changed maxUpdate (#31563)", ""),
    ("Tue 8 Dec", "19:58", "cause", "Sharding: 2 causes, 1 partial", "#28558 #24515 #21181", 3),
    ("Tue 8 Dec", "19:58", "milestone", "All TLA+ groups done: 23 of 31 tracked issues", "8 wait for go2lean"),
    ("Tue 8 Dec", "20:07", "github", "Causes now on 22 reported issues. Scorecard updated", ""),
]

TILES = [
    ("13", "new bugs found", "TLA+ 9, go2lean 4. All confirmed by a Go test."),
    ("27 of 28", "reported bugs explained", "20 full, 7 partial. All by TLA+."),
    ("22", "issues with a cause posted", "plus #31585 and #31587"),
    ("0", "fixes merged", "no maintainer reply yet"),
]

SURFACE, TEXT, TEXT2, GRID = "#ffffff", "#191919", "#666666", "#e5e5e5"


def marker(shape, x, y, color):
    r = 6
    ring = f'stroke="{SURFACE}" stroke-width="2"'
    if shape == "circle":
        return f'<circle cx="{x}" cy="{y}" r="{r}" fill="{color}" {ring}/>'
    if shape == "square":
        return f'<rect x="{x - r + 1}" y="{y - r + 1}" width="{2 * r - 2}" height="{2 * r - 2}" rx="2" fill="{color}" {ring}/>'
    if shape == "diamond":
        return f'<polygon points="{x},{y - r - 1} {x + r + 1},{y} {x},{y + r + 1} {x - r - 1},{y}" fill="{color}" {ring}/>'
    return f'<polygon points="{x},{y - r - 1} {x + r + 1},{y + r} {x - r - 1},{y + r}" fill="{color}" {ring}/>'


def svg():
    w, row, top, x_time, x_line, x_text = 940, 30, 86, 92, 112, 130
    days = []
    for e in EVENTS:
        if not days or days[-1] != e[0]:
            days.append(e[0])
    h = top + row * (len(EVENTS) + len(days)) + 20
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" '
           f'font-family="-apple-system, Helvetica, Arial, sans-serif" role="img" aria-label="Timeline of the formal verification work">',
           f'<rect width="{w}" height="{h}" fill="{SURFACE}"/>',
           f'<text x="24" y="32" font-size="18" font-weight="600" fill="{TEXT}">Formal verification of Argo CD: timeline</text>',
           f'<text x="24" y="52" font-size="12" fill="{TEXT2}">Times are US Pacific. 13 new bugs, 27 of 28 reported bugs explained.</text>']
    lx = 24
    for key in KINDS:
        name, color, shape = KINDS[key]
        out.append(marker(shape, lx + 6, 70, color))
        out.append(f'<text x="{lx + 18}" y="74" font-size="12" fill="{TEXT}">{html.escape(name)}</text>')
        lx += 30 + 7 * len(name)
    y, day = top, None
    first_y = None
    for d, t, kind, label, detail, *_ in EVENTS:
        if d != day:
            day = d
            y += row
            out.append(f'<text x="24" y="{y - 8}" font-size="13" font-weight="600" fill="{TEXT}">{d}</text>')
            out.append(f'<line x1="24" y1="{y - 2}" x2="{w - 24}" y2="{y - 2}" stroke="{GRID}" stroke-width="1"/>')
        y += row
        first_y = first_y or y
        name, color, shape = KINDS[kind]
        out.append(f'<text x="{x_time}" y="{y - 8 + 4}" font-size="12" fill="{TEXT2}" text-anchor="end">{t}</text>')
        out.append(marker(shape, x_line, y - 8, color))
        lab = html.escape(label)
        out.append(f'<text x="{x_text}" y="{y - 4}" font-size="13" fill="{TEXT}">{lab}'
                   + (f'<tspan fill="{TEXT2}" font-size="12">  ·  {html.escape(detail)}</tspan>' if detail else '')
                   + f'<title>{t} {d}: {name}: {lab}</title></text>')
    out.insert(4, f'<line x1="{x_line}" y1="{top + row}" x2="{x_line}" y2="{y - 8}" stroke="{GRID}" stroke-width="2"/>')
    out.append("</svg>")
    return "\n".join(out)


def table():
    rows = ["| Day | Time | Type | Event | New bugs (total) | Reported bugs explained (total) |", "|---|---|---|---|---|---|"]
    new = cause = 0
    for d, t, kind, label, detail, *n in EVENTS:
        if kind == "new":
            new += n[0]
        if kind == "cause":
            cause += n[0]
        ev = label + (f" ({detail})" if detail else "")
        rows.append(f"| {d} | {t} | {KINDS[kind][0]} | {ev} | {new} | {cause} |")
    return "\n".join(rows), new, cause


def main():
    open(os.path.join(HERE, "timeline.svg"), "w").write(svg())
    _, new, cause = table()
    print(f"new={new} cause={cause}")


if __name__ == "__main__":
    main()
