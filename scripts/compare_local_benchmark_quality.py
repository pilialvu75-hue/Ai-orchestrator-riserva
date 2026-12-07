#!/usr/bin/env python3
"""Compare one complete, privacy-projected local benchmark per JSONL file."""
import argparse
import json
import re
import sys
from pathlib import Path


PREFIX = "LOCAL_MODEL_BENCH_"
IDENTIFIER = re.compile(r"[A-Za-z0-9_.-]{1,120}\Z")


class InvalidBenchmark(ValueError):
    pass


def identifier(value):
    if not isinstance(value, str) or not IDENTIFIER.fullmatch(value):
        raise InvalidBenchmark("invalid model, catalog or case identifier")
    return value


def number(event, key):
    value = event.get(key)
    if type(value) is not int or value < 0:
        raise InvalidBenchmark("missing or invalid numeric field: " + key)
    return value


def read_run(lines):
    header = None
    ended = False
    cases = {}
    totals = {}
    for line in lines:
        if not line.strip():
            continue
        try:
            event = json.loads(line)
        except (ValueError, TypeError):
            raise InvalidBenchmark("invalid JSONL input") from None
        if not isinstance(event, dict):
            raise InvalidBenchmark("expected JSON object")
        name = event.get("event")
        if not isinstance(name, str) or not name.startswith(PREFIX):
            continue
        if name == PREFIX + "BEGIN":
            if header is not None:
                raise InvalidBenchmark("select exactly one benchmark run")
            models = event.get("models")
            catalogs = event.get("catalogs")
            if not isinstance(models, list) or not isinstance(catalogs, list):
                raise InvalidBenchmark("missing model and catalog manifest")
            if not models or len(models) != len(catalogs):
                raise InvalidBenchmark("invalid model manifest")
            pairs = tuple((identifier(m), identifier(c)) for m, c in zip(models, catalogs))
            if len(set(pairs)) != len(pairs) or len(set(catalogs)) != len(catalogs):
                raise InvalidBenchmark("duplicate model catalog")
            count = number(event, "cases")
            max_tokens = number(event, "max_tokens")
            temperature = event.get("temperature")
            if count == 0 or max_tokens == 0 or type(temperature) not in (int, float) or not 0 <= temperature <= 2:
                raise InvalidBenchmark("invalid benchmark configuration")
            header = (pairs, count, max_tokens, temperature)
            continue
        if name not in {PREFIX + "CASE", PREFIX + "MODEL_END", PREFIX + "END"}:
            continue
        if header is None or ended:
            raise InvalidBenchmark("benchmark events outside a complete run")
        if name == PREFIX + "END":
            if (event.get("status") != "success"
                    or number(event, "models") != len(header[0])
                    or number(event, "failures") != 0
                    or number(event, "skips") != 0):
                raise InvalidBenchmark("failed, skipped or partial benchmark")
            ended = True
            continue
        pair = (identifier(event.get("model")), identifier(event.get("catalog")))
        if pair not in header[0]:
            raise InvalidBenchmark("model not in manifest")
        score, maximum = number(event, "score"), number(event, "max_score")
        if score > maximum:
            raise InvalidBenchmark("score exceeds rubric maximum")
        if name == PREFIX + "MODEL_END":
            if pair in totals:
                raise InvalidBenchmark("duplicate model summary")
            totals[pair] = (score, maximum)
            continue
        if pair in totals:
            raise InvalidBenchmark("case after model summary")
        key = (*pair, identifier(event.get("case")))
        if key in cases:
            raise InvalidBenchmark("duplicate benchmark case")
        forbidden = number(event, "forbidden_hits")
        # A critical endpoint is never acceptable evidence of stable quality.
        if "critical" in (event.get("start_pressure"), event.get("end_pressure")):
            raise InvalidBenchmark("critical memory during benchmark")
        cases[key] = (score, maximum, forbidden)
    if header is None or not ended:
        raise InvalidBenchmark("missing complete benchmark boundaries")
    for pair in header[0]:
        rows = [v for k, v in cases.items() if k[:2] == pair]
        if len(rows) != header[1] or totals.get(pair) != (
            sum(v[0] for v in rows), sum(v[1] for v in rows)
        ):
            raise InvalidBenchmark("incomplete or inconsistent model summary")
    return header, cases


def compare(baseline, candidate):
    old_header, old = baseline
    new_header, new = candidate
    if old_header != new_header or tuple(old) != tuple(new):
        raise InvalidBenchmark("different model or case order, configuration or case set")
    scored = sum(1 for value in old.values() if value[1] > 0)
    if scored == 0:
        raise InvalidBenchmark("no scored quality cases")
    regressions = []
    for key in sorted(old):
        a, b = old[key], new[key]
        if a[1] != b[1]:
            raise InvalidBenchmark("rubric maximum changed")
        if b[0] < a[0] or b[2] > a[2]:
            regressions.append({
                "model": key[0], "catalog": key[1], "case": key[2],
                "baseline_score": a[0], "candidate_score": b[0],
                "max_score": a[1], "baseline_forbidden": a[2],
                "candidate_forbidden": b[2],
            })
    return {"status": "regression" if regressions else "pass",
            "compared_cases": len(old), "scored_cases": scored,
            "regressions": regressions}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    try:
        with args.baseline.open(encoding="utf-8") as before, args.candidate.open(encoding="utf-8") as after:
            result = compare(read_run(before), read_run(after))
    except (InvalidBenchmark, OSError, UnicodeError) as exc:
        # Never echo paths, raw model output or arbitrary input in diagnostics.
        message = str(exc) if isinstance(exc, InvalidBenchmark) else "input unavailable"
        print(json.dumps({"status": "invalid", "reason": message}))
        return 2
    print(json.dumps(result, indent=2))
    return 1 if result["regressions"] else 0


if __name__ == "__main__":
    sys.exit(main())
