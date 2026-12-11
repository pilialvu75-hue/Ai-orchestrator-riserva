"""Static release safety contracts: Windows beta requires an explicit owner request.

These tests are intentionally stdlib-only so pull-request CI can verify the
manifest/updater integration contract without building an installer.
"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/windows-computer-use-beta.yml"
UPDATER = ROOT / "lib/core/system/update/update_checker.dart"
CHANNEL = ROOT / "lib/core/system/update/release_channel.dart"
INSTALLER = ROOT / "windows/installer/ai_orchestrator.iss"
TRUSTED_SIGNING = ROOT / "tool/windows_trusted_signing.ps1"


class ComputerUseWindowsBetaContractTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workflow = WORKFLOW.read_text(encoding="utf-8")
        cls.updater = UPDATER.read_text(encoding="utf-8")
        cls.channel = CHANNEL.read_text(encoding="utf-8")
        cls.installer = INSTALLER.read_text(encoding="utf-8")
        cls.signer = TRUSTED_SIGNING.read_text(encoding="utf-8")

    def test_owner_opt_in_and_reviewed_main_release_only(self):
        w = self.workflow
        self.assertIn("workflow_dispatch:", w)
        self.assertIn("github.event_name == 'workflow_dispatch'", w)
        self.assertIn("github.ref == 'refs/heads/main'", w)
        self.assertIn("github.actor == 'pilialvu75-hue'", w)
        self.assertNotIn("confirm_public_beta:", w)
        self.assertNotIn("YES_PUBLISH_WINDOWS_BETA", w)
        self.assertIn("if: github.event_name == 'pull_request'", w)
        self.assertIn("push:", w)
        self.assertIn("release-request/windows-cuda-beta", w)
        self.assertIn("release-requests/windows-cuda-beta.txt", w)
        self.assertIn("main_sha=$mainSha", w)
        self.assertIn("ref: ${{ steps.source.outputs.main_sha }}", w)
        self.assertNotIn("branches: [main]", w.split("  push:", 1)[1].split("  pull_request:", 1)[0])

    def test_signed_windows_stamp_advances_past_already_published_builds(self):
        w = self.workflow
        self.assertIn("gh api --paginate", w)
        self.assertIn("Cannot determine the published build floor", w)
        self.assertIn("[regex]::Escape($base)", w)
        self.assertIn("[Math]::Max([long]$build, ([long]$Matches[1] + 1))", w)
        self.assertLess(w.index("$releasedTags ="), w.index('$tag = "v$base-beta+$build"'))

    def test_unique_tag_never_clobbers_existing_release(self):
        w = self.workflow
        self.assertIn('$build = 200000 + [int]$env:GITHUB_RUN_NUMBER', w)
        self.assertIn('$tag = "v$base-beta+$build"', w)
        self.assertIn("Invoke-WebRequest -Method Get", w)
        self.assertIn("-SkipHttpErrorCheck", w)
        self.assertIn("[Uri]::EscapeDataString($tag)", w)
        self.assertIn("Authorization = \"Bearer $env:GH_TOKEN\"", w)
        self.assertIn("if ($releaseLookup.StatusCode -eq 200)", w)
        self.assertIn("if ($releaseLookup.StatusCode -ne 404)", w)
        self.assertIn("refusing overwrite", w)
        self.assertNotIn("gh release view $tag --repo $env:GITHUB_REPOSITORY --json tagName", w)
        self.assertIn("gh release create $tag", w)
        self.assertIn("--target '${{ steps.source.outputs.main_sha }}'", w)
        self.assertIn("--prerelease", w)
        self.assertNotIn("--clobber", w)
        self.assertNotIn("gh release upload", w)

    def test_build_is_real_aivexus_and_lab_flag_is_explicit(self):
        w = self.workflow
        self.assertIn("flutter build windows --release", w)
        self.assertIn("--dart-define=AIVEXUS_EXPERIMENTAL_COMPUTER_USE_QA=true", w)
        self.assertIn("AIVEXUS_EXPECT_COMPUTER_USE_QA_ENABLED=true", w)
        self.assertIn("flutter test", w)
        self.assertIn("test_windows_llama_bundle.ps1", w)
        self.assertIn("Bundle and audit pinned ASUS CUDA engine", w)
        self.assertIn("bundle_windows_cuda_runtime.ps1", w)
        # The in-app settings menu is compile-time gated and the MCP script
        # must ship next to the AIVEXUS exe, not just exist in the source tree.
        self.assertIn("--dart-define=AIVEXUS_LOCAL_TEST_BRIDGE=true", w)
        self.assertIn("--dart-define=AIVEXUS_WINDOWS_CUDA_QA=true", w)
        self.assertIn("scripts\\chatgpt_bridge\\aivexus_mcp.ps1", w)
        self.assertIn("mcp-tools", w)
        self.assertIn("Test authenticated local ChatGPT bridge", w)
        self.assertIn("test/core/diagnostics/chatgpt_bridge/", w)
        self.assertIn("test_windows_cuda_bundle.ps1", w)
        self.assertIn("windows\\installer\\ai_orchestrator.iss", w)
        self.assertIn("AI-Orchestrator-Setup-x64.exe", w)
        self.assertIn("Get-FileHash $exe -Algorithm SHA256", w)
        self.assertIn("vc_redist.x64.exe", w)

    def test_cpu_modern_and_hybrid_release_gates(self):
        w = self.workflow
        self.assertIn("Ensure ZIP extraction for Flutter SDK", w)
        self.assertLess(w.index("-Mode Prepare"), w.index("Setup Flutter"))
        self.assertIn("assistant_resident_windows_profile_route_test.dart", w)
        self.assertIn("runtime_bootstrap_cloud_consent_flag_test.dart", w)
        self.assertIn("--dart-define=AIVEXUS_EXPECT_HYBRID_QA_ENABLED=true", w)
        build = w.split("flutter build windows --release", 1)[1].split("      - name:", 1)[0]
        self.assertIn("--dart-define=AIVEXUS_EXPERIMENTAL_HYBRID_CONSENT_QA=true", build)
        self.assertIn("Modern CPU resident server is missing", w)

    def test_unsigned_beta_is_rejected_before_build_and_publication(self):
        w = self.workflow
        # A manual dispatch must not even start the expensive build without
        # access to a trusted code-signing identity.
        self.assertIn("Refuse unsigned Windows beta before using build resources", w)
        self.assertIn("Require trusted code-signing identity (fail closed)", w)
        self.assertIn("secrets.AIVEXUS_WINDOWS_SIGNING_PFX_B64", w)
        self.assertIn("secrets.AIVEXUS_WINDOWS_SIGNING_PFX_PASSWORD", w)
        self.assertLess(w.index("Refuse unsigned Windows beta"), w.index("Setup Flutter"))
        self.assertLess(w.index("-Mode Prepare"), w.index("-Mode Bundle"))
        self.assertLess(w.index("-Mode Bundle"), w.index("Produce trusted versioned Setup.exe"))
        self.assertLess(w.index("-Mode Verify"), w.index("gh release create $tag"))
        self.assertIn("if: always()", w)
        self.assertIn("Erase ephemeral signing certificate", w)

    def test_inno_signs_temporary_self_copies_and_bundle_is_verified(self):
        w = self.workflow
        self.assertIn("#define AivexusTrustedSignedBuild 1", w)
        self.assertIn("'/Saivexus_ci=pwsh.exe -NoProfile -File $q'", w)
        self.assertIn("-Mode Sign -FilePath $f", w)
        self.assertIn("#ifdef AivexusTrustedSignedBuild", self.installer)
        self.assertIn("SignTool=aivexus_ci", self.installer)
        self.assertIn("SignedUninstaller=yes", self.installer)
        self.assertIn("SignedUninstaller=no", self.installer)
        self.assertIn("Get-AuthenticodeSignature", self.signer)
        self.assertIn("X509Chain", self.signer)
        self.assertIn("Code Signing EKU", self.signer)
        self.assertIn("'Prepare', 'Sign', 'Bundle', 'Verify'", self.signer)
        self.assertIn("Get-ChildItem -LiteralPath $ReleaseDir -File -Recurse", self.signer)
        self.assertIn("if ($LASTEXITCODE -ne 0)", self.signer)
        self.assertIn("Untrusted or missing Authenticode signature", self.signer)
        # A checksum alone does not provide a trusted Authenticode signature.
        self.assertLess(w.index("-Mode Verify"), w.index("Get-FileHash $exe -Algorithm SHA256"))

    def test_windows_only_beta_is_detected_by_existing_updater(self):
        self.assertIn("_releaseChannelFromGitHubRelease", self.updater)
        self.assertIn("if (tagName.contains('beta')) return ReleaseChannel.beta", self.updater)
        self.assertIn("final windowsAsset = _extractWindowsAsset(release)", self.updater)
        self.assertIn("apkUrl: apkAsset?.url ?? ''", self.updater)
        self.assertIn("targetPlatform == UpdateTargetPlatform.android", self.updater)
        self.assertIn("requireSha256: true", self.updater)
        self.assertIn("ReleaseChannel.beta", self.channel)
        self.assertIn("OutputBaseFilename=AI-Orchestrator-Setup-x64", self.installer)
        self.assertIn("AppId={{4DB0E2A9-841F-4AC8-BC18-C72DBBA31E42}", self.installer)


if __name__ == "__main__":
    unittest.main()
