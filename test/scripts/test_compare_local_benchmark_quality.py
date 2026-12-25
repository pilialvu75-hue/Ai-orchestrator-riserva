import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from scripts.compare_local_benchmark_quality import InvalidBenchmark, compare, read_run


def run(score=2, forbidden=0, maximum=2, *, status="success", case="arithmetic",
        extra=(), temperature=0.5):
    events = [
        {"event": "LOCAL_MODEL_BENCH_BEGIN", "models": ["qwen"],
         "catalogs": ["qwen-q4"], "cases": 1, "max_tokens": 96,
         "temperature": temperature},
        {"event": "LOCAL_MODEL_BENCH_CASE", "model": "qwen",
         "catalog": "qwen-q4", "case": case, "score": score,
         "max_score": maximum, "forbidden_hits": forbidden,
         "start_pressure": "normal", "end_pressure": "normal",
         "response": "PRIVATE TEXT MUST NOT LEAVE INPUT"},
        *extra,
        {"event": "LOCAL_MODEL_BENCH_MODEL_END", "model": "qwen",
         "catalog": "qwen-q4", "score": score, "max_score": maximum},
        {"event": "LOCAL_MODEL_BENCH_END", "status": status, "models": 1,
         "failures": 0, "skips": 0},
    ]
    return [json.dumps(event) for event in events]


class CompareLocalBenchmarkQualityTest(unittest.TestCase):
    def test_equal_or_improved_score(self):
        result = compare(read_run(run(score=1)), read_run(run()))
        self.assertEqual(result, {"status": "pass", "compared_cases": 1,
                                  "scored_cases": 1, "regressions": []})

    def test_decreased_score_or_new_forbidden_phrase(self):
        for score, forbidden in [(1, 0), (2, 1)]:
            result = compare(read_run(run()), read_run(run(score, forbidden)))
            self.assertEqual(result["status"], "regression")
            self.assertEqual(result["regressions"][0]["case"], "arithmetic")
            self.assertNotIn("PRIVATE", json.dumps(result))

    def test_rejects_missing_end_duplicate_and_partial(self):
        good = run()
        for bad in (good[:-1], good + good, run(status="partial"),
                    good[:2] + [good[1]] + good[2:]):
            with self.assertRaises(InvalidBenchmark):
                read_run(bad)

    def test_rejects_changed_case_or_config_or_rubric(self):
        for bad in (run(case="different"), run(temperature=0),
                    run(maximum=3)):
            with self.assertRaises(InvalidBenchmark):
                compare(read_run(run()), read_run(bad))

    def test_v2_arithmetic_baseline_is_not_compared_with_substring_rubric(self):
        for old, new in [
            ("arithmetic", "arithmetic_exact_v2"),
            ("quality_instruction_arithmetic", "quality_instruction_arithmetic_exact_v2"),
        ]:
            legacy = read_run(run(score=1, maximum=1, case=old))
            strict = read_run(run(score=1, maximum=1, case=new))
            with self.assertRaises(InvalidBenchmark):
                compare(legacy, strict)
            self.assertEqual(compare(strict, strict)["status"], "pass")

    def test_rejects_invalid_score_and_missing_case(self):
        for bad in (run(score=3), run()[:1] + run()[2:]):
            with self.assertRaises(InvalidBenchmark):
                read_run(bad)

    def test_unscored_only_is_not_a_quality_pass(self):
        with self.assertRaises(InvalidBenchmark):
            compare(read_run(run(score=0, maximum=0)),
                    read_run(run(score=0, maximum=0)))

    def test_reordered_cases_are_incomparable(self):
        events = [json.loads(line) for line in run()]
        events[0]["cases"] = 2
        second = dict(events[1], case="context")
        events[2]["score"] = events[2]["max_score"] = 4
        events.insert(2, second)
        baseline = read_run(map(json.dumps, events))
        events[1], events[2] = events[2], events[1]
        candidate = read_run(map(json.dumps, events))
        with self.assertRaises(InvalidBenchmark):
            compare(baseline, candidate)

    def test_cli_exit_codes_and_private_input_not_echoed(self):
        script = Path(__file__).resolve().parents[2] / "scripts" / "compare_local_benchmark_quality.py"
        with tempfile.TemporaryDirectory() as directory:
            baseline = Path(directory) / "baseline.jsonl"
            candidate = Path(directory) / "candidate.jsonl"
            baseline.write_text("\n".join(run()), encoding="utf-8")
            for rows, expected in ((run(), 0), (run(score=1), 1),
                                   (run()[:-1], 2)):
                candidate.write_text("\n".join(rows), encoding="utf-8")
                result = subprocess.run(
                    [sys.executable, str(script), str(baseline), str(candidate)],
                    capture_output=True, text=True, check=False,
                )
                self.assertEqual(result.returncode, expected, result.stderr)
                self.assertNotIn("PRIVATE", result.stdout + result.stderr)
                self.assertIn("status", json.loads(result.stdout))

    def test_rejects_critical_memory_and_invalid_identifier(self):
        bad = run()
        event = json.loads(bad[1])
        event["end_pressure"] = "critical"
        bad[1] = json.dumps(event)
        with self.assertRaises(InvalidBenchmark):
            read_run(bad)
        with self.assertRaises(InvalidBenchmark):
            read_run(run(case="arbitrary private text"))


if __name__ == "__main__":
    unittest.main()
