#!/usr/bin/env bash
# GitHub Windows runner images may omit Info-ZIP. The pinned Flutter action
# only invokes "unzip -q -o archive -d directory"; Windows libarchive handles
# that exact extraction. Do not mask errors or accept other unzip arguments.
set -euo pipefail

if command -v unzip >/dev/null 2>&1; then
  exit 0
fi
windows_tar="$(cygpath -u "$SYSTEMROOT")/System32/tar.exe"
test -x "$windows_tar"
shim_dir="$(cygpath -u "$RUNNER_TEMP")/aivexus-flutter-tools"
mkdir -p "$shim_dir"
cat > "$shim_dir/unzip" <<'UNZIP'
#!/usr/bin/env bash
set -euo pipefail
if [[ $# != 5 || "$1" != -q || "$2" != -o || "$4" != -d ]]; then
  echo 'Unsupported invocation of the Flutter ZIP adapter' >&2
  exit 2
fi
mkdir -p "$5"
exec "$(cygpath -u "$SYSTEMROOT")/System32/tar.exe" -xf "$3" -C "$5"
UNZIP
chmod +x "$shim_dir/unzip"

probe="$(mktemp -d)"
trap 'rm -rf "$probe"' EXIT
printf 'archive qualification\n' > "$probe/payload.txt"
"$windows_tar" -a -cf "$probe/probe.zip" -C "$probe" payload.txt
"$shim_dir/unzip" -q -o "$probe/probe.zip" -d "$probe/extracted"
cmp "$probe/payload.txt" "$probe/extracted/payload.txt"
printf '%s\n' "$(cygpath -w "$shim_dir")" >> "$GITHUB_PATH"
