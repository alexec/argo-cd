#!/usr/bin/env python3
"""Scorecard for the formal verification work in argoproj/argo-cd#31585.

The data is docs/bugs/scorecard.json on the branch formal-verification-base
of the fork. This script:

  refresh   reads the data from the fork, gets the facts from GitHub
            (thumbs-up, maintainer and reporter replies after our comment,
            linked pull requests, issue state), writes the data back to the
            fork if it changed, and puts the scorecard at the top of the
            tracking issue, between the scorecard markers.
  render    prints the scorecard Markdown (no writes).
  push FILE writes FILE as the new data on the fork (for manual fields,
            such as maintainer_view, filed_issue, pr, or new rows).

It needs only Python 3 and `gh` (logged in). It changes nothing in the
Argo CD code.
"""
import base64
import datetime as dt
import json
import subprocess
import sys

FORK = "alexec/argo-cd"
BRANCH = "formal-verification-base"
DATA_PATH = "docs/bugs/scorecard.json"
START = "<!-- scorecard:start -->"
END = "<!-- scorecard:end -->"
MAINTAINER = {"MEMBER", "OWNER", "COLLABORATOR"}
OURS = {"alexec"}
MARKER = "as part of #31585"
WORK_START = "2026-12-07T00:00:00Z"  # count replies and PRs only after this when we did not comment
TOOLS = ["TLA+", "go2lean", "reading"]


def gh(*args, input_=None):
    r = subprocess.run(["gh", *args], input=input_, capture_output=True, text=True)
    if r.returncode != 0:
        raise SystemExit(f"gh {' '.join(args)}: {r.stderr.strip()}")
    return r.stdout


def gh_json(path, paginate=False):
    args = ["api", path, "-H", "Accept: application/vnd.github+json"]
    if paginate:
        args += ["--paginate", "--slurp"]
        pages = json.loads(gh(*args))
        return [x for p in pages for x in p]
    return json.loads(gh(*args))


def load_data():
    f = gh_json(f"repos/{FORK}/contents/{DATA_PATH}?ref={BRANCH}")
    return json.loads(base64.b64decode(f["content"])), f["sha"]


def save_data(data, sha, message):
    body = {
        "message": message,
        "content": base64.b64encode((json.dumps(data, indent=2) + "\n").encode()).decode(),
        "sha": sha,
        "branch": BRANCH,
    }
    gh("api", "-X", "PUT", f"repos/{FORK}/contents/{DATA_PATH}", "--input", "-", input_=json.dumps(body))


def facts(repo, number):
    """Facts from GitHub for one issue."""
    issue = gh_json(f"repos/{repo}/issues/{number}")
    comments = gh_json(f"repos/{repo}/issues/{number}/comments?per_page=100", paginate=True)
    ours = [c for c in comments if c["user"]["login"] in OURS and MARKER in (c["body"] or "")]
    since = ours[0]["created_at"] if ours else WORK_START
    after = [c for c in comments if c["created_at"] > since and c["user"]["login"] not in OURS
             and not c["user"]["login"].endswith("[bot]")]
    maint = [c for c in after if c["author_association"] in MAINTAINER]
    reporter = [c for c in after if c["user"]["login"] == issue["user"]["login"]]
    prs = {}
    for ev in gh_json(f"repos/{repo}/issues/{number}/timeline?per_page=100", paginate=True):
        if ev.get("event") != "cross-referenced":
            continue
        src = (ev.get("source") or {}).get("issue") or {}
        if "pull_request" not in src or ev["created_at"] < since:
            continue
        merged = bool(src["pull_request"].get("merged_at"))
        prs[src["number"]] = "merged" if merged else src["state"]
    return {
        "state": issue["state"],
        "state_reason": issue.get("state_reason"),
        "closed_at": issue.get("closed_at"),
        "thumbs": issue["reactions"]["+1"],
        "our_comment": ours[0]["html_url"] if ours else None,
        "maintainer_replies": len(maint),
        "maintainer_last": maint[-1]["html_url"] if maint else None,
        "reporter_replies": len(reporter),
        "prs": prs,
    }


def link(data, ref):
    if not ref:
        return "-"
    branch, path = ref.split(":", 1)
    return f"[file](https://github.com/{data['fork']}/blob/{branch}/{path})"


def tool_of(row):
    return row["tool"] if row["tool"] in TOOLS else "reading"


def pr_cell(prs):
    if not prs:
        return "-"
    return ", ".join(f"#{n} ({s})" for n, s in sorted(prs.items()))


