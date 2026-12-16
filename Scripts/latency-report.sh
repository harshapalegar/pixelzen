#!/bin/zsh
# Where Zen's time goes, from ~/.pixelzen/zen.log: p50 / p90 of each stage of a spoken turn, per engine and mode.
#
#   Scripts/latency-report.sh            # every timed turn in the log
#   Scripts/latency-report.sh 50         # the latest 50
#   Scripts/latency-report.sh 50 <log>   # another log file
#
# Each turn is one "turn N [engine · mode]: pause … · stt … · total …" line (TurnTiming). Logs from before those
# lines existed report "heard → reply" instead, so a before/after comparison works on old logs too. Spoken turns sent
# with the note on what's on screen are set against those without: steps, screenshots and latency (FOUNDATION-PLAN §10).
set -euo pipefail
LIMIT="${1:-0}"
LOG="${2:-$HOME/.pixelzen/zen.log}"
[[ -f "$LOG" ]] || { echo "No log at $LOG"; exit 1; }
exec python3 -I - "$LOG" "$LIMIT" <<'PY'
import re, sys, statistics
from collections import defaultdict
from datetime import datetime

log, limit = sys.argv[1], int(sys.argv[2])
lines = open(log, errors="ignore").read().splitlines()
stages = ["pause", "stt", "send", "engine", "first word", "first sentence", "reply", "voice", "total"]

def pct(values, p):
    values = sorted(values)
    return values[min(len(values) - 1, int(round(p / 100 * (len(values) - 1))))]

turns = []
for line in lines:
    m = re.search(r"\] turn \d+ \[([^·\]]+) · ([^\]]+)\]: (.*)$", line)
    if not m:
        continue
    values = {}
    for part in m.group(3).split(" · "):
        name, _, value = part.rpartition(" ")
        try:
            values[name] = float(value)
        except ValueError:
            pass
    turns.append((m.group(1).strip(), m.group(2).strip(), values))
if limit > 0:
    turns = turns[-limit:]

if turns:
    groups = defaultdict(list)
    for engine, mode, values in turns:
        groups[(engine, mode)].append(values)
        groups[(engine, "all")].append(values)
    print(f"{len(turns)} timed turns in {log}\n")
    for (engine, mode), rows in sorted(groups.items()):
        print(f"{engine} · {mode} ({len(rows)} turns)")
        for stage in stages:
            values = [r[stage] for r in rows if stage in r]
            if values:
                print(f"  {stage:<15} p50 {pct(values, 50):6.2f} s   p90 {pct(values, 90):6.2f} s   ({len(values)})")
        print()
else:
    print("No timed turns yet (they're logged by builds with TurnTiming).\n")

# What was on screen (FOUNDATION-PLAN §10): turns sent with the note on the screen against those without, and what each
# cost in steps and screenshots. Builds from 1.0.19 (170) log "note", "steps" and "screenshots"; a turn without steps
# took none, so only turns from those builds count (from the first turn that has a note).
first = next((i for i, (_, _, v) in enumerate(turns) if "note" in v), None)
if first is not None:
    recent = [(e, m, v) for e, m, v in turns[first:] if m != "typed"]
    print("on screen: the note, steps and screenshots per spoken turn")
    for engine in sorted({e for e, _, _ in recent}):
        for label, rows in [
            ("with the note", [v for e, _, v in recent if e == engine and "note" in v]),
            ("without", [v for e, _, v in recent if e == engine and "note" not in v]),
        ]:
            if not rows:
                continue
            shots = [v.get("screenshots", 0) for v in rows]
            steps = [v.get("steps", 0) for v in rows]
            totals = [v["total"] for v in rows if "total" in v]
            line = (f"  {engine} · {label} ({len(rows)}): steps {statistics.mean(steps):.1f}, screenshots "
                    f"{statistics.mean(shots):.2f} per turn (in {sum(1 for s in shots if s) / len(rows):.0%} of turns)")
            if totals:
                line += f" · total p50 {pct(totals, 50):.2f} s, p90 {pct(totals, 90):.2f} s"
            print(line)
        notes = [v["note"] for e, _, v in recent if e == engine and "note" in v]
        if notes:
            print(f"  {engine} · the note: p50 {pct(notes, 50):.0f} characters, p90 {pct(notes, 90):.0f}")
    print()

# Work requests: how their time split between the model thinking and the tools running.
steps = []
for line in lines:
    m = re.search(r"steps: (\d+) tools in ([0-9.]+) s · model ([0-9.]+) s · tools ([0-9.]+) s · longest ([0-9.]+) s \(([^)]*)\)", line)
    if m:
        steps.append((int(m.group(1)), float(m.group(2)), float(m.group(3)), float(m.group(4)), float(m.group(5)), m.group(6)))
if limit > 0:
    steps = steps[-limit:]
if steps:
    print(f"work requests ({len(steps)})")
    for name, index in [("tools per request", 0), ("total", 1), ("model thinking", 2), ("tools running", 3)]:
        values = [s[index] for s in steps]
        print(f"  {name:<18} p50 {pct(values, 50):6.1f}   p90 {pct(values, 90):6.1f}")
    slowest = max(steps, key=lambda s: s[4])
    print(f"  slowest tool: {slowest[4]:.1f} s ({slowest[5]})\n")

# Before TurnTiming: from "heard" to the reply, and how long ChatGPT took to get ready.
stamp = lambda line: datetime.strptime(line[1:24], "%Y-%m-%d %H:%M:%S.%f")
heard = ready = None
legacy = defaultdict(list)
setup = []
for line in lines:
    if not line.startswith("[20"):
        continue
    message = line[26:]
    if message.startswith("heard [manual]") or message.startswith("heard [followUp]"):
        heard, ready = stamp(line), None
    elif message.startswith("brain: ChatGPT via Codex") and heard:
        ready = stamp(line)
        setup.append((ready - heard).total_seconds())
    elif message.startswith("reply") and heard:
        legacy["chatgpt" if ready else "claude"].append((stamp(line) - heard).total_seconds())
        heard = None
if legacy:
    print("heard → reply (every turn in the log, timed or not)")
    for engine, values in sorted(legacy.items()):
        print(f"  {engine:<8} p50 {pct(values, 50):6.2f} s   p90 {pct(values, 90):6.2f} s   ({len(values)})")
    if setup:
        print(f"  ChatGPT getting ready per turn: p50 {pct(setup, 50):.2f} s, p90 {pct(setup, 90):.2f} s")
PY
