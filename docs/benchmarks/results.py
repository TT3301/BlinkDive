"""Recompute the Windows development replay metrics from saved predictions."""

import csv
import json
from math import ceil
from pathlib import Path
from statistics import mean, median

ROOT = Path(__file__).resolve().parent


def hit(row):
    box, point = row["box"], row["point"]
    if box is None or point is None:
        return box is None and point is None
    left, top, right, bottom = box
    x, y = point
    return left <= x <= right and top <= y <= bottom


with (ROOT / "windows-find.jsonl").open(encoding="utf-8") as file:
    groups = {}
    for line in file:
        row = json.loads(line)
        group = row["suite"]
        if group not in {"before", "in_memory", "foreground"}:
            group = "absent" if row["box"] is None else "present"
        groups.setdefault(group, []).append(row)

for group, rows in groups.items():
    times = sorted(row["ms"] for row in rows)
    p95 = times[ceil(len(times) * 0.95) - 1]
    print(f"{group}: {sum(map(hit, rows))}/{len(rows)}, "
          f"median {median(times):.2f} ms, p95 {p95:.2f} ms")

with (ROOT / "windows-tasks.csv").open(encoding="utf-8", newline="") as file:
    tasks = list(csv.DictReader(file))

for version in ("base", "candidate"):
    correct = sum(row[f"{version}_result"] == row["target"] for row in tasks)
    calls = sum(row[f"{version}_called"] == "True" for row in tasks)
    tokens = sum(int(row[f"{version}_tokens"]) for row in tasks)
    latency = mean(float(row[f"{version}_ms"]) for row in tasks)
    print(f"{version}: {correct}/{len(tasks)}, {calls} calls, "
          f"{tokens} tokens, mean {latency:.2f} ms")