def render(data):
    auto = data.get("auto", {})
    ex, new = data["existing"], data["new"]
    today = dt.date.today().isoformat()

    def a(row):
        return auto.get(str(row.get("issue") or row.get("discussion")), {})

    def merged(prs):
        return any(s == "merged" for s in prs.values())

    out = [START, "## Scorecard", "",
           f"Updated {today} by a weekly refresh from GitHub. Data: [`{DATA_PATH}`](https://github.com/{data['fork']}/blob/{BRANCH}/{DATA_PATH}). "
           "\"Maintainer agrees\" is read from the replies by an agent; the other columns come from GitHub. "
           "A maintainer reply or a linked pull request counts only after our comment on the issue.", ""]

    # 1. New bugs.
    out += ["### 1. Can we find new bugs?", "",
            "| Tool | Found | Confirmed by a Go test | Missed by existing tests | Maintainer agrees | Fix PR | Fix merged |",
            "|---|---|---|---|---|---|---|"]
    for t in TOOLS + ["Total"]:
        rows = [r for r in new if t == "Total" or tool_of(r) == t]
        prs = [r for r in rows if r.get("pr")]
        out.append(f"| {t} | {len(rows)} | {sum(r['confirmed'] for r in rows)} | {sum(r['missed_by_tests'] for r in rows)} | "
                   f"{sum(r.get('maintainer_view') == 'agrees' for r in rows)} | {len(prs)} | "
                   f"{sum(r.get('pr_state') == 'merged' for r in rows)} |")

    # 2. Confirm existing bugs.
    out += ["", "### 2. Can we confirm existing bugs?", "",
            "| Tool | Analysed | Reproduced | Partly | Not reproduced | Already fixed on master | Maintainer or reporter replied |",
            "|---|---|---|---|---|---|---|"]
    for t in TOOLS + ["Total"]:
        rows = [r for r in ex if t == "Total" or tool_of(r) == t]
        c = lambda v: sum(r["reproduced"] == v for r in rows)
        rep = sum(1 for r in rows if a(r).get("maintainer_replies", 0) + a(r).get("reporter_replies", 0) > 0)
        out.append(f"| {t} | {len(rows)} | {c('yes')} | {c('partly')} | {c('no')} | {c('fixed on master')} | {rep} |")

    # 3. Diagnose the cause.
    out += ["", "### 3. Can we diagnose the cause?", "",
            "| Tool | Analysed | Full | Partial | None | High confidence | Maintainer agrees | Fix PR linked | Fix merged | Issue closed |",
            "|---|---|---|---|---|---|---|---|---|---|"]
    for t in TOOLS + ["Total"]:
        rows = [r for r in ex if t == "Total" or tool_of(r) == t]
        c = lambda v: sum(r["diagnosis"] == v for r in rows)
        out.append(f"| {t} | {len(rows)} | {c('full')} | {c('partial')} | {c('none')} | "
                   f"{sum(r.get('confidence') == 'high' for r in rows)} | "
                   f"{sum(r.get('maintainer_view') == 'agrees' for r in rows)} | "
                   f"{sum(bool(a(r).get('prs')) for r in rows)} | {sum(merged(a(r).get('prs', {})) for r in rows)} | "
                   f"{sum(a(r).get('state') == 'closed' for r in rows)} |")

    out += ["", "Reading the code also helped with #11564 and #7556; the table counts the model tool.", ""]

    # Rows.
    out += ["<details>", "<summary>Existing issues: one row each</summary>", "",
            "| Issue | 👍 | Round | Reproduced | Diagnosis | Confidence | Severity | Maintainer | PR | State | Result |",
            "|---|---|---|---|---|---|---|---|---|---|---|"]
    for r in sorted(ex, key=lambda r: -a(r).get("thumbs", 0)):
        f = a(r)
        m = r.get("maintainer_view") or (f"[replied]({f['maintainer_last']})" if f.get("maintainer_last") else "-")
        out.append(f"| #{r['issue']} | {f.get('thumbs', '-')} | {r['round']} | {r['reproduced']} | {r['diagnosis']} | "
                   f"{r.get('confidence') or '-'} | {r.get('severity') or '-'} | {m} | {pr_cell(f.get('prs'))} | "
                   f"{f.get('state', '-')} | {link(data, r['file'])} |")
    out += ["", "</details>", "", "<details>", "<summary>New bugs: one row each</summary>", "",
            "| # | Bug | Tool | Severity | Confirmed | Discussed in | Maintainer | Issue | PR | Result |",
            "|---|---|---|---|---|---|---|---|---|---|"]
    for r in new:
        f = a(r)
        m = r.get("maintainer_view") or (f"[replied]({f['maintainer_last']})" if f.get("maintainer_last") else "-")
        issue = f"#{r['filed_issue']}" if r.get("filed_issue") else "-"
        pr = f"#{r['pr']} ({r.get('pr_state', '?')})" if r.get("pr") else "-"
        out.append(f"| {r['id']} | {r['title']} | {r['tool']} | {r['severity']} | {'yes' if r['confirmed'] else 'no'} | "
                   f"#{r['discussion']} | {m} | {issue} | {pr} | {link(data, r['file'])} |")
    out += ["", "</details>", "", END]
    return "\n".join(out)


def refresh():
    data, sha = load_data()
    repo = data["repo"]
    numbers = {r["issue"] for r in data["existing"]} | {r["discussion"] for r in data["new"] if r["discussion"] != data["tracking_issue"]}
    numbers |= {r["filed_issue"] for r in data["new"] if r.get("filed_issue")}
    auto = {str(n): facts(repo, n) for n in sorted(numbers)}
    for r in data["new"]:
        if r.get("pr"):
            pr = gh_json(f"repos/{repo}/pulls/{r['pr']}")
            r["pr_state"] = "merged" if pr.get("merged_at") else pr["state"]
    changed = auto != data.get("auto")
    data["auto"] = auto
    if changed:
        save_data(data, sha, "chore: refresh the formal verification scorecard (#31585)")
    section = render(data)
    n = data["tracking_issue"]
    body = gh_json(f"repos/{repo}/issues/{n}")["body"]
    if START in body and END in body:
        head, rest = body.split(START, 1)
        body = head + section + rest.split(END, 1)[1]
    else:
        body = section + "\n\n" + body
    if len(body) > 65000:
        raise SystemExit(f"The body of #{n} would be {len(body)} characters; GitHub permits 65536.")
    gh("api", "-X", "PATCH", f"repos/{repo}/issues/{n}", "--input", "-", input_=json.dumps({"body": body}))
    print(f"Updated #{n}; data changed: {changed}")


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else "render"
    if cmd == "refresh":
        refresh()
    elif cmd == "render":
        data, _ = load_data()
        print(render(data))
    elif cmd == "push" and len(sys.argv) == 3:
        data, sha = load_data()
        new = json.load(open(sys.argv[2]))
        save_data(new, sha, "chore: update the formal verification scorecard data (#31585)")
        print("Pushed")
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
