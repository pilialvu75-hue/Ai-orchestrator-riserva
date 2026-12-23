"""Owner opt-in unsigned Windows CUDA QA. Keeps original signed release path untouched."""
from pathlib import Path
import importlib.util
import unittest

ROOT = Path(__file__).resolve().parents[2]
W = (ROOT / ".github/workflows/windows-cuda-unsigned-owner-beta.yml").read_text(encoding="utf-8")
INNO = (ROOT / "windows/installer/ai_orchestrator.iss").read_text(encoding="utf-8")
UPDATER = (ROOT / "lib/core/system/update/update_checker.dart").read_text(encoding="utf-8")
SIGNED = (ROOT / ".github/workflows/windows-computer-use-beta.yml").read_text(encoding="utf-8")
_SPEC = importlib.util.spec_from_file_location("windows_internal_qa_version", ROOT / "scripts/windows_internal_qa_version.py")
assert _SPEC is not None and _SPEC.loader is not None
_VERSION = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(_VERSION)


class UnsignedWindowsOwnerQa(unittest.TestCase):
    def test_owner_and_exact_sha_request_is_required(self):
        self.assertIn("github.actor == 'pilialvu75-hue'", W)
        self.assertIn("github.event_name == 'workflow_dispatch'", W)
        self.assertIn("github.ref == 'refs/heads/main' && inputs.owner_accepts_unsigned == true", W)
        self.assertIn("expected_main_sha:", W)
        self.assertIn("owner_installed_build:", W)
        self.assertIn("owner_accepts_unsigned:", W)
        self.assertIn("default: false", W)
        self.assertIn("$env:EXPECTED_MAIN_SHA -cne $mainSha", W)
        self.assertIn("$env:GITHUB_SHA -cne $mainSha", W)
        self.assertIn("$env:OWNER_ACCEPTS_UNSIGNED -cne 'true'", W)
        self.assertIn("ref: ${{ steps.source.outputs.main_sha }}", W)
        self.assertNotIn("\n  push:", W)
        self.assertNotIn("refs/heads/release-request/windows-cuda-unsigned-beta", W)
        self.assertNotIn("secrets.AIVEXUS_WINDOWS_SIGNING", W)
        self.assertNotIn("AivexusTrustedSignedBuild 1", W)
        self.assertNotIn("windows_trusted_signing.ps1", W)

    def test_internal_qa_stamps_version_and_preserves_features(self):
        self.assertIn("scripts/windows_internal_qa_version.py", W)
        self.assertIn("releases?per_page=100", W)
        self.assertIn("select(.draft == false)", W)
        self.assertIn("releases/tags/$encodedTag", W)
        self.assertIn("git/ref/tags/$encodedTag", W)
        self.assertIn("$lookup.StatusCode -ne 404", W)
        self.assertNotIn("220000 +", W)
        self.assertIn("AIVEXUS_EXPERIMENTAL_HYBRID_CONSENT_QA=true", W)
        self.assertIn("AI_ORCHESTRATOR_WINDOWS_SMOKE_MODERN: '1'", W)
        self.assertIn("Recheck reviewed main, version slot and prior dispatch before artifact upload", W)
        self.assertIn("Packaged application version does not match", W)
        self.assertIn("app_exe_sha256 = $appHash", W)
        self.assertIn("recovery_helper_sha256 = $recoveryHash", W)
        self.assertIn("test/app/runtime_bootstrap_cloud_consent_flag_test.dart", W)
        self.assertIn("actions/upload-artifact@v4", W)
        self.assertIn("UNSIGNED-INTERNAL-QA", W)
        self.assertNotIn("gh release create", W)
        self.assertNotIn("gh release upload", W)
        self.assertIn("AIVEXUS_EXPERIMENTAL_COMPUTER_USE_QA=true", W)
        self.assertIn("AIVEXUS_WINDOWS_CUDA_QA=true", W)
        self.assertIn("AIVEXUS_LOCAL_TEST_BRIDGE=true", W)
        self.assertIn("test/core/diagnostics/chatgpt_bridge/", W)
        self.assertIn("aivexus_mcp.ps1", W)
        self.assertIn("bundle_windows_cuda_runtime.ps1", W)
        self.assertIn("test_windows_cuda_bundle.ps1", W)
        self.assertIn("test_windows_llama_bundle.ps1", W)

    def test_qa_warns_is_unsigned_and_preexisting_installer_identity_is_preserved(self):
        self.assertIn("UNSIGNED owner-triggered QA binaries", W)
        self.assertIn("Repository is public", W)
        self.assertIn("signed-in users with read access", W)
        self.assertIn("$sig.Status -ne 'NotSigned'", W)
        self.assertIn("INTERNAL-QA-RECEIPT.json", W)
        self.assertIn("internal-windows-qa-not-ota", W)
        self.assertIn("normal_windows_protections_required = $true", W)
        self.assertIn("NOT an OTA release", W)
        self.assertIn("SHA-256 checks integrity, NOT publisher identity", W)
        self.assertIn("Get-AuthenticodeSignature", W)
        self.assertIn("AivexusRecoveryHelper", W)
        self.assertIn("SnapshotInstalledVersion", INNO)
        self.assertIn("SignedUninstaller=no", INNO)
        self.assertIn("AppId={{4DB0E2A9-841F-4AC8-BC18-C72DBBA31E42}", INNO)
        self.assertIn('$digest = "$exe.sha256"', W)
        self.assertIn("steps.installer.outputs.digest", W)
        self.assertIn("requireSha256: true", UPDATER)
        self.assertNotIn("gh release upload", W)

    def test_powershell_cuda_gate_does_not_read_stale_native_exit_code(self):
        # PowerShell .ps1 invocations do not establish a new LASTEXITCODE.
        # A successful bundle was previously rejected after the last Flutter command.
        start = W.index("      - name: Bundle and audit pinned ASUS CUDA engine")
        end = W.index("      - name: Compile Windows recovery helper", start)
        block = W[start:end]
        self.assertIn("bundle_windows_cuda_runtime.ps1", block)
        self.assertIn("test_windows_cuda_bundle.ps1", block)
        self.assertIn("test_windows_llama_bundle.ps1", block)
        self.assertIn("patch_windows_bundle_win7.ps1", block)
        self.assertNotIn("if ($LASTEXITCODE -ne 0)", block)
        self.assertIn("PowerShell scripts throw on error", block)

    def test_owner_release_can_never_run_from_pull_request(self):
        self.assertNotIn("github.event_name == 'push'", W)
        self.assertIn("if: github.event_name == 'pull_request'", W)
        self.assertIn("permissions:\n  contents: read", W)
        self.assertNotIn("contents: write", W)
        self.assertIn("Validate reviewed main and explicit owner acceptance", W)
        self.assertNotIn("persist-credentials: true", W)


    def test_concurrency_and_duplicate_success_source_prevent_repeat_dispatches(self):
        self.assertIn("group: windows-internal-qa-${{ github.ref }}", W)
        self.assertIn("cancel-in-progress: false", W)
        self.assertNotIn("actions: write", W)
        self.assertEqual(W.count("runs?head_sha=$mainSha&event=workflow_dispatch&per_page=100"), 2)
        self.assertEqual(W.count('select(.status == "completed" and .conclusion == "success")'), 2)
        self.assertIn("Refusing duplicate build", W)
        self.assertIn("Refusing duplicate upload", W)
        start = W.index("      - name: Recheck reviewed main")
        end = W.index("      - name: Preserve unsigned owner QA", start)
        recheck = W[start:end]
        self.assertIn("$mainSha -cne $env:EXPECTED_MAIN_SHA", recheck)
        self.assertIn("$mainSha -cne $env:GITHUB_SHA", recheck)
        self.assertIn("scripts/windows_internal_qa_version.py", recheck)
        self.assertIn("Published build occupancy changed", recheck)

    def test_internal_version_between_actual_installed_and_existing_public_floor(self):
        tags = [
            "v1.0.16-beta+505567",
            "v1.0.16-beta+505629",
            "v1.0.16-beta+505751",
            "v1.0.17-beta+999999",
            "not-a-release",
        ]
        self.assertEqual(_VERSION.choose_slot("1.0.16", "505567", tags), {
            "base": "1.0.16",
            "installed_build": 505567,
            "published_floor": 505751,
            "internal_build": 505568,
        })
        # A published version in any channel occupies its build number.
        tags.extend(["v1.0.16+505568", "v1.0.16-dev+505569"])
        self.assertEqual(_VERSION.choose_slot("1.0.16", "505567", tags)["internal_build"], 505570)

    def test_version_refuses_no_gap_missing_floor_and_invalid_inputs(self):
        with self.assertRaises(ValueError):
            _VERSION.choose_slot("1.0.16", "505751", ["v1.0.16-beta+505751"])
        with self.assertRaises(ValueError):
            _VERSION.choose_slot("1.0.16", "505750", ["v1.0.16-beta+505751"])
        with self.assertRaises(ValueError):
            _VERSION.choose_slot("1.0.16", "505567", ["v1.0.17-beta+505751"])
        with self.assertRaises(ValueError):
            _VERSION.choose_slot("1.0.16", "505567", ["v1.0.16-beta+2147483648"])
        for invalid in ("0", "-1", "0505567", "x", "2147483648", "505567\necho"):
            with self.subTest(installed=invalid), self.assertRaises(ValueError):
                _VERSION.choose_slot("1.0.16", invalid, ["v1.0.16-beta+505751"])
        with self.assertRaises(ValueError):
            _VERSION.choose_slot("1.0.16-beta", "505567", ["v1.0.16-beta+505751"])

    def test_zip_fallback_and_signed_path_remain_separate(self):
        start = "      # Git for Windows runners can lack Info-ZIP"
        finish = "      - name: Setup Flutter"
        qa_zip = W[W.index(start):W.index(finish, W.index(start))]
        signed_zip = SIGNED[SIGNED.index(start):SIGNED.index(finish, SIGNED.index(start))]
        self.assertEqual(qa_zip, signed_zip)
        self.assertIn("cmp ", qa_zip)
        self.assertIn("Unsupported unzip invocation", qa_zip)
        self.assertIn("Require trusted code-signing identity (fail closed)", SIGNED)
        self.assertIn("AivexusTrustedSignedBuild 1", SIGNED)
        self.assertIn("Refuse unsigned Windows beta before using build resources", SIGNED)


if __name__ == "__main__":
    unittest.main()
