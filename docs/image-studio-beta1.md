# AIVEXUS Image Studio — beta 1

This candidate adds an independently callable image engine and a screen in the
existing mobile/desktop shell. No change to chat model selection, signing,
update channels, or the existing Computer Use feature.

## Try it on Windows 11

1. Obtain a compatible stable-diffusion.cpp **sd-server** release and model
   from the original publisher. Choose the CUDA build on a compatible NVIDIA
   machine; CPU/Vulkan builds are alternatives. Review the model licence.
   https://github.com/leejet/stable-diffusion.cpp/releases
2. Follow the upstream model setup and start the server on loopback:
   https://github.com/leejet/stable-diffusion.cpp/tree/master/examples/server
   Its default address is http://127.0.0.1:1234. Select a supported image
   model in the server UI and complete an upstream test generation first.
   AUTOMATIC1111 with its API enabled is also supported (usually port 7860).
3. Open AIVEXUS -> AIVEXUS Image Studio. Choose LOCAL, enter the server URL
   and, if configured, its API token. Start with 512 x 512.
4. Type a description (e.g. "a blue ceramic mug on a wooden table"),
   then Generate image. Save the result. Select Edit result, type
   "a green ceramic mug on a wooden table", and submit with the photographic preset at strength 0.30; increase only if needed.
5. For partial editing, load a matching black/white mask with the input
   photo; white marks the area to edit. Model/backend support is required.

## Network and privacy

LOCAL is loopback-only. HYBRID starts locally and offers a cloud request on
network failure if a remote endpoint is configured; the user must approve
the transfer. It does not retry server refusals, malformed responses,
or timeouts. CLOUD requires a user-configured HTTPS SDAPI-compatible endpoint.
Basic or bearer authentication is optional and held in the current screen
only. A remote server may charge fees or retain images; no provider is
preconfigured and no paid request is made automatically. Never expose a
private image server directly to the Internet without authentication/TLS.

Android can use a configured HTTPS server; there is no embedded Android
inference runtime in this candidate. Local loopback depends on the device
having a compatible server and network configuration. Older Windows
compatibility depends on the existing app build/runtime.

## Scope and safeguards

- Actual SDAPI txt2img and img2img requests, optional input mask, prompt,
  negative prompt, resolution, edit strength; PNG/JPEG/WebP response support.
- One active image inference per process; initial 20 MiB source/output
  limit, 32 MiB response limit and 2048-pixel dimensions are resource guards.
- Models are separate, not silently downloaded. Neither training nor model
  licensing is altered. Provider restrictions are respected.
- Preview/export and successive edits are supported; no generated images
  are stored automatically by AIVEXUS.
- The transport tests use fixtures, not a live diffusion model. A passing
  CI build does not prove real image inference on the user's GPU.

## Beta acceptance

- CI passes Flutter analysis, tests and Windows/Android builds.
- On actual supported hardware, a configured engine generates a nonempty,
  decodable image from a benign prompt; a real edit changes the output.
- Verify export, repeat edit, optional mask, refusal/error handling,
  local-only behavior, and preservation of existing chat workflows.
- Until those checks are completed, this is a beta candidate, not a verified
  standalone installer. Bundling/model download, persistent projects,
  direct conversation integration, Library publication and Workshop access
  are subsequent work.


## Photographic quality acceptance

The photographic preset is enabled by default and can be disabled for
cartoons, icons, sprites and other artistic styles. It adds natural texture,
lighting and perspective guidance without replacing the requested edit.
For reference photos it starts at denoising strength 0.30, which remains
adjustable; inpainting or a stronger value may be required for larger edits.
Results depend on the chosen model and backend.

Use consented sample photographs of a landscape, a household object and a
person. Evaluate both LOCAL (network disconnected after model setup) and
CLOUD separately. Compare the original with the processed result in the
studio. Check requested change, unrelated details, natural skin/material
textures, anatomy, lighting, reflections, perspective, edges, resolution,
and artifacts at 100% zoom. Reject visibly degraded results; record model,
parameters and failure cases. Keep the original file unchanged and label
processed outputs as such in the UI. Do not equate photorealistic appearance
with authenticity, or promise that forensic analysis cannot detect edits.

These checks require actual model outputs, not the mock transport fixtures.


## Direct desktop LOCAL runtime and creative profiles

The desktop UI defaults to direct native execution. Download a trusted upstream
stable-diffusion.cpp binary and a compatible full .safetensors or .gguf model
separately, verify the publisher's integrity information, and select sd-cli
and the model inside Image Studio. Use the distribution appropriate to your
device (CPU, CUDA, Vulkan or Metal). No server has to be started manually.
The adapter starts one native process per generation, without a shell or a
network request of its own. It uses temporary input/output files and deletes
them on completion, best effort; a crash may leave temporary files behind.
Native command arguments can be visible to local process inspection. This
is not an OS sandbox for the selected executable. Only select trusted binaries.
A compatible full checkpoint is required; models that require separately
loaded text encoders/VAEs are not supported by this initial launcher.

The existing SDAPI server option remains available on desktop. Android
does not yet have a native embedded runtime; use the configured server
option. HYBRID does not send photographs to a remote provider without approval.
If the local binary/model is not configured, select CLOUD explicitly or
configure LOCAL; a local configuration error is not silently retried remotely.

Optional presets: Photograph, Free, Photo to cartoon, Illustration to photo,
Game character, Sprite sheet, Concept art, Icon. Free mode does not add
style guidance. Conversion presets start at strength 0.75, which can be
adjusted to preserve more or less of the reference. All presets preserve the
user's prompt. These are prompt profiles, not specialized models or a guarantee
of consistent character geometry, transparency, or aligned sprite frames.

Additional acceptance cases:
- Photograph to cartoon and fictional illustration to photograph.
- Fictional character with different clothing, hair, beard or age.
- Create a game character and request another pose from the prior result.
- Generate an illustrative sprite sheet; verify layout manually.
- Repeat desktop creation and editing with networking disabled, using
  the direct runtime and a preinstalled model.
- Check original image retention, export, and absence of unexpected changes.
- No claims of tested image quality until actual model outputs are reviewed.
