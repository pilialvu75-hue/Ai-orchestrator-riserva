#!/usr/bin/env python3
"""Exercise the actual AIVEXUS text and optional image FFI with real Omni weights on Linux.
The upstream server is used only to format synthetic test prompts; it is
terminated before the AIVEXUS session loads, so the two models never coexist.
"""
import argparse
import ctypes as C
import json
import os
import pathlib
import subprocess
import time
import urllib.request

CASES = [
    ("arithmetic_it", "Quanto fa 17 moltiplicato per 24? Rispondi solo con il numero.", "408"),
    ("division_it", "Quanto fa 816 diviso 8? Rispondi solo con il numero.", "102"),
]

VISION_CASE = ("vision_red", "<__media__>\nWhat is the dominant color of this image? Answer with one English color word.", "red")

def mem():
    return {line.split(":")[0]: int(line.split()[1])
            for line in pathlib.Path("/proc/self/status").read_text().splitlines()
            if line.startswith(("VmRSS:", "VmHWM:"))}

def formatted_prompts(server, model, projector, log_path, vision):
    root = "http://127.0.0.1:18761"
    env = os.environ.copy()
    env["LD_LIBRARY_PATH"] = str(server.parent) + ":" + env.get("LD_LIBRARY_PATH", "")
    with log_path.open("wb") as logs:
        proc = subprocess.Popen([str(server), "-m", str(model), "--mmproj", str(projector),
            "--host", "127.0.0.1", "--port", "18761", "--reasoning", "off",
            "-c", "2048", "-ngl", "0", "-t", "4"], stdout=logs, stderr=subprocess.STDOUT, env=env)
        try:
            for _ in range(120):
                if proc.poll() is not None:
                    raise RuntimeError("Template server stopped")
                try:
                    with urllib.request.urlopen(root + "/health", timeout=2) as res:
                        if json.load(res).get("status") == "ok":
                            break
                except (OSError, ValueError):
                    pass
                time.sleep(2)
            else:
                raise TimeoutError("Template server startup")
            prompts = {}
            for name, question, _ in CASES + ([VISION_CASE] if vision else []):
                payload = {"messages": [{"role": "user", "content": question}]}
                request = urllib.request.Request(root + "/apply-template",
                    data=json.dumps(payload).encode(), headers={"Content-Type": "application/json"})
                with urllib.request.urlopen(request, timeout=30) as res:
                    prompt = json.load(res)["prompt"]
                if not isinstance(prompt, str) or not prompt.strip() or question not in prompt:
                    raise ValueError("Invalid rendered template")
                prompts[name] = prompt.encode()
            return prompts
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()

