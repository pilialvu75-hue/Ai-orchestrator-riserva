"""Regression contract for official coordinated Windows signing."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]

class CoordinatedWindowsSigningTest(unittest.TestCase):
    def setUp(self):
        self.w = (ROOT / ".github/workflows/windows-release-publish.yml").read_text()
        self.i = (ROOT / "windows/installer/ai_orchestrator.iss").read_text()
        self.s = (ROOT / "tool/windows_trusted_signing.ps1").read_text()

    def test_prepare_before_build(self):
        self.assertLess(self.w.index("-Mode Prepare"), self.w.index("Build coordinated Windows release"))
        self.assertIn("AIVEXUS_WINDOWS_SIGNING_PFX_B64", self.w)
        self.assertIn("AIVEXUS_WINDOWS_SIGNING_PFX_PASSWORD", self.w)
        self.assertIn("refusing to publish an unsigned Windows beta", self.s)
        self.assertIn("X509Chain", self.s)

    def test_complete_payload_and_inno(self):
        self.assertLess(self.w.index("Prepare Windows release payload"), self.w.index("-Mode Bundle"))
        self.assertLess(self.w.index("-Mode Bundle"), self.w.index("Build versioned Windows Setup.exe"))
        self.assertIn("-Mode Sign -FilePath", self.w)
        self.assertIn("#define AivexusTrustedSignedBuild 1", self.w)
        self.assertIn("/Saivexus_ci=", self.w)
        self.assertIn("SignTool=aivexus_ci", self.i)
        self.assertIn("SignedUninstaller=yes", self.i)

    def test_verified_signature_before_hash_and_publish(self):
        self.assertLess(self.w.index("-Mode Verify -FilePath $setupPath"), self.w.index("Get-FileHash -Path $setupPath"))
        self.assertLess(self.w.index("Get-FileHash -Path $setupPath"), self.w.index("gh release upload"))
        self.assertIn("Published Windows installer digest does not match verified build", self.w)
        self.assertIn("Refusing unsigned Windows release", self.w)
        self.assertIn("Erase ephemeral signing certificate", self.w)
        self.assertIn("if: always()", self.w)

    def test_only_legacy_exception(self):
        self.assertIn(r"$required = $tag -notmatch '^v1\.0\.16-dev\+[0-9]+$'", self.w)
        self.assertIn("#define AivexusWin81UnsignedQABuild 1", self.w)
        self.assertIn("OnlyBelowVersion=10.0", self.i)

if __name__ == "__main__":
    unittest.main()
