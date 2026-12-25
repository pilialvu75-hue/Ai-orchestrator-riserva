#!/usr/bin/env python3
"""Read only pinned public Craft evidence with bounded, safe HTTP diagnostics."""

import argparse
import email.utils
import pathlib
import re
import subprocess
import tempfile

URLS = {
    "metadata": "https://api.github.com/repos/storytold/craft-anything/releases/tags/v0.6.1",
    "asset": "https://github.com/storytold/craft-anything/releases/download/v0.6.1/craft-anything-0.6.1-linux-x86_64.deb",
}
HEADER_NAMES = (b"retry-after", b"x-ratelimit-remaining", b"x-ratelimit-reset")
MAX_HEADER_BYTES = 1024 * 1024


def _safe_value(name, value):
    if re.fullmatch(rb"[0-9]{1,12}", value):
        return value.decode("ascii")
    # Retry-After also permits an HTTP date. Log only the parsed timestamp,
    # never the remote string (including malformed dates or injected markup).
    if name == b"retry-after" and re.fullmatch(
        rb"[A-Z][a-z]{2}, [0-9]{2} [A-Z][a-z]{2} [0-9]{4} [0-9]{2}:[0-9]{2}:[0-9]{2} GMT", value
    ):
        try:
            return f"epoch:{int(email.utils.parsedate_to_datetime(value.decode('ascii')).timestamp())}"
        except (ValueError, OverflowError, TypeError):
            pass
    return "unknown"


def safe_headers(raw, status):
    """Only take allowlisted values from the final matching response block."""
    current_status = None
    values = {}
    for line in raw.splitlines():
        match = re.match(rb"^HTTP/[0-9.]+ ([0-9]{3})(?: |$)", line)
        if match:
            current_status = match.group(1).decode("ascii")
            values = {}
        elif b":" in line:
            name, value = line.split(b":", 1)
            name = name.lower()
            if name in HEADER_NAMES:
                # Duplicate header values are ambiguous.
                values[name] = "unknown" if name in values else _safe_value(name, value.strip())
    if current_status != status or status == "000":
        values = {}
    return {key.decode("ascii"): values.get(key, "unknown") for key in HEADER_NAMES}


def curl_command(stage, output, headers):
    command = [
        "curl", "--disable", "--fail", "--silent", "--show-error", "--retry", "3",
        "--max-time", "60" if stage == "metadata" else "180",
        "--proto", "=https",
    ]
    if stage == "asset":
        command += ["--location", "--max-filesize", "120000000", "--proto-redir", "=https"]
    command += ["--dump-header", str(headers), "--write-out", "%{http_code}",
                "--output", str(output), URLS[stage]]
    return command


def fetch(stage, output):
    with tempfile.TemporaryDirectory(prefix="craft-http-") as directory:
        headers = pathlib.Path(directory) / "headers"
        try:
            result = subprocess.run(curl_command(stage, output, headers), capture_output=True, check=False)
        except OSError:
            print(f"[CRAFT_EVIDENCE_HTTP] stage={stage} status=unknown curl_exit=unavailable")
            return 1
        status_bytes = result.stdout.strip()
        status = status_bytes.decode("ascii") if re.fullmatch(rb"[0-9]{3}", status_bytes) else "unknown"
        try:
            with headers.open("rb") as stream:
                raw = stream.read(MAX_HEADER_BYTES + 1)
            safe = safe_headers(raw if len(raw) <= MAX_HEADER_BYTES else b"", status)
        except OSError:
            safe = safe_headers(b"", status)
        print(f"[CRAFT_EVIDENCE_HTTP] stage={stage} status={status} curl_exit={result.returncode} "
              + " ".join(f"{key}={value}" for key, value in safe.items()), flush=True)
        # Keep the existing curl failure gate, and reject any non-200 response
        # rather than permitting a redirect page or partial evidence.
        return result.returncode or (0 if status == "200" else 1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=URLS)
    parser.add_argument("output", type=pathlib.Path)
    args = parser.parse_args()
    return fetch(args.stage, args.output)


if __name__ == "__main__":
    raise SystemExit(main())
