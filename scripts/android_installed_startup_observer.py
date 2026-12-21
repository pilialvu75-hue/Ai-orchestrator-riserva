#!/usr/bin/env python3
"""Read-only ADB process observation; no Activity dump or Logcat."""

import argparse
import contextlib
import io
import re
import subprocess
import sys
import unittest
from unittest import mock

PACKAGE = "com.aiorchestrator"
EXPECTED_VERSION_CODE = 505708


def pid(result):
    fields = result.split()
    if not fields:
        return None
    if len(fields) != 1 or not re.fullmatch(r"[1-9][0-9]{0,9}", fields[0]):
        raise ValueError("ambiguous app process observation")
    return fields[0]


def check_installed_version(adb, expected):
    listing = adb("shell", "pm", "list", "packages", "--show-versioncode", PACKAGE)
    rows = [line.split() for line in listing.splitlines() if line.strip()]
    exact = [row for row in rows if row[0] == f"package:{PACKAGE}"]
    if len(exact) != 1 or len(exact[0]) != 2:
        raise ValueError("could not identify the exact installed release")
    match = re.fullmatch(r"versionCode:([1-9][0-9]{0,18})", exact[0][1])
    if not match:
        raise ValueError("invalid version code")
    return int(match.group(1)) == expected


def snapshot(adb):
    return pid(adb("shell", "pidof", PACKAGE, absent_ok=True))


def classify(before, after):
    if not before or not after:
        return "insufficient-observation"
    if before != after:
        return "different-process-observed"
    return "same-process-observed"


def return_window(opened, background, returned):
    if returned is None:
        return "no-process-observed-after-return"
    if background is None:
        return "process-observed-after-background-absence"
    if background != returned:
        return "observed-pid-changed-around-return"
    if opened != background:
        return "observed-pid-changed-before-return"
    return "no-pid-change-observed"


def run(serial, expected):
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
        if not check_installed_version(adb, expected):
            print("Verifica incompleta: la build installata non corrisponde a quella attesa.",
                  file=sys.stderr)
            return 2
        print(f"Build verificata: {expected}")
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
        print("Finestra del ritorno:", return_window(launched, background, returned))
        return 0
    except (OSError, EOFError, subprocess.TimeoutExpired, ValueError):
        print("Verifica incompleta: dispositivo, pacchetto o stato ADB non leggibile.",
              file=sys.stderr)
        return 2


class Fixtures(unittest.TestCase):
    def test_release_observation_prints_only_categories(self):
        results = [
            (0, "package:com.aiorchestrator versionCode:505692", ""),
            (1, "", ""), (0, "4123", ""), (0, "4123", ""), (0, "5167", ""),
        ]
        processes = [subprocess.CompletedProcess([], rc, out, err)
                     for rc, out, err in results]
        output = io.StringIO()
        with mock.patch("subprocess.run", side_effect=processes) as shell, \
                mock.patch("builtins.input"), contextlib.redirect_stdout(output):
            self.assertEqual(run(None, 505692), 0)
        self.assertIn("different-process-observed", output.getvalue())
        self.assertIn("observed-pid-changed-around-return", output.getvalue())
        self.assertNotIn("4123", output.getvalue())
        self.assertNotIn("5167", output.getvalue())
        self.assertEqual([call.args[0][2] for call in shell.call_args_list],
                         ["pm", "pidof", "pidof", "pidof", "pidof"])

    def test_exact_package_and_version_checked(self):
        calls = []

        def adb(*args):
            calls.append(args)
            return "package:com.aiorchestrator.helper versionCode:505692\n" \
                   "package:com.aiorchestrator versionCode:505629\n"

        self.assertFalse(check_installed_version(adb, 505692))
        self.assertTrue(check_installed_version(adb, 505629))
        self.assertEqual(calls, [
            ("shell", "pm", "list", "packages", "--show-versioncode", PACKAGE),
        ] * 2)

    def test_rejects_missing_ambiguous_malformed_exact_version(self):
        for value in ("", "package:com.aiorchestrator.helper versionCode:505692",
                      "package:com.aiorchestrator versionCode:",
                      "package:com.aiorchestrator versionCode:505692\n"
                      "package:com.aiorchestrator versionCode:505692"):
            with self.subTest(value):
                with self.assertRaises(ValueError):
                    check_installed_version(lambda *args: value, 505692)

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

    def test_return_window_uses_existing_samples_without_overclaiming(self):
        for opened, background, returned, expected in (
            ("11", "11", None, "no-process-observed-after-return"),
            ("11", None, "11", "process-observed-after-background-absence"),
            ("11", "22", "33", "observed-pid-changed-around-return"),
            ("11", "22", "22", "observed-pid-changed-before-return"),
            ("11", "11", "11", "no-pid-change-observed"),
        ):
            with self.subTest(expected=expected):
                self.assertEqual(return_window(opened, background, returned), expected)

    def test_detects_pid_change(self):
        self.assertEqual(classify("11", "22"), "different-process-observed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", help="ADB serial, only if multiple devices are connected")
    parser.add_argument("--expected-version-code", type=int, default=EXPECTED_VERSION_CODE,
                        help=f"Expected installed Android build (default: {EXPECTED_VERSION_CODE})")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        unittest.main(argv=[sys.argv[0]])
    else:
        sys.exit(run(args.serial, args.expected_version_code))