def bind(path):
    lib = C.CDLL(str(path))
    def sig(name, result, *args):
        f = getattr(lib, name)
        f.restype = result
        f.argtypes = args
    i, q, s, f = C.c_int32, C.c_int64, C.c_char_p, C.c_float
    sig("llb_init_backend", None)
    sig("llb_create_session_ex", q, s, i, i, i, i, i)
    sig("llb_session_token_count", i, q, s)
    sig("llb_session_start_gen", i, q, s, i, f)
    sig("llb_omni_vision_build_available", i)
    sig("llb_session_start_gen_image_rgb", i, q, s, s, C.POINTER(C.c_uint8), C.c_uint64, C.c_uint32, C.c_uint32, i, f)
    sig("llb_session_poll_token", i, q, C.POINTER(C.c_char), i)
    sig("llb_session_cancel", None, q)
    sig("llb_release_session", None, q)
    sig("llb_session_is_active", i, q)
    sig("llb_session_is_generating", i, q)
    sig("llb_session_last_error", s, q)
    sig("llb_session_metric", q, q, i)
    return lib

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("bridge", "server", "model", "projector", "server-log"):
        parser.add_argument("--" + name, type=pathlib.Path, required=True)
    parser.add_argument("--vision", action="store_true")
    args = parser.parse_args()
    prompts = formatted_prompts(args.server.resolve(), args.model.resolve(),
                                args.projector.resolve(), args.server_log, args.vision)
    lib = bind(args.bridge.resolve())
    lib.llb_init_backend()
    sid = lib.llb_create_session_ex(os.fsencode(args.model.resolve()), 2048, 4, 0, 128, 64)
    def require(condition, reason):
        if not condition:
            raise RuntimeError(f"{reason}; native={lib.llb_session_last_error(sid)!r}")
    require(sid > 0, "Session load failed")
    failures = []
    print(json.dumps({"memory_after_load_kib": mem()}), flush=True)
    def poll_answer(start, expect_failure=False):
        pieces = []
        until = start + 120
        while time.monotonic() < until:
            buf = C.create_string_buffer(4096)
            status = lib.llb_session_poll_token(sid, buf, len(buf))
            if status == 1:
                pieces.append(buf.value)
            elif status == 2:
                require(not expect_failure, "Invalid image unexpectedly succeeded")
                return b"".join(pieces).decode("utf-8", errors="strict").strip()
            elif status < 0:
                if expect_failure and status == -1 and not pieces:
                    return ""
                raise RuntimeError(f"Native generation failed: {status}, {lib.llb_session_last_error(sid)!r}")
            else:
                time.sleep(0.01)
        lib.llb_session_cancel(sid)
        raise TimeoutError("Native inference deadline")

    def record(name, answer, expected, start, count=None):
        passed = answer.casefold() == expected.casefold()
        if not passed:
            failures.append(name)
        print(json.dumps({"case":name,"answer":answer,"expected":expected,"pass":passed,
                          "prompt_tokens":count,"elapsed_s":round(time.monotonic()-start,3),
                          "decode_calls":lib.llb_session_metric(sid,4),"memory_kib":mem()},
                         ensure_ascii=False), flush=True)

    def text_case(name, expected, label=None):
        prompt = prompts[name]
        count = lib.llb_session_token_count(sid, prompt)
        require(count > 0, "Exact tokenizer failed")
        start = time.monotonic()
        require(lib.llb_session_start_gen(sid, prompt, 32, 0.0) == 0, "Generation start failed")
        record(label or name, poll_answer(start), expected, start, count)

    try:
        # All requests, including the image and recovery, use one resident model.
        for name, _, expected in CASES + CASES[:1]:
            text_case(name, expected)
        enabled = lib.llb_omni_vision_build_available()
        require(enabled == int(args.vision), "Unexpected optional vision build")
        width = height = 224
        raw = bytes([255, 0, 0]) * (width * height)
        rgb = (C.c_uint8 * len(raw)).from_buffer_copy(raw)
        projector = os.fsencode(args.projector.resolve())
        def image_start(prompt, path=projector, size=len(raw)):
            return lib.llb_session_start_gen_image_rgb(sid, prompt, path, rgb, size, width, height, 32, 0.0)
        if args.vision:
            prompt = prompts[VISION_CASE[0]]
            require(prompt.count(b"<__media__>") == 1, "Rendered media marker mismatch")
            require(image_start(prompt, size=len(raw)-1) == -11, "Invalid RGB size not rejected")
            require(image_start(prompts[CASES[0][0]]) == -11, "Missing media marker not rejected")
            print(json.dumps({"case":"image_input_guards","pass":True}), flush=True)
            start = time.monotonic()
            require(image_start(prompt) == 0, "Image generation could not start")
            record("vision_red", poll_answer(start), VISION_CASE[2], start)
            text_case(CASES[0][0], CASES[0][2], "text_after_image")
            start = time.monotonic()
            missing = os.fsencode(args.projector.resolve().with_name("nonexistent-projector.gguf"))
            require(image_start(prompt, path=missing) == 0, "Missing projector probe could not start")
            poll_answer(start, expect_failure=True)
            print(json.dumps({"case":"missing_projector_fail_closed","pass":True}), flush=True)
            text_case(CASES[1][0], CASES[1][2], "text_after_image_failure")
        else:
            require(image_start(prompts[CASES[0][0]]) == -10, "Disabled vision did not fail closed")
            print(json.dumps({"case":"vision_disabled","pass":True}), flush=True)
        huge = (" prova" * 10000).encode()
        rejected = lib.llb_session_start_gen(sid, huge, 32, 0.0)
        require(rejected < 0, "Oversize context was not rejected")
        print(json.dumps({"case":"context_guard","pass":True,"code":rejected}), flush=True)
        require(lib.llb_session_start_gen(sid, prompts[CASES[0][0]], 32, 0.0) == 0, "Cancel probe could not start")
        lib.llb_session_cancel(sid)
        print(json.dumps({"case":"cancel_requested","memory_kib":mem()}), flush=True)
    finally:
        lib.llb_release_session(sid)
    require(not lib.llb_session_is_active(sid) and not lib.llb_session_is_generating(sid), "Session still active after release")
    print(json.dumps({"case":"release","pass":True,"memory_kib":mem(),"failed_answers":failures}), flush=True)
    return bool(failures)

if __name__ == "__main__":
    raise SystemExit(main())
