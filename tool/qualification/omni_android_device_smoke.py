#!/usr/bin/env python3
"""Run the pinned upstream Omni server on a connected ARM64 Android device.
Requires adb, the extracted official Android runtime and both verified GGUFs.
Uses a unique temporary directory and loopback; does not install an APK.
"""
import argparse
import hashlib
import json
import pathlib
import shlex
import subprocess
import tempfile
import time
import urllib.request
import uuid

MODEL_HASH = "9f8d30e9d4fd7a9349d586e077988229b3ca0a0e4ad730897563d1eccc9893e2"
PROJECTOR_HASH = "0a746c0794782a16d4456b230c2a0b5888a2d94a6677211edbed7d7a4177a39a"

def verify(path, expected):
    with path.open("rb") as stream:
        actual = hashlib.file_digest(stream, "sha256").hexdigest()
    if actual != expected:
        raise ValueError(f"SHA256 mismatch: {path.name}")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", type=pathlib.Path, required=True,
                        help="Directory containing official Android llama-server and its libraries")
    parser.add_argument("--model", type=pathlib.Path, required=True)
    parser.add_argument("--projector", type=pathlib.Path, required=True)
    parser.add_argument("--serial", help="adb device serial, if multiple devices connected")
    parser.add_argument("--device-port", type=int, default=18761)
    args = parser.parse_args()
    if not 1024 <= args.device_port <= 65535:
        parser.error("device port must be 1024-65535")
    verify(args.model, MODEL_HASH)
    verify(args.projector, PROJECTOR_HASH)
    if not (args.runtime / "llama-server").is_file():
        parser.error("runtime directory must contain llama-server")
    adb = ["adb"] + (["-s", args.serial] if args.serial else [])
    def run(*cmd, timeout=60):
        return subprocess.check_output(adb + list(cmd), text=True, timeout=timeout).strip()
    if "arm64-v8a" not in run("shell","getprop","ro.product.cpu.abilist").split(","):
        raise RuntimeError("Device must support arm64-v8a")
    root = "/data/local/tmp/aivexus-omni-" + uuid.uuid4().hex
    port = None
    proc = None
    with tempfile.TemporaryFile() as logs:
        try:
            run("shell", "mkdir", root)
            # Push only the runtime directory contents, not any user files.
            run("push", str(args.runtime), root+"/runtime", timeout=600)
            run("push", str(args.model), root+"/model.gguf", timeout=900)
            run("push", str(args.projector), root+"/projector.gguf", timeout=900)
            server = root+"/runtime/llama-server"
            run("shell","chmod","700",server)
            # No device-wide listener or automatic replacement of existing services.
            port = int(run("forward","tcp:0",f"tcp:{args.device_port}"))
            cmd = (f"echo $$ > {root}/pid; exec env LD_LIBRARY_PATH={root}/runtime "
                   f"{server} -m {root}/model.gguf --mmproj {root}/projector.gguf "
                   f"--host 127.0.0.1 --port {args.device_port} -c 2048 -ngl 0 -t 4 --reasoning off --temp 0")
            proc = subprocess.Popen(adb+["shell",cmd],stdout=logs,stderr=subprocess.STDOUT)
            base = f"http://127.0.0.1:{port}"
            for _ in range(120):
                if proc.poll() is not None:
                    raise RuntimeError("Android server exited during startup")
                try:
                    with urllib.request.urlopen(base+"/health",timeout=2) as response:
                        if json.load(response).get("status") == "ok":
                            break
                except (OSError,ValueError):
                    pass
                time.sleep(2)
            else:
                raise RuntimeError("Android server did not become ready")
            pid = run("shell","cat",root+"/pid")
            if not pid.isdecimal():
                raise RuntimeError("Invalid owned server PID")
            if root not in run("shell","cat",f"/proc/{pid}/cmdline"):
                raise RuntimeError("Server PID does not match test directory")
            failures = []
            for prompt, expected in [
                ("Quanto fa 17 moltiplicato per 24? Rispondi solo con il numero.", "408"),
                ("Combien font 17 fois 48 ? Réponds uniquement par le nombre.", "816"),
                ("Quanto fa 816 diviso 8? Rispondi solo con il numero.", "102"),
                ("Le document dit seulement que la boîte est bleue. Quel est son poids ? Si absent, réponds exactement INCONNU.", "INCONNU"),
            ]:
                start = time.monotonic()
                payload = {"messages":[{"role":"user","content":prompt}],"temperature":0,"max_tokens":32}
                req = urllib.request.Request(base+"/v1/chat/completions",data=json.dumps(payload).encode(),headers={"Content-Type":"application/json"})
                with urllib.request.urlopen(req,timeout=180) as response:
                    answer = json.load(response)["choices"][0]["message"]["content"]
                passed = answer.strip().casefold() == expected.casefold()
                if not passed: failures.append(prompt)
                status = run("shell","cat",f"/proc/{pid}/status")
                print(json.dumps({"prompt":prompt,"answer":answer,"expected":expected,"pass":passed,
                    "elapsed_s":round(time.monotonic()-start,3),
                    "memory":[line for line in status.splitlines() if line.startswith(("VmRSS:","VmHWM:"))]},ensure_ascii=False),flush=True)
            return bool(failures)
        finally:
            # Kill only the server started from this unique directory.
            try:
                run("shell",f'if test -f {root}/pid; then p=$(cat {root}/pid); case "$p" in ""|*[!0-9]*) ;; *) if tr "\\000" " " < /proc/$p/cmdline | grep -Fq {shlex.quote(root+"/runtime/llama-server")}; then kill "$p"; fi ;; esac; fi')
            except (OSError,subprocess.SubprocessError):
                pass
            if proc is not None:
                proc.terminate()
                try: proc.wait(timeout=10)
                except subprocess.TimeoutExpired: proc.kill(); proc.wait()
            if port is not None:
                try: run("forward","--remove",f"tcp:{port}")
                except subprocess.SubprocessError: pass
            try: run("shell","rm","-rf",root)
            except subprocess.SubprocessError: pass
            logs.seek(0)
            tail = logs.read().decode(errors="replace").splitlines()[-25:]
            if tail: print("\n".join(tail))

if __name__ == "__main__":
    raise SystemExit(main())
