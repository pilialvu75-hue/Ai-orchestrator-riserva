#!/usr/bin/env python3
"""Isolated Cantiere proof: import a *real* Library preview with integrity checks.

This is not the certified Module Library production reader and not Flutter
auto-installation. No package is executed automatically; --probe explicitly
enables one allowlisted, synthetic Node.js smoke test in an ephemeral directory.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import stat
import tempfile
import time
import urllib.request
from pathlib import Path, PurePosixPath

LIBRARY_BASE = (
    "https://raw.githubusercontent.com/"
    "pilialvu75-hue/AI-Orchestrator-Module-Library/main"
)
INDEX_PATH = "packages/experimental-index.json"
DEVELOPMENT_INDEX_PATH = "packages/development-index.json"
INDEX_SCHEMA = "ai-orchestrator.library-experimental-index.v1"
PACKAGE_SCHEMA = "ai-orchestrator.library-module-package.v1"
ENVELOPE_SCHEMA = "ai-orchestrator.library-module-package-envelope.v1"
POLICY = "internal-isolated-evaluation-only"
ALLOWLISTED_PROBE = "release.update_manager.firstparty.mia@0.1.0"
MAX_RESPONSE = 4 * 1024 * 1024
MAX_PAYLOAD = 1024 * 1024
_SHA = re.compile(r"[a-f0-9]{64}\Z")


class PreviewError(ValueError):
    pass


def _ensure(condition: bool, message: str) -> None:
    if not condition:
        raise PreviewError(message)


def _safe_path(value: object) -> str:
    _ensure(isinstance(value, str) and value, "missing package file path")
    _ensure(len(value) <= 256 and "\\" not in value and "\x00" not in value,
            "unsafe package file path")
    path = PurePosixPath(value)
    _ensure(not path.is_absolute() and not value.startswith("~") and
            not any(part in ("", ".", "..") for part in value.split("/")) and
            ":" not in value and not any(part in (".git", "build", "node_modules")
                                        for part in path.parts),
            "unsafe package file path")
    return value


def _download_json(path: str) -> dict:
    safe = _safe_path(path)
    url = LIBRARY_BASE + "/" + safe
    req = urllib.request.Request(url, headers={"User-Agent": "aivexus-cantiere-preview/1"})
    with urllib.request.urlopen(req, timeout=20) as response:
        data = response.read(MAX_RESPONSE + 1)
    _ensure(len(data) <= MAX_RESPONSE, "Library response too large")
    result = json.loads(data)
    _ensure(isinstance(result, dict), "Library response must be an object")
    return result



_GIT_SHA = re.compile(r"[0-9a-f]{40}\Z")
MAX_GIT_OBJECT_ENTRIES = 100_000
MAX_GIT_OBJECT_DEPTH = 8
MAX_GIT_SCAN_SECONDS = 10.0


class GitLibraryReader:
    """Read only immutable objects from an explicitly selected local checkout.

    No fetch, clone, credentials, worktree reads or implicit network fallback.
    """
    def __init__(self, directory: Path, commit: str):
        _ensure(isinstance(commit, str) and _GIT_SHA.fullmatch(commit),
                "provide the full 40-character Library commit")
        self.directory = directory.resolve(strict=True)
        self.commit = commit
        _ensure(self.directory.is_dir(), "Library checkout must be a directory")
        metadata = self.directory / ".git"
        objects = metadata / "objects"
        for path in (metadata, objects):
            _ensure(path.is_dir() and not self._link(path),
                    "select a normal Library repository root (no linked worktree)")
        self.objects = objects
        self._check_objects()
        _ensure(self._git("cat-file", "-t", commit).strip() == b"commit",
                "Library object is not a commit")

    @staticmethod
    def _link(path: Path) -> bool:
        # Windows junctions/reparse points are also refused.
        info = path.lstat()
        return (stat.S_ISLNK(info.st_mode) or bool(
            getattr(info, "st_file_attributes", 0) &
            getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0)))

    def _check_objects(self) -> None:
        # Do not let a local repository redirect object reads outside the
        # explicitly selected checkout via symlinks, junctions or alternates.
        # Streaming scan avoids listing an unbounded directory in memory.
        # Fail closed on excessive entries/depth or a cooperative time budget.
        deadline = time.monotonic() + MAX_GIT_SCAN_SECONDS
        checked = 0
        pending = [(self.objects, 0)]
        try:
            while pending:
                folder, depth = pending.pop()
                _ensure(depth <= MAX_GIT_OBJECT_DEPTH and time.monotonic() <= deadline,
                        "Library Git object scan budget exceeded")
                with os.scandir(folder) as entries:
                    for entry in entries:
                        checked += 1
                        _ensure(checked <= MAX_GIT_OBJECT_ENTRIES and time.monotonic() <= deadline,
                                "Library Git object scan budget exceeded")
                        path = folder / entry.name
                        _ensure(not self._link(path), "linked Library Git object refused")
                        mode = path.lstat().st_mode
                        _ensure(stat.S_ISDIR(mode) or stat.S_ISREG(mode),
                                "nonregular Library Git object refused")
                        if folder == self.objects / "info":
                            _ensure(entry.name.casefold() not in ("alternates", "http-alternates"),
                                    "Library Git alternates refused")
                        if stat.S_ISDIR(mode):
                            pending.append((path, depth + 1))
        except OSError as exc:
            raise PreviewError("Cannot inspect local Library object directory") from exc

    def _git(self, *args: str) -> bytes:
        # Isolated temporary metadata: never load the checkout's local config,
        # refs, hooks, filters, credential helpers, remotes or promisor options.
        env = {k: v for k, v in os.environ.items()
               if k.upper() in {"PATH", "SYSTEMROOT", "WINDIR", "PATHEXT",
                                "HOME", "USERPROFILE", "TMP", "TEMP",
                                "TMPDIR", "LANG", "LC_ALL"}}
        env.update(GIT_OBJECT_DIRECTORY=str(self.objects),
                   GIT_NO_LAZY_FETCH="1", GIT_TERMINAL_PROMPT="0",
                   GIT_ALLOW_PROTOCOL="", GIT_CONFIG_NOSYSTEM="1",
                   GIT_CONFIG_GLOBAL=os.devnull)
        try:
            with tempfile.TemporaryDirectory(prefix="library-git-reader-") as temp:
                metadata = Path(temp)
                (metadata / "objects").mkdir()
                (metadata / "refs").mkdir()
                (metadata / "HEAD").write_text("ref: refs/heads/main\n", encoding="ascii")
                (metadata / "config").write_text(
                    "[core]\n\trepositoryformatversion = 0\n\tbare = true\n",
                    encoding="ascii")
                return subprocess.run(
                    ["git", "--no-replace-objects", "--literal-pathspecs",
                     "--git-dir", str(metadata), "-c", "protocol.allow=never", *args],
                    env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                    timeout=20, check=True,
                ).stdout
        except (OSError, subprocess.SubprocessError):
            raise PreviewError("Cannot read requested local Library Git object; "
                               "no network fallback") from None

    def __call__(self, path: str) -> dict:
        safe = _safe_path(path)
        # Match an ordinary blob at this exact path; symlinks/submodules and
        # ambiguous path matches are rejected rather than traversed.
        entry = self._git("ls-tree", "-z", self.commit, "--", safe)
        results = entry.rstrip(b"\0").split(b"\0")
        _ensure(len(results) == 1 and b"\t" in results[0],
                "Library file missing or ambiguous in pinned commit")
        meta, name = results[0].split(b"\t", 1)
        fields = meta.split(b" ")
        _ensure(len(fields) == 3 and fields[0] == b"100644" and
                fields[1] == b"blob" and name == safe.encode("utf-8"),
                "Library JSON must be an ordinary file at the exact path")
        sha = fields[2].decode("ascii")
        _ensure(_GIT_SHA.fullmatch(sha), "invalid Library blob identity")
        size = int(self._git("cat-file", "-s", sha).strip())
        _ensure(0 <= size <= MAX_RESPONSE, "Library response too large")
        data = self._git("cat-file", "blob", sha)
        _ensure(len(data) == size and
                hashlib.sha1(f"blob {size}\0".encode("ascii") + data).hexdigest() == sha,
                "Library Git blob digest mismatch")
        result = json.loads(data)
        _ensure(isinstance(result, dict), "Library response must be an object")
        return result


def library_reader(directory: Path | None, commit: str | None):
    """Both local parameters are mandatory together; public default is unchanged."""
    _ensure((directory is None) == (commit is None),
            "--library-dir and --library-commit must be supplied together")
    return _download_json if directory is None else GitLibraryReader(directory, commit)


def _canonical_sha256(value: object) -> str:
    raw = json.dumps(value, sort_keys=True, separators=(",", ":"),
                     ensure_ascii=False).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def verify_preview(index: dict, envelope: dict, pin: str, *, development: bool = False) -> dict[str, bytes]:
    """Check index-authorized identity, package bytes, policy and every file."""
    _ensure(index.get("schema") == INDEX_SCHEMA and
            index.get("policy") == POLICY and index.get("certified") is False,
            "not the expected experimental index")
    rows = index.get("packages")
    _ensure(isinstance(rows, list), "experimental index packages invalid")
    matches = [row for row in rows if isinstance(row, dict) and row.get("pin") == pin]
    _ensure(len(matches) == 1, "pin is not uniquely indexed for sandbox use")
    row = matches[0]
    expected_path = "packages/experimental/" + pin.replace("@", "/") + "/package.json"
    _ensure(_safe_path(row.get("path")) == expected_path and
            row.get("tier") == "sandbox_preview" and
            row.get("production_approved") is False,
            "experimental index entry is not sandbox-safe")
    expected_sha = row.get("package_sha256")
    _ensure(isinstance(expected_sha, str) and _SHA.fullmatch(expected_sha),
            "missing trusted package SHA-256")
    _ensure(envelope.get("schema") == ENVELOPE_SCHEMA and
            isinstance(envelope.get("package"), dict),
            "unsupported package envelope")
    package = envelope["package"]
    actual_sha = _canonical_sha256(package)
    _ensure(actual_sha == expected_sha == envelope.get("package_sha256"),
            "package digest mismatch")
    _ensure(package.get("schema") == PACKAGE_SCHEMA and
            package.get("pin") == pin and
            package.get("asset_id") + "@" + package.get("version") == pin,
            "package identity mismatch")
    _ensure(package.get("tier") == "sandbox_preview" and
            package.get("status") == "tested" and
            package.get("certified") is False and
            package.get("availability") == "experimental" and
            package.get("usage_policy") == POLICY and
            package.get("review", {}).get("production_approved") is False,
            "package is not restricted to sandbox evaluation")
    _ensure("linux" in package.get("targets", []), "Linux was not validated")
    requirements = package.get("requirements")
    _ensure(isinstance(requirements, list) and
            any(isinstance(r, dict) and r.get("kind") == "distributionRestriction"
                and r.get("required") is True for r in requirements),
            "missing mandatory sandbox-use restriction")
    if not development:
        _ensure(any(isinstance(r, dict) and r.get("kind") == "dependency"
                    and "Node.js" in r.get("description", "") for r in requirements),
                "Node.js runtime dependency not declared")
    integrity = package.get("integrity") or {}
    expected_payload = integrity.get("payload_sha256")
    _ensure(isinstance(expected_payload, str) and _SHA.fullmatch(expected_payload),
            "source tree digest missing")
    files = package.get("files")
    _ensure(isinstance(files, list) and 1 <= len(files) <= 64,
            "invalid preview file count")
    output: dict[str, bytes] = {}
    total = 0
    for item in files:
        _ensure(isinstance(item, dict), "invalid source file")
        target = _safe_path(item.get("target_path"))
        _safe_path(item.get("source_path"))
        _ensure(target not in output, "duplicate module file path")
        source = item.get("content")
        _ensure(isinstance(source, str), "module file content must be text")
        data = source.encode("utf-8")
        total += len(data)
        _ensure(len(data) <= MAX_PAYLOAD and total <= MAX_PAYLOAD,
                "preview source bundle exceeds limit")
        output[target] = data
    digest = hashlib.sha256()
    for target, content in sorted(output.items()):
        rel = target.encode("utf-8")
        digest.update(len(rel).to_bytes(8, "big"))
        digest.update(rel)
        digest.update(hashlib.sha256(content).digest())
    _ensure(digest.hexdigest() == expected_payload,
            "local source tree digest differs from immutable package claim")
    return output


def _write_preview(root: Path, files: dict[str, bytes]) -> None:
    for name, data in files.items():
        target = root / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)


def _run_allowlisted_probe(root: Path, pin: str) -> str:
    _ensure(pin == ALLOWLISTED_PROBE, "execution not approved for this preview pin")
    # This is a smoke test of public APIs, not an OTA deployment or privileged
    # updater. Node permissions restrict filesystem writes/process spawning.
    probe = r"""
