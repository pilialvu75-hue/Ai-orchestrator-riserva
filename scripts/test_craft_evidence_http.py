import contextlib
import io
import pathlib
import subprocess
import unittest
from unittest.mock import mock_open, patch

import craft_evidence_http as http


class CraftEvidenceHttpTest(unittest.TestCase):
    def test_final_response_only(self):
        raw = (b"HTTP/1.1 200 Connection established\r\n\r\n"
               b"HTTP/2 302\r\nRetry-After: 80\r\nLocation: https://example.invalid/private\r\n\r\n"
               b"HTTP/2 403\r\nRetry-After: 20\r\nX-RateLimit-Remaining: 0\r\n"
               b"X-RateLimit-Reset: 1798222000\r\n\r\n")
        self.assertEqual(http.safe_headers(raw, "403"), {
            "retry-after": "20", "x-ratelimit-remaining": "0", "x-ratelimit-reset": "1798222000"
        })
        self.assertEqual(set(http.safe_headers(raw, "000").values()), {"unknown"})

    def test_untrusted_and_duplicate_values_never_logged(self):
        raw = (b"HTTP/2 403\r\nRetry-After: arbitrary private string\r\n"
               b"X-RateLimit-Remaining: 0\r\nX-RateLimit-Remaining: 5\r\n"
               b"X-RateLimit-Reset: 123abc\r\nSet-Cookie: sensitive\r\n\r\n")
        self.assertEqual(set(http.safe_headers(raw, "403").values()), {"unknown"})
        date = b"HTTP/2 429\r\nRetry-After: Fri, 25 Dec 2026 18:00:00 GMT\r\n\r\n"
        self.assertRegex(http.safe_headers(date, "429")["retry-after"], r"^epoch:[0-9]+$")

    def test_fixed_urls_preserve_https_retries_and_limits(self):
        metadata = http.curl_command("metadata", "metadata.json", "headers")
        asset = http.curl_command("asset", "asset.deb", "headers")
        self.assertEqual(metadata[-1], http.URLS["metadata"])
        self.assertEqual(asset[-1], http.URLS["asset"])
        self.assertNotIn("--location", metadata)
        self.assertIn("--location", asset)
        self.assertEqual(asset[asset.index("--proto-redir") + 1], "=https")
        self.assertEqual(asset[asset.index("--max-filesize") + 1], "120000000")
        for command in (metadata, asset):
            self.assertEqual(command[:2], ["curl", "--disable"])
            self.assertIn("--fail", command)
            self.assertEqual(command[command.index("--retry") + 1], "3")
            self.assertEqual(command[command.index("--proto") + 1], "=https")
            self.assertNotIn("--header", command)
            self.assertNotIn("--user", command)

    @patch.object(http.tempfile, "TemporaryDirectory")
    @patch.object(pathlib.Path, "open", new_callable=mock_open)
    @patch.object(http.subprocess, "run")
    def test_exit_and_safe_log_keep_failure_gate(self, run, opened, temporary):
        temporary.return_value.__enter__.return_value = "/fixture"
        for code, status, expected in ((22,b"403",22),(0,b"302",1),(0,b"206",1),(0,b"200",0),(7,b"000",7)):
            with self.subTest(code=code, status=status):
                opened.return_value.read.return_value = b"HTTP/2 " + status + b"\r\nRetry-After: 30\r\nX-Untrusted: do not log\r\n"
                run.return_value = subprocess.CompletedProcess([], code, status, b"private stderr")
                log = io.StringIO()
                with contextlib.redirect_stdout(log):
                    self.assertEqual(http.fetch("metadata", pathlib.Path("release.json")), expected)
                self.assertIn(f"stage=metadata status={status.decode()} curl_exit={code}", log.getvalue())
                self.assertNotIn("do not log", log.getvalue())
                self.assertNotIn("private stderr", log.getvalue())


if __name__ == "__main__":
    unittest.main()
