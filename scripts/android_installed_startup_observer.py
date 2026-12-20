#!/usr/bin/env python3
"""Read-only, interactive ADB observation of an installed release; no Logcat."""

import argparse
import re
import subprocess
import sys
import unittest

PACKAGE = "com.aiorchestrator"
RECORD = re.compile(
    r"^\s*\*?\s*Hist\s+#\s*\d+:\s+ActivityRecord\{([0-9a-f]{1,16}) u\d+ "
    r"com\.aiorchestrator/(?:\.MainActivity|com\.aiorchestrator\.MainActivity)"
    r"\s+t\d+[^\r\n]*\}$", re.MULTILINE,
)


def pid(result):
    fields = result.split()
    if not fields:
        return None
    if len(fields) != 1 or not re.fullmatch(r"[1-9][0-9]{0,9}", fields[0]):
        raise ValueError("ambiguous app process observation")
    return fields[0]


def snapshot(adb):
    probes = ("shell", "pidof", PACKAGE)
    before = pid(adb(*probes, absent_ok=True))
    if before is None:
        return None, None
    records = set(RECORD.findall(adb("shell", "dumpsys", "activity", "-p", PACKAGE, "activities")))
    after = pid(adb(*probes, absent_ok=True))
    if before != after:
        raise ValueError("app process changed during the sample")
    return before, next(iter(records)) if len(records) == 1 else None


def classify(before, after):
    if not before[0] or not after[0]:
        return "insufficient-observation"
    if before[0] != after[0]:
        return "different-process-observed"
    if before[1] is None or after[1] is None:
        return "same-process-task-record-unconfirmed"
    if before[1] != after[1]:
        return "different-task-record-in-same-process-observed"
    return "same-process-and-task-record-observed"


def run(serial):
    prefix = ["adb"] + (["-s", serial] if serial else [])

    def adb(*args, absent_ok=False):
        result = subprocess.run(
            [*prefix, *args], capture_output=True, text=True, timeout=8, check=False,
        )
        if absent_ok and result.returncode == 1 and not result.stdout and not result.stderr:
            return ""
        if result.returncode or result.stderr:
            raise ValueError("ADB could not read the app state")
        return result.stdout

    try:
        # Explicitly verify that the requested device has the release package.
        if not adb("shell", "pm", "path", PACKAGE).startswith("package:"):
            raise ValueError("release package not installed")
        input("Prima di aprire l'app, premi Invio (non forzarne l'arresto). ")
        cold = snapshot(adb)
        input("Apri l'app dall'icona e annota quante schermate vedi; premi Invio. ")
        launched = snapshot(adb)
        if not launched[0]:
            raise ValueError("app process was not observed after launch")
        print("Apertura:", "process-not-observed-before-launch" if not cold[0]
              else "already-running-before-launch")
        input("Premi Home e apri un'altra app; poi premi Invio qui. ")
        background = snapshot(adb)
        input("Torna ad AI Orchestrator dai Recenti, annota cosa vedi e premi Invio. ")
        returned = snapshot(adb)
        print("Prima del ritorno:", "app-process-observed" if background[0]
              else "app-process-not-observed")
        print("Apertura rispetto a ritorno:", classify(launched, returned))
        return 0
    except (OSError, EOFError, subprocess.TimeoutExpired, ValueError):
        print("Verifica incompleta: dispositivo, pacchetto o stato ADB non leggibile.",
              file=sys.stderr)
        return 2


class Fixtures(unittest.TestCase):
    def test_activity_record_is_package_exact_and_independent_of_task_text(self):
        dump = """  * Hist #0: ActivityRecord{abcd u0 com.aiorchestrator/.MainActivity t22}
  * Hist #1: ActivityRecord{dddd u0 com.aiorchestrator.debug/.MainActivity t22}
  * Hist #2: ActivityRecord{beef u0 com.aiorchestrator/AuthActivity t22}
  mResumedActivity: ActivityRecord{abcd u0 com.aiorchestrator/.MainActivity t22}
"""
        self.assertEqual(RECORD.findall(dump), ["abcd"])

    def test_reject_ambiguous_pid(self):
        with self.assertRaises(ValueError):
            pid("11 22")

    def test_snapshot_observes_app_activity_and_filters_commands(self):
        outputs = iter(["1234\n", "* Hist #0: ActivityRecord{abcd u0 "
                        "com.aiorchestrator/.MainActivity t22}\n", "1234\n"])
        calls = []

        def adb(*args, **kwargs):
            calls.append(args)
            return next(outputs)

        self.assertEqual(snapshot(adb), ("1234", "abcd"))
        self.assertEqual(calls, [
            ("shell", "pidof", PACKAGE),
            ("shell", "dumpsys", "activity", "-p", PACKAGE, "activities"),
            ("shell", "pidof", PACKAGE),
        ])

    def test_snapshot_rejects_race(self):
        outputs = iter(["1234\n", "", "4321\n"])
        with self.assertRaises(ValueError):
            snapshot(lambda *args, **kwargs: next(outputs))

    def test_distinguishes_the_observation_categories(self):
        start = ("11", "a")
        for after, expected in [
            (start, "same-process-and-task-record-observed"),
            (("11", "b"), "different-task-record-in-same-process-observed"),
            (("22", None), "different-process-observed"),
            (("11", None), "same-process-task-record-unconfirmed"),
            ((None, None), "insufficient-observation"),
        ]:
            with self.subTest(expected):
                self.assertEqual(classify(start, after), expected)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", help="ADB serial, only if multiple devices are connected")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        unittest.main(argv=[sys.argv[0]])
    else:
        sys.exit(run(args.serial))