import crypto from 'node:crypto';
import {AutoUpdateEngine, ModuleLoader} from './services/mia-ota-manager/src/otaManager.js';
const engine = new AutoUpdateEngine();
const data = Buffer.from('Cantiere isolated integration proof');
const hash = crypto.createHash('sha256').update(data).digest('hex');
if (!engine.verifyIntegrity(data, hash)) throw Error('valid digest refused');
if (engine.verifyIntegrity(Buffer.from('tampered'), hash)) throw Error('tamper accepted');
if (engine.checkUpdates('1.0.0', [{version:'1.1.0'}])?.version !== '1.1.0')
  throw Error('update comparison failed');
const loader = new ModuleLoader();
loader.loadModule({name:'cantiere-preview', version:'0.1.0', dependencies:[]});
if (!loader.modules.has('cantiere-preview')) throw Error('module load failed');
console.log('PASS: imported and executed real Library experimental Mia OTA API');
"""
    result = subprocess.run(
        ["node", "--permission", f"--allow-fs-read={root}",
         "--input-type=module", "--eval", probe],
        cwd=root,
        env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"),
             "HOME": str(root)},
        text=True, capture_output=True, timeout=20, check=False,
    )
    _ensure(result.returncode == 0,
            "sandbox Node probe failed: " + (result.stderr or result.stdout)[-700:])
    return result.stdout.strip()


def discover_development(index: dict, experimental: dict) -> list[dict]:
    """Discover independently qualified internal packages, never production grants."""
    _ensure(index.get("schema") == "aivexus.library.development-qualified-index.v1"
            and index.get("production_certified") is False
            and index.get("production_approved") is False,
            "invalid development index")
    _ensure(experimental.get("schema") == INDEX_SCHEMA
            and experimental.get("policy") == POLICY
            and experimental.get("certified") is False,
            "invalid experimental index")
    rows = index.get("packages")
    _ensure(isinstance(rows, list), "invalid development records")
    result = []
    seen = set()
    for row in rows:
        _ensure(isinstance(row, dict), "invalid development record")
        pin = row.get("pin")
        _ensure(isinstance(pin, str) and re.fullmatch(
            r"utility[.]llm_generated[.][a-z][a-z0-9_]{1,60}@[0-9]+[.][0-9]+[.][0-9]+", pin)
            and pin not in seen, "invalid or duplicate development pin")
        seen.add(pin)
        _ensure(row.get("development_qualified") is True
                and row.get("independent_export_consumer") == "PASS"
                and row.get("production_certified") is False
                and row.get("production_approved") is False,
                "missing independent development qualification")
        matches = [x for x in experimental.get("packages", [])
                   if isinstance(x, dict) and x.get("pin") == pin]
        _ensure(len(matches) == 1, "development pin absent from sandbox index")
        original = matches[0]
        digest = row.get("package_sha256")
        _ensure(isinstance(digest, str) and _SHA.fullmatch(digest)
                and digest == original.get("package_sha256")
                and row.get("path") == original.get("path")
                and original.get("tier") == "sandbox_preview"
                and original.get("production_approved") is False
                and _safe_path(row.get("path")) ==
                    "packages/experimental/" + pin.replace("@", "/") + "/package.json",
                "development record disagrees with sandbox index")
        result.append({"pin": pin, "path": row["path"], "package_sha256": digest,
                       "scope": "internal-isolated-evaluation-only",
                       "production_approved": False})
    return sorted(result, key=lambda row: row["pin"])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pin", default=ALLOWLISTED_PROBE)
    parser.add_argument("--probe", action="store_true",
                        help="execute allowlisted public API smoke in temporary sandbox")
    parser.add_argument("--list-development", action="store_true",
                        help="discover qualified internal candidates without executing code")
    parser.add_argument("--development-source", action="store_true",
                        help="return verified internal source as JSON, without execution")
    parser.add_argument("--library-dir", type=Path, help="already-authorized local Library checkout")
    parser.add_argument("--library-commit", help="full immutable local Library commit SHA")
    args = parser.parse_args()
    try:
        read_json = library_reader(args.library_dir, args.library_commit)
        index = read_json(INDEX_PATH)
        if args.list_development:
            print(json.dumps(discover_development(read_json(DEVELOPMENT_INDEX_PATH), index), indent=2))
            return 0
        if args.development_source:
            _ensure(not args.probe, "development source cannot execute probes")
            qualified = discover_development(read_json(DEVELOPMENT_INDEX_PATH), index)
            item = next((x for x in qualified if x["pin"] == args.pin), None)
            _ensure(item is not None, "module not qualified for internal development")
            envelope = read_json(item["path"])
            files = verify_preview(index, envelope, args.pin, development=True)
            print(json.dumps({"pin": args.pin, "scope": item["scope"],
                              "package_sha256": item["package_sha256"],
                              "production_approved": False,
                              "files": {k: v.decode("utf-8") for k, v in files.items()}}))
            return 0
        item = next((x for x in index.get("packages", []) if x.get("pin") == args.pin), None)
        _ensure(item is not None, "module pin not in experimental index")
        package = read_json(_safe_path(item.get("path")))
        files = verify_preview(index, package, args.pin)
        print(f"VERIFIED: {args.pin} ({len(files)} real source files)")
        with tempfile.TemporaryDirectory(prefix="aivexus-library-preview-") as temp:
            root = Path(temp)
            _write_preview(root, files)
            if args.probe:
                print(_run_allowlisted_probe(root, args.pin))
        print("PASS: ephemeral preview cleaned; nothing installed in Flutter")
        return 0
    except (PreviewError, OSError, ValueError, subprocess.TimeoutExpired) as exc:
        print(f"FAIL: {exc}")
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
