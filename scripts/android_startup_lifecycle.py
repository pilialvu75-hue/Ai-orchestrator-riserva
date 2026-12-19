#!/usr/bin/env python3
"""Summarize closed debug lifecycle events; never echo raw Logcat input."""

import argparse
import re
import sys
import unittest

TRACE = re.compile(
    r"^I/AO_STARTUP_LOCAL\s*\(\s*(\d+)\): "
    r"activity=(\d+) event=(create|create_restored|engine_configure|resume|"
    r"stop|new_intent|destroy_configuration|destroy)$"
)


def summarize(lines):
    opened = set()
    resumed = set()
    configurations = set()
    for line in lines:
        match = TRACE.fullmatch(line.rstrip("\r\n"))
        if match is None:
            continue
        pid, activity, event = match.groups()
        key = (int(pid), int(activity))
        if event in {"create", "create_restored"}:
            opened.add(key)
        elif event == "resume":
            resumed.add(key)
        elif event == "destroy_configuration":
            configurations.add(key)

    # Count both observed creates and resumes, so a warm same-activity return
    # remains discoverable even if startup predates the observation boundary.
    observed = opened | resumed
    processes = {}
    for pid, activity in observed:
        processes.setdefault(pid, set()).add(activity)
    if not processes:
        result = "no-startup-evidence"
    elif len(processes) > 1:
        result = "multiple-processes"
    elif len(observed) > 1:
        result = "multiple-activities-in-one-process"
    else:
        result = "one-process-one-activity-observed"
    return result, len(processes), len(observed), len(configurations)


class LifecycleFixtureTest(unittest.TestCase):
    @staticmethod
    def trace(pid, activity, event):
        return f"I/AO_STARTUP_LOCAL( {pid}): activity={activity} event={event}\n"

    def test_return_and_launcher_intent_reuse_activity(self):
        lines = [self.trace(1, 1, e) for e in (
            "create", "engine_configure", "resume", "stop", "new_intent", "resume"
        )]
        self.assertEqual(summarize(lines), ("one-process-one-activity-observed", 1, 1, 0))

    def test_activity_recreation_in_same_process(self):
        lines = [
            self.trace(1, 1, "resume"),
            self.trace(1, 1, "destroy_configuration"),
            self.trace(1, 2, "create_restored"),
            self.trace(1, 2, "resume"),
        ]
        self.assertEqual(summarize(lines), ("multiple-activities-in-one-process", 1, 2, 1))

    def test_pid_change(self):
        lines = [self.trace(1, 1, "resume"), self.trace(2, 1, "create")]
        self.assertEqual(summarize(lines), ("multiple-processes", 2, 2, 0))

    def test_ignores_nontrace_and_unexpected_suffix(self):
        lines = ["I/flutter: unrelated local output\n",
                 self.trace(1, 1, "resume").strip() + " extra=unexpected\n"]
        self.assertEqual(summarize(lines), ("no-startup-evidence", 0, 0, 0))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        unittest.main(argv=[sys.argv[0]])
    else:
        result, pids, activities, configurations = summarize(sys.stdin)
        print(f"{result} processes={pids} activities={activities} "
              f"configuration_destroys={configurations}")
