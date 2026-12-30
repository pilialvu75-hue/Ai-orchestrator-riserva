"""Offline local Git Library read, never a production grant."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tool"))
from cantiere_library_sandbox_preview import (  # noqa: E402
    GitLibraryReader, PreviewError, MAX_RESPONSE, library_reader, _download_json,
)


def git(repo, *args):
    return subprocess.check_output(
        ["git", "-C", str(repo), *args], stderr=subprocess.DEVNULL,
    ).decode().strip()


class LocalLibraryReaderTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / "library"
        self.repo.mkdir()
        git(self.repo, "init", "-q")
        git(self.repo, "config", "user.name", "Offline fixture")
        git(self.repo, "config", "user.email", "fixture@example.test")
        (self.repo / "packages").mkdir()
        (self.repo / "packages/index.json").write_text('{"value":1}', encoding="utf-8")
        (self.repo / "packages/big.json").write_bytes(b" " * (MAX_RESPONSE + 1))
        (self.repo / "packages/array.json").write_text("[]", encoding="utf-8")
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-qm", "Fixture")
        self.commit = git(self.repo, "rev-parse", "HEAD")

    def test_explicit_and_public_defaults(self):
        self.assertIs(library_reader(None, None), _download_json)
        for directory, commit in ((self.repo, None), (None, self.commit)):
            with self.assertRaisesRegex(PreviewError, "must be supplied together"):
                library_reader(directory, commit)

    def test_pinned_committed_blob_not_dirty_or_latest(self):
        reader = GitLibraryReader(self.repo, self.commit)
        (self.repo / "packages/index.json").write_text('{"value":2}', encoding="utf-8")
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-qm", "New dirty predecessor")
        (self.repo / "packages/index.json").write_text('{"value":3}', encoding="utf-8")
        self.assertEqual(reader("packages/index.json"), {"value":1})
        latest = GitLibraryReader(self.repo, git(self.repo, "rev-parse", "HEAD"))
        self.assertEqual(latest("packages/index.json"), {"value":2})

    def test_invalid_ref_and_not_repository_root(self):
        for ref in ("main", self.commit[:7], "0" * 40, "../HEAD", "--help",
                    git(self.repo, "rev-parse", "HEAD:packages/index.json")):
            with self.subTest(ref=ref), self.assertRaises(PreviewError):
                GitLibraryReader(self.repo, ref)
        with self.assertRaisesRegex(PreviewError, "repository root"):
            GitLibraryReader(self.repo / "packages", self.commit)

    def test_unsafe_missing_oversize_or_nonobject(self):
        reader = GitLibraryReader(self.repo, self.commit)
        for path in ("../index.json", "/tmp/file.json", "packages//index.json",
                     "packages/../index.json", "packages/:index.json",
                     "packages/missing.json", "packages", "packages/big.json",
                     "packages/array.json"):
            with self.subTest(path=path), self.assertRaises(PreviewError):
                reader(path)

    def test_symlink_blob_is_not_a_json_file(self):
        # Create a Git symlink *object* directly; no host symlink privilege needed.
        blob = subprocess.check_output(["git", "-C", str(self.repo), "hash-object",
            "-w", "--stdin"], input=b'{"value":99}').decode().strip()
        git(self.repo, "update-index", "--add", "--cacheinfo",
            f"120000,{blob},packages/link.json")
        git(self.repo, "commit", "-qm", "Symlink")
        reader = GitLibraryReader(self.repo, git(self.repo, "rev-parse", "HEAD"))
        with self.assertRaisesRegex(PreviewError, "ordinary file"):
            reader("packages/link.json")

    def test_environment_git_overrides_and_tokens_not_forwarded(self):
        seen = []
        real_run = subprocess.run
        def wrapped(*args, **kwargs):
            env = kwargs["env"]
            seen.append(env)
            self.assertNotIn("GIT_DIR", env)
            self.assertEqual(env["GIT_OBJECT_DIRECTORY"], str(self.repo / ".git/objects"))
            self.assertNotIn("GH_TOKEN", env)
            self.assertNotIn("GITHUB_TOKEN", env)
            self.assertEqual(env["GIT_ALLOW_PROTOCOL"], "")
            self.assertEqual(env["GIT_NO_LAZY_FETCH"], "1")
            return real_run(*args, **kwargs)
        with patch.dict(os.environ, {"GIT_DIR": "bad", "GIT_OBJECT_DIRECTORY": "foreign", "GH_TOKEN":"synthetic",
                                    "GITHUB_TOKEN":"synthetic"}), \
                patch("cantiere_library_sandbox_preview.subprocess.run", wrapped):
            result = GitLibraryReader(self.repo, self.commit)("packages/index.json")
        self.assertEqual(result, {"value":1})
        self.assertTrue(seen)

    def test_object_replacement_disabled(self):
        original = git(self.repo, "rev-parse", "HEAD:packages/index.json")
        replacement = subprocess.check_output(["git", "-C", str(self.repo), "hash-object",
            "-w", "--stdin"], input=b'{"value":99}').decode().strip()
        git(self.repo, "replace", original, replacement)
        self.assertEqual(GitLibraryReader(self.repo, self.commit)("packages/index.json"),
                         {"value":1})

    def test_ignores_local_config_even_if_invalid(self):
        # A normal git read from this checkout now fails. Our object reader
        # supplies independent bare metadata and never reads this config.
        (self.repo / ".git/config").write_text("[invalid config\n", encoding="utf-8")
        with self.assertRaises(subprocess.CalledProcessError):
            git(self.repo, "cat-file", "-t", self.commit)
        self.assertEqual(GitLibraryReader(self.repo, self.commit)("packages/index.json"),
                         {"value":1})

    def test_alternates_and_linked_worktree_rejected(self):
        worktree = self.root / "linked"
        git(self.repo, "worktree", "add", "--detach", str(worktree), self.commit)
        with self.assertRaisesRegex(PreviewError, "linked worktree"):
            GitLibraryReader(worktree, self.commit)
        info = self.repo / ".git/objects/info"
        (info / "alternates").write_text(str(self.root / "other"), encoding="utf-8")
        with self.assertRaisesRegex(PreviewError, "alternates refused"):
            GitLibraryReader(self.repo, self.commit)

    @unittest.skipIf(os.name == "nt", "symlink creation may require Windows privilege")
    def test_link_inside_object_directory_refused(self):
        link = self.repo / ".git/objects/link"
        link.symlink_to(self.root, target_is_directory=True)
        with self.assertRaisesRegex(PreviewError, "linked Library Git object"):
            GitLibraryReader(self.repo, self.commit)

    def test_scan_entry_depth_and_time_budgets_fail_closed(self):
        for name, value in (("MAX_GIT_OBJECT_ENTRIES", 1),
                            ("MAX_GIT_OBJECT_DEPTH", 0),
                            ("MAX_GIT_SCAN_SECONDS", -1.0)):
            with self.subTest(budget=name), \
                 patch("cantiere_library_sandbox_preview." + name, value), \
                 self.assertRaisesRegex(PreviewError, "scan budget exceeded"):
                GitLibraryReader(self.repo, self.commit)

    def test_case_variant_alternate_file_rejected(self):
        (self.repo / ".git/objects/info/Alternates").write_text("outside", encoding="utf-8")
        with self.assertRaisesRegex(PreviewError, "alternates refused"):
            GitLibraryReader(self.repo, self.commit)


if __name__ == "__main__":
    unittest.main()
