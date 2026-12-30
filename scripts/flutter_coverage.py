"""Summarize Flutter LCOV against the reviewed Linux reference run."""
from pathlib import Path
import sys


def measure(records):
    lines = {}
    source = None
    for record in records:
        if record.startswith("SF:"):
            source = record[3:].strip().replace("\\", "/")
        elif record.startswith("DA:"):
            if not source:
                raise ValueError("Missing source for LCOV line")
            if not source.startswith("lib/") or source.startswith("lib/bridge/"):
                continue
            line, hits, *_ = record[3:].split(",")
            key = (source, int(line))
            lines[key] = lines.get(key, False) or int(hits) > 0
        elif record.strip() == "end_of_record":
            source = None
    if not lines:
        raise ValueError("No application lines in LCOV")
    return sum(lines.values()), len(lines)


def report(counts, reference):
    hit, total = counts
    rate = 100 * hit / total
    delta = rate - 100 * reference[0] / reference[1]
    return (f"### Flutter line coverage\n\n{hit:,} / {total:,} lines hit "
            f"(**{rate:.2f}%**, {delta:+.2f} percentage points vs. baseline).\n\n"
            "Measured application files in LCOV, excluding generated bridge code. "
            "See the coverage artifact for line details.")


if __name__ == "__main__":
    with Path("coverage/lcov.info").open(encoding="utf-8") as stream:
        counts = measure(stream)
    baseline = (2872, 4063)  # Ubuntu, Flutter 3.50.4, upstream 2fb9736
    summary = report(counts, baseline)
    print(summary)
    if counts[0] / counts[1] < baseline[0] / baseline[1] - 0.01:
        print("::warning::Flutter coverage dropped by more than one percentage point.",
              file=sys.stderr)
