# AIVEXUS Image Studio — beta candidate

Image Studio is a separate capability in the existing desktop/mobile shell.
It supports creation from text, reference-based editing, creative style
profiles and preview/export. No changes to the chat inference engine,
signing, updater or Computer Use settings.

## Windows x64: managed offline setup

1. Open AIVEXUS -> AIVEXUS Image Studio -> LOCAL (or HYBRID).
2. Select Install engine and model (auto). Confirm the optional download
   of approximately 2.2 GB; reserve at least 3 GB of free storage.
3. The application retrieves the pinned stable-diffusion.cpp release
   master-1163-0915ceb from the official GitHub distribution. It checks
   the published release-asset SHA-256 before extraction.
   If a Vulkan loader is present, it may install the Vulkan build and
   select it only if the runtime device probe succeeds. The CPU build
   remains available as a manual fallback. CUDA 12 is an optional additional
   download (roughly 428 MB compressed); its setup is offered when the NVIDIA
   driver is present. The native device probe must identify a CUDA device
   before selection. The existing managed checkpoint is reused. Reserve
   at least 5 GB of free storage for full initial CUDA setup.
4. The initial general-purpose model is Comfy-Org Stable Diffusion 1.5
   FP16 (2.13 GB), pinned to revision
   ce8e3e3657a9b767b33fc0171ff91fb04aed1b2f, with published SHA-256
   e9476a13728cd75d8279f6ec8bad753a66a1957ca375a1464dc63b37db6e3916.
   License: CreativeML Open RAIL-M. Review the license and permitted uses.
5. The managed installation lives in the app support directory. Verified
   assets are staged first, and a completion marker is written only on
   successful setup. A later launch rediscovers the installation without
   downloading again. Keep the disk files; no network or separate server
   is needed for direct local inference after setup.
6. Start with a simple 512x512 image. Use Edit result for a second request.
   Select CPU fallback if the GPU path is unavailable. Low-memory devices
   may need smaller dimensions, and CPU inference may be slow.

Sources:
- https://github.com/leejet/stable-diffusion.cpp/releases/tag/master-1163-0915ceb
- https://huggingface.co/Comfy-Org/stable-diffusion-1.5/blob/ce8e3e3657a9b767b33fc0171ff91fb04aed1b2f/v1-5-pruned-emaonly-fp16.safetensors

A trusted manually selected sd-cli binary and a compatible full safetensors
or GGUF checkpoint can also be used on supported Windows/Linux/macOS
devices. Models that require separate text encoders/VAEs are not supported
by the initial launcher. Manual executable selection is not an OS sandbox.
Native command arguments can be visible to local process inspection.
Temporary job files are removed best effort, but crashes may leave files.
The app invokes the selected binary without a shell or network request of
its own. Only run trusted executables.

## CLOUD and HYBRID

Cloudflare FLUX.2 Klein 4B is a preconfigured provider adapter for creation
and reference editing. The user must supply a valid Workers AI account ID
and scoped token; optional saving uses OS secure storage. Quotas and
pricing depend on the account; no paid request is sent automatically.
The provider's API uses multipart form data and may resize the transmitted
reference to fit its documented input constraints. Original photos remain
unchanged. This model does not expose a mask, edit-strength or separate
negative prompt parameter. Use LOCAL or SDAPI for those controls.
Cloudflare documentation:
https://developers.cloudflare.com/changelog/post/2026-01-15-flux-2-klein-4b-workers-ai/

The SDAPI-compatible server alternative uses actual txt2img/img2img
requests, optional masks and basic/bearer authentication. LOCAL SDAPI
requires loopback; CLOUD requires HTTPS.

HYBRID can prefer a configured, reachable CLOUD provider for speed.
Before sending any prompt or photo, the app requests consent and warns of
possible charges. If the connectivity probe fails, it selects LOCAL.
Declining a cloud transfer can use the configured local engine.
A provider rejection or failure after dispatch is not silently retried.
LOCAL never probes or calls the cloud. The app does not alter provider
safety policies or guarantee unlimited use.

Android currently supports the configured cloud/SDAPI path; the embedded
Android native model/runtime is not implemented. Linux/macOS require
manual runtime/model selection. Older Windows versions remain unverified.

## Creative and photographic modes

Optional presets: Photograph, Free, Photo to cartoon, Illustration to
photo, Game character, Sprite sheet, Concept art, Icon. Free mode adds
no style guidance. Photograph uses lower initial edit strength (0.30);
conversion profiles start at 0.75. These values remain adjustable where
the backend supports them. These profiles are prompt guidance, not
specialized models or guarantees of photorealism, character consistency,
transparent backgrounds or ready-to-use sprite alignment.

The application should retain unrelated details, realistic anatomy,
natural texture, lighting, reflections, perspective and edges. For game
assets, compare character geometry, colors, clothing, scale and pose.
Keep original photos unchanged and identify AI-processed outputs as such.
Do not equate photorealistic appearance with authenticity.

## Verification

- Contract tests check prompts, request routing, cloud payloads, response
  validation, archive path safety, local process arguments and failure
  handling. Mock tests do not demonstrate real inference.
- The Image Studio Native Smoke workflow stages exact source files with
  isolated dependencies (no unrelated SQLite hook), runs analysis and
  contract tests, then installs the actual pinned runtime/model.
- The native CPU smoke test rediscovers the assets without download,
  blocks outbound network access for the selected sd-cli executable
  via Windows Firewall, generates a 256x256 image and edits it using
  the resulting reference. It requires successful image decoding and
  changed pixels, and uploads PNG evidence. This verifies native
  inference under a process-specific network rule, not a fully disconnected
  physical device or artistic quality.
- A release must still pass the full application CI and the hardware
  acceptance checks: Wi-Fi disconnected on the user's actual device,
  model reuse, local generation/edit, export, cloud generation/edit with
  the owner's configured account, no unintended transfers, and review
  of photographic/game asset quality.

Remaining work includes automatic native Android runtime, automated
installation on Linux/macOS, dedicated high-quality models, direct
chat and Workshop integration, reusable Library packaging, actual GPU
benchmarks, character continuity and production-ready sprite processing.

Do not label the candidate as verified or fully autonomous before the
real inference and application release checks succeed.


## Lightweight raster tools and CRAFT reuse

The local raster editor uses Flutter's native image codecs and rendering,
with PhotoCraft's sRGB transfer functions adapted for exposure adjustment.
The original reference bytes are retained. The six initial operations are
rotate left/right, horizontal mirror, shrink to a maximum side, brighten
and darken. These are deterministic edits, not generative AI, and need
neither model download nor cloud connection. PNG output preserves alpha
where supported. The editor bounds image dimensions and output size.
The accompanying tests verify decoded pixel order, alpha and exposure.

PhotoCraft source provenance: storytold/photocraft at
c5ca44cd2f13f2098b7895283343472702b03b2a, crates/color/src/convert.rs.
See docs/licenses/photocraft-MIT.txt and the in-app license registry.
The full upstream editor identifies itself as early alpha. It is not
bundled. Selected native, color and geometry source snapshots and
upstream references are in the Module Library intake PR #422:
https://github.com/pilialvu75-hue/AI-Orchestrator-Module-Library/pull/422
They are not certified or authorized for automatic reuse. The native
Rust engine, full codecs, layers/PSD, and Android native GPU services
still require integration, dependency audit and independent tests.
