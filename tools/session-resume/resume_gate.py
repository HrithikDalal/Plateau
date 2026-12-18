#!/usr/bin/env python3
"""Resume gate for an unattended Claude Code session (development tooling, not part of Plateau).

A session-only scheduled prompt (CronCreate) would run this when it fires. The gate answers one
question: may the interrupted work resume now? It says yes only when every condition holds:

  * the work's own state file says it is still in progress (the session writes "awaiting_user",
    "complete" or "stopped_by_user" before it ends a turn normally, so those never resume);
  * the caller saw positive evidence that the last turn ended because of a usage limit
    (anything else, including "not sure", is treated as ambiguous and never resumes);
  * the deadline hasn't passed, the resume budget isn't used up, and it didn't just resume.

It never bypasses anything: it only runs after the scheduler fires, and the scheduler only fires
when the session is idle; a firing before the limit resets simply fails at the API.

Usage:
  python3 -I resume_gate.py --state PATH --evidence usage_limit|none [--now ISO] [--commit]
Prints "RESUME" (exit 0) or "NO: <reason>" (exit 1). An unreadable state file also prints NO (exit 2).
With --commit, a RESUME is recorded in the state file (resume count and time) before returning.
"""
import argparse
import json
import os
import sys
import tempfile
from datetime import datetime, timedelta

FINAL_STATUSES = {"complete", "awaiting_user", "stopped_by_user"}
MIN_GAP = timedelta(minutes=45)


def parse_time(value):
    t = datetime.fromisoformat(value)
    if t.tzinfo is None:
        t = t.astimezone()  # local time, as the session writes it
    return t


def decide(state, evidence, now):
    """Returns (resume: bool, reason: str). Pure: no I/O."""
    if not isinstance(state, dict):
        return False, "state unreadable"
    status = state.get("status")
    if status in FINAL_STATUSES:
        return False, f"work is {status}"
    if status != "in_progress":
        return False, f"unknown status {status!r}"
    if evidence != "usage_limit":
        return False, "no identified usage-limit stop (ambiguous idle)"
    try:
        deadline = parse_time(state["deadline"])
        used = int(state.get("resumes_used", 0))
        budget = int(state["max_resumes"])
        last = state.get("last_resume_at")
        last = parse_time(last) if last else None
    except (KeyError, TypeError, ValueError):
        return False, "state incomplete"
    if now >= deadline:
        return False, "past the deadline"
    if used >= budget:
        return False, f"resume budget used ({used}/{budget})"
    if last is not None and now - last < MIN_GAP:
        return False, "resumed less than 45 minutes ago"
    return True, f"resume {used + 1}/{budget}"


def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def save(path, state):
    folder = os.path.dirname(os.path.abspath(path))
    fd, tmp = tempfile.mkstemp(dir=folder, prefix=".gate-")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(state, f, indent=2)
    os.replace(tmp, path)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--state", required=True)
    ap.add_argument("--evidence", required=True, choices=["usage_limit", "none"])
    ap.add_argument("--now")
    ap.add_argument("--commit", action="store_true")
    args = ap.parse_args(argv)
    now = parse_time(args.now) if args.now else datetime.now().astimezone()
    state = load(args.state)
    if state is None:
        print("NO: state unreadable")
        return 2
    ok, reason = decide(state, args.evidence, now)
    if not ok:
        print(f"NO: {reason}")
        return 1
    if args.commit:
        state["resumes_used"] = int(state.get("resumes_used", 0)) + 1
        state["last_resume_at"] = now.isoformat(timespec="seconds")
        save(args.state, state)
    print("RESUME")
    return 0


if __name__ == "__main__":
    sys.exit(main())
