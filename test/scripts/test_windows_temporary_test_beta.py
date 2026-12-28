"""Fail-closed contract for the manual public TEST beta exception."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/windows-temporary-test-beta.yml"


class TemporaryTestBetaTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workflow = WORKFLOW.read_text(encoding="utf-8")
        cls.build = cls.workflow.split("  build:", 1)[1].split("  attest:", 1)[0]
        cls.attest = cls.workflow.split("  attest:", 1)[1].split("  publish:", 1)[0]
        cls.publish = cls.workflow.split("  publish:", 1)[1]

    def test_owner_explicitly_requests_beta(self):
        for section in (self.build, self.publish):
            self.assertIn("github.actor == 'pilialvu75-hue'", section)
            self.assertIn("github.triggering_actor == 'pilialvu75-hue'", section)
            self.assertIn("github.event_name == 'workflow_dispatch'", section)
            self.assertIn("github.ref == 'refs/heads/main'", section)
            self.assertIn("inputs.owner_accepts_unsigned == true", section)
        self.assertIn("default: false", self.workflow)
        self.assertNotIn("\n  push:", self.workflow)
        self.assertNotIn("\n  workflow_run:", self.workflow)

    def test_separate_least_privilege(self):
        self.assertNotIn("contents: write", self.build + self.attest)
        self.assertNotIn("id-token: write", self.build + self.publish)
        self.assertIn("id-token: write", self.attest)
        self.assertIn("attestations: write", self.attest)
        self.assertIn("contents: write", self.publish)
        self.assertIn("needs: [build, attest]", self.publish)
        self.assertNotIn("secrets.", self.workflow)

    def test_required_real_windows_tests(self):
        for gate in ("test_windows_cuda_bundle.ps1", "test_windows_llama_bundle.ps1",
                     "AI_ORCHESTRATOR_WINDOWS_SMOKE_MODERN: '1'",
                     "test_windows_release_recovery_contract.py",
                     "test_windows_selective_gpu_installation.py",
                     "windows_rollback\\test_recovery.ps1",
                     "windows_update_installer_test.dart",
                     "windows_update_manager_test.dart",
                     "Historical upgrade baseline integrity check failed.",
                     "Normal recovery helper execution failed.",
                     "ci_upgrade_rollback_passed"):
            self.assertIn(gate, self.build)
        self.assertLess(self.build.index("Exercise normal in-place installer upgrade"),
                        self.build.index("Upload exact TEST beta build"))

    def test_source_recovery_contract_runs_before_version_stamp(self):
        # The recovery contract verifies the committed Windows 8.1 QA version.
        # The TEST beta intentionally stamps a distinct monotonic build later.
        gate = "test_windows_release_recovery_contract.py"
        self.assertEqual(self.build.count(gate), 1)
        self.assertLess(self.build.index(gate),
                        self.build.index("Stamp NEW updater-detectable Windows beta version"))
        self.assertLess(self.build.index("Stamp NEW updater-detectable Windows beta version"),
                        self.build.index("Build AIVEXUS Windows"))
        self.assertIn(gate, self.workflow.split("  build:", 1)[0])

    def test_workshop_receipt_embeds_exact_validated_host_commit(self):
        # The installed Cantiere reads a compile-time commit identity.
        # Bind it to the same validated main output as the checkout and
        # release receipt, not a mutable branch name or an unset default.
        source = self.build.split("Validate reviewed main and explicit owner acceptance", 1)[1].split(
            "Checkout authorized source and native submodules", 1)[0]
        self.assertIn("$env:EXPECTED_MAIN_SHA -cne $mainSha", source)
        self.assertIn("$env:GITHUB_SHA -cne $mainSha", source)
        self.assertIn('"main_sha=$mainSha" | Out-File -FilePath $env:GITHUB_OUTPUT', source)
        self.assertIn("ref: ${{ steps.source.outputs.main_sha }}", self.build)
        compiler = self.build.split("Build AIVEXUS Windows with Computer Use, CUDA and ChatGPT local test menu", 1)[1].split(
            "Package ChatGPT Desktop local MCP adapter", 1)[0]
        self.assertIn("flutter build windows --release", compiler)
        self.assertEqual(self.workflow.count("AI_ORCHESTRATOR_COMMIT_SHA"), 1)
        self.assertIn("--dart-define=AI_ORCHESTRATOR_COMMIT_SHA=${{ steps.source.outputs.main_sha }}", compiler)
        self.assertIn("source_sha = '${{ steps.source.outputs.main_sha }}'", self.build)

    def test_exact_hashes_and_attested_source(self):
        self.assertIn("subject-path: dist/*", self.attest)
        for option in ("--source-ref refs/heads/main", '--source-digest "$SOURCE_SHA"',
                       "--deny-self-hosted-runners", "--signer-workflow",
                       "sha256sum --strict -c", "ci_upgrade_rollback_passed == true"):
            self.assertIn(option, self.publish)
        self.assertIn("Get-AuthenticodeSignature", self.build)
        self.assertIn("NotSigned", self.build)

    def test_no_overwrites_or_stable(self):
        self.assertIn("git/refs", self.publish)
        self.assertIn("--draft --prerelease --latest=false", self.publish)
        self.assertIn("--draft=false --prerelease --latest=false", self.publish)
        self.assertIn("cmp \"dist/$file\" \"verified-download/$file\"", self.publish)
        self.assertNotIn("--clobber", self.publish)
        self.assertNotIn("gh release delete", self.publish)
        self.assertNotIn("git push --force", self.publish)
        self.assertIn("Another release raised the version floor", self.publish)

    def test_public_readback_is_unauthenticated_and_read_only(self):
        before, public = self.publish.split("Verify the actual public TEST beta via unauthenticated HTTPS only", 1)
        self.assertIn("gh release edit", before)
        self.assertIn("unset GH_TOKEN GITHUB_TOKEN", public)
        self.assertNotIn("gh release ", public)
        self.assertNotIn("gh api", public)
        self.assertNotIn("Authorization", public)
        self.assertIn("https://api.github.com/repos/", public)
        self.assertIn("https://github.com/", public)
        self.assertIn("--proto '=https' --proto-redir '=https'", public)
        self.assertIn(".object.sha == $sha", public)
        self.assertIn(".draft == false and .prerelease == true", public)
        self.assertIn("$a[0].digest == $digest and $a[0].size == $bytes", public)
        self.assertIn('cmp "dist/$file" "public-readback/$file"', public)
        self.assertIn("Do not republish.", public)

    def test_all_run_scripts_syntax_checked_without_execution(self):
        self.assertIn("YAML.safe_load_file", self.workflow)
        self.assertIn("bash -n", self.workflow)
        self.assertIn("Parser]::ParseFile", self.workflow)
        self.assertIn("No script blocks parsed", self.workflow)

    def test_test_only_and_honest_trust_status(self):
        self.assertIn("NON FIRMATA Authenticode", self.publish)
        self.assertIn("NOT Authenticode-signed", self.publish)
        self.assertIn("Stop if Windows rejects installation", self.publish)
        self.assertIn("physical_asus_install_and_cuda_validated = $false", self.build)
        for forbidden in ("Unblock-File", "Set-MpPreference", "bcdedit",
                          "Set-ExecutionPolicy", "SmartScreenEnabled", "reg add"):
            self.assertNotIn(forbidden, self.workflow)


if __name__ == "__main__":
    unittest.main()
