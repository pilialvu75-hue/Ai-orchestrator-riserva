# Local benchmark quality comparison

The existing privacy-projected benchmark JSONL events are the input to
`python3 scripts/compare_local_benchmark_quality.py baseline.jsonl candidate.jsonl`.
Select one full run per file, from LOCAL_MODEL_BENCH_BEGIN through
LOCAL_MODEL_BENCH_END; unrelated JSONL event records are ignored. Use the same
physical device, model files/quantization, runtime profile, case order and
test configuration. The tool verifies manifest order, case identity and order, and
rubric maxima, but cannot independently establish device, model weight
hashes, sampling configuration beyond the manifest, or environmental parity.
A decrease in any case score or increase in forbidden hits is a regression
even if another case improves. Incomplete, skipped, critical-memory and
inconsistent runs are invalid rather than successful. A run containing only
unscored cases cannot qualify as a quality pass. Exit code 0 = pass,
1 = regression, 2 = invalid/incomparable. The result is a limited deterministic
comparison, not proof of general intelligence, accuracy or absence of
hallucinations. No additional inference, network request, package or
third-party evaluator is required. The output excludes response text and
only exposes validated identifiers and numeric scores.

Inspiration: https://www.promptfoo.dev/docs/configuration/expected-outputs/deterministic/
(original Python implementation using AIVEXUS's existing diagnostics).

The arithmetic-only case IDs `arithmetic_exact_v2` and
`quality_instruction_arithmetic_exact_v2` replace the old substring-scored
cases. Each accepts only the expected complete normalized answer, so a wrong
number containing the expected digits cannot receive points. Re-run a fresh
baseline after this change: the comparator rejects legacy case identities as
incomparable. This corrects the measurement rubric, not model accuracy.
