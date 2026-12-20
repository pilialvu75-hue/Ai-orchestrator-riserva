#!/usr/bin/env python3
"""Read-only ADB process observation; no Activity dump or Logcat."""

import argparse
import re
import subprocess
import sys
import unittest

PACKAGE = "com.aiorchestrator"


def pid(result):
    fields = result.split()
    if not fields:
        return None
    if len(fields) != 1 or not re.fullmatch(r"[1-9][0-9]{0,9}", fields[0]):
        raise ValueError("ambiguous app process observation")
    return fields[0]


def snapshot(adb):
    return pid(adb("shell", "pidof", PACKAGE, absent_ok=True))


def classify(before, after):
    if not before or not after:
        return "insufficient-observation"
    if before != after:
        return "different-process-observed"
    return "same-process-observed"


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
        if not launched:
            raise ValueError("app process was not observed after launch")
        print("Apertura:", "process-not-observed-before-launch" if not cold
              else "already-running-before-launch")
        input("Premi Home e apri un'altra app; poi premi Invio qui. ")
        background = snapshot(adb)
        input("Torna ad AI Orchestrator dai Recenti, annota cosa vedi e premi Invio. ")
        returned = snapshot(adb)
        print("Prima del ritorno:", "app-process-observed" if background
              else "app-process-not-observed")
        print("Apertura rispetto a ritorno:", classify(launched, returned))
        return 0
    except (OSError, EOFError, subprocess.TimeoutExpired, ValueError):
        print("Verifica incompleta: dispositivo, pacchetto o stato ADB non leggibile.",
              file=sys.stderr)
        return 2


class Fixtures(unittest.TestCase):
    def test_reject_ambiguous_pid(self):
        for value in ("11 22", "0", "PID=11"):
            with self.subTest(value):
                with self.assertRaises(ValueError):
                    pid(value)

    def test_no_running_process_is_not_an_error(self):
        self.assertIsNone(pid(""))

    def test_only_asks_for_exact_app_process(self):
        calls = []

        def adb(*args, **kwargs):
            calls.append((args, kwargs))
            return "1234\n"

        self.assertEqual(snapshot(adb), "1234")
        self.assertEqual(calls, [
            (("shell", "pidof", PACKAGE), {"absent_ok": True}),
        ])

    def test_incomplete_or_same_pid_cannot_prove_recreation(self):
        for before, after, expected in [
            ("11", "11", "same-process-observed"),
            ("11", None, "insufficient-observation"),
            (None, "22", "insufficient-observation"),
            (None, None, "insufficient-observation"),
        ]:
            with self.subTest(before=before, after=after):
                self.assertEqual(classify(before, after), expected)

    def test_detects_pid_change(self):
        self.assertEqual(classify("11", "22"), "different-process-observed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", help="ADB serial, only if multiple devices are connected")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        unittest.main(argv=[sys.argv[0]])
    else:
        sys.exit(run(args.serial))
