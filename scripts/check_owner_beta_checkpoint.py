#!/usr/bin/env python3
"""Offline security regression gate for owner-triggered beta checkpoints.

Production releases still require Build & Release APK's workflow_dispatch
with release_channel=beta, stable is never dispatched automatically.
An explicitly labeled checkpoint PR merged by the repository owner may
also authorize the beta after source CI passes.
A public issue/comment cannot cause deployment unless both the issue and
comment are owned by the actual repository owner, and the pinned issue
number and exact current source SHA match.
"""
from pathlib import Path
import re
import sys


def validate(source: str) -> list[str]:
    problems: list[str] = []
    required = [
        "  issue_comment:",
        "    types: [created]",
        "  pull_request:",
        "types: [opened, reopened, synchronize, closed]",
        "github.event.action == 'closed'",
        "github.event.pull_request.merged == true",
        "github.event.pull_request.base.ref == 'main'",
        "github.event.pull_request.user.login == github.repository_owner",
        "contains(github.event.pull_request.title, '[beta-checkpoint]')",
        "'.pull_request.merge_commit_sha // \"\"'",
        "github.event.issue.number == 1008",
        "github.event.issue.pull_request == null",
        "github.event.issue.state == 'open'",
        "github.actor == github.repository_owner",
        "github.event.issue.user.login == github.repository_owner",
        "github.event.comment.user.login == github.repository_owner",
        "startsWith(github.event.comment.body, '/aivexus beta-checkpoint ')",
        "startsWith(github.event.comment.body, '/aivexus hybrid-beta-checkpoint ')",
        "hybrid_consent_beta='true'",
        "requested_type=",
        "if [[ \"$requested_type\" == 'hybrid-beta-checkpoint' ]]",
        "-f hybrid_consent_beta=\"$hybrid_consent_beta\"",
        "-f android_computer_use_qa=true",
        '-f owner_checkpoint_run_id="$GITHUB_RUN_ID"',
        "github.event_name == 'issue_comment'",
        "github.event_name == 'pull_request'",
        "  actions: write",
        "  contents: read",
        "  cancel-in-progress: false",
        "([0-9a-f]{40})$",
        "main_sha=",
        '[[ "$sha" != "$main_sha" ]]',
        '"Assistant Shared Tests"',
        '"Web Cantiere Build"',
        '"Build Linux Desktop"',
        '"Build Windows Desktop"',
        '"Build macOS Desktop"',
        '(.conclusion // "pending")',
        'github.event_name ==',
        'gh workflow run build.yml --repo \"$GITHUB_REPOSITORY\" --ref main -f release_channel=beta -f hybrid_consent_beta=\"$hybrid_consent_beta\"',
        'gh api -X GET "repos/$GITHUB_REPOSITORY/actions/runs"',
        "-f head_sha=\"$sha\" -f event=push",
        "-f head_sha=\"$sha\" -f event=workflow_dispatch",
        '"$GITHUB_EVENT_PATH"',
    ]
    for marker in required:
        if marker not in source:
            problems.append(f"Missing owner beta checkpoint gate: {marker}")
    if re.search(r"(?m)^  push:", source):
        problems.append("Comment dispatcher must not activate on arbitrary push")
    if re.search(r"gh workflow run[^\n]*release_channel=stable\b", source):
        problems.append("Stable release must remain an explicitly manual channel")
    if "gh workflow run build.yml --repo \"$GITHUB_REPOSITORY\" --ref main -f release_channel=beta -f hybrid_consent_beta=\"$hybrid_consent_beta\"" not in source:
        problems.append("No authorized beta dispatch")
    if not re.search(r"(?m)^  authorize-and-dispatch:\s*$", source):
        problems.append("Missing owner-gated dispatch job")
    if not re.search(r"(?m)^  contract:\s*$", source):
        problems.append("Missing PR-only verification job")
    # Exactly four dispatches are permitted in the owner-authorized,
    # CI-gated checkpoint: Android beta first, then all desktop publishers
    # from the same successful Android workflow_dispatch run ID.
    dispatches = re.findall(r'gh workflow run ([\w.-]+\.yml)\b', source)
    if sorted(dispatches) != [
        "build.yml",
        "linux-release-publish.yml",
        "macos-release-publish.yml",
        "windows-release-publish.yml",
    ]:
        problems.append("Only authorized Android and provenanced desktop dispatches allowed")
    for marker in (
        'release_state" == "success"',
        'main changed during Android release',
        'windows-release-publish.yml',
        'macos-release-publish.yml',
        'linux-release-publish.yml',
        '-f android_run_id="$release_run_id"',
    ):
        if marker not in source:
            problems.append(f"Missing verified desktop publisher handoff: {marker}")
    # Retry must preserve the duplicate guard and never correlate the new
    # dispatch to a previous failed run.
    for marker in (
        '.total_count <= 100',
        '.status != "completed"',
        '.conclusion != "failure" and .conclusion != "cancelled"',
        'prior_run_id=',
        '.id > $prior',
        'Existing release targets this SHA',
        'Existing release tag resolves to this SHA',
        'Cannot resolve existing beta tag',
    ):
        if marker not in source:
            problems.append(f"Missing retry safety gate: {marker}")
    return problems


def main() -> int:
    path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(
        ".github/workflows/owner-beta-checkpoint.yml"
    )
    errors = validate(path.read_text(encoding="utf-8"))
    for error in errors:
        print(f"::error::{error}")
    if errors:
        return 1
    print("Owner-only issue command -> CI-gated manual-beta workflow dispatch: OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
