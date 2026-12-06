#!/usr/bin/env python3
"""Isolated upstream Omni audio smoke tests; no application or user audio."""
import argparse
import base64
import io
import json
import pathlib
import subprocess
import tempfile
import time
import urllib.request
import wave

def post(root, path, body):
    request = urllib.request.Request(
        root + path, data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=180) as response:
        return response.read()

def wav_metrics(data):
    with wave.open(io.BytesIO(data), "rb") as audio:
        frames = audio.getnframes()
        rate = audio.getframerate()
        if rate <= 0 or frames <= 0 or audio.getsampwidth() != 2:
            raise ValueError("Expected nonempty PCM16 WAV")
        samples = audio.readframes(frames)
        if len(samples) != frames * audio.getnchannels() * 2:
            raise ValueError("Truncated WAV")
        peak = max(abs(int.from_bytes(samples[i:i+2], "little", signed=True))
                   for i in range(0, len(samples), 2))
        if frames / rate < 0.1 or peak < 16:
            raise ValueError("Empty or near-silent speech")
        return {"seconds": round(frames / rate, 3), "rate": rate, "peak": peak}

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default="http://127.0.0.1:18080")
    args = parser.parse_args()
    failures = []
    def check(name, run):
        start = time.monotonic()
        try:
            result = run()
            print(json.dumps({"case":name,"pass":True,"elapsed_s":round(time.monotonic()-start,3),**result},ensure_ascii=False), flush=True)
        except Exception as error:
            failures.append(name)
            print(json.dumps({"case":name,"pass":False,"error":str(error),"elapsed_s":round(time.monotonic()-start,3)},ensure_ascii=False), flush=True)
    for lang, phrase, prompt, expected in [
        ("it", "La parola segreta è mela.", "Ascolta: qual è la parola segreta? Rispondi solo con la parola.", "mela"),
        ("fr", "Le mot secret est soleil.", "Écoute : quel est le mot secret ? Réponds uniquement par le mot.", "soleil"),
    ]:
        def input_check():
            with tempfile.TemporaryDirectory() as directory:
                path = pathlib.Path(directory) / "fixture.wav"
                subprocess.run(["espeak-ng","-v",lang,"-w",str(path),phrase],check=True,timeout=30)
                encoded = base64.b64encode(path.read_bytes()).decode()
            payload = {"messages":[{"role":"user","content":[
                {"type":"input_audio","input_audio":{"data":encoded,"format":"wav"}},
                {"type":"text","text":prompt}]}],"temperature":0,"max_tokens":24}
            result = json.loads(post(args.root,"/v1/chat/completions",payload))
            answer = result["choices"][0]["message"]["content"]
            if not isinstance(answer,str) or answer.strip().strip(".!").casefold() != expected:
                raise ValueError("Expected %r, got %r" % (expected, answer))
            return {"answer":answer}
        check("audio_input_"+lang,input_check)
        def output_check():
            data = post(args.root,"/tts",{"input":phrase,"lang":lang,"response_format":"wav","seed":42,"n_predict":200})
            return wav_metrics(data)
        check("tts_"+lang,output_check)
    # Separate transcription from semantic extraction; preserve the original
    # strict checks above, including the French and Italian failures.
    for lang, phrase, prompt in [
        ("it", "Buongiorno.", "Trascrivi esattamente la parola pronunciata, senza aggiungere altro."),
        ("fr", "Bonjour.", "Transcris exactement le mot prononcé, sans rien ajouter."),
    ]:
        def transcription_check():
            with tempfile.TemporaryDirectory() as directory:
                path = pathlib.Path(directory) / "word.wav"
                subprocess.run(["espeak-ng","-v",lang,"-s","140","-w",str(path),phrase],check=True,timeout=30)
                encoded = base64.b64encode(path.read_bytes()).decode()
            payload = {"messages":[{"role":"user","content":[
                {"type":"input_audio","input_audio":{"data":encoded,"format":"wav"}},
                {"type":"text","text":prompt}]}],"temperature":0,"max_tokens":24}
            result = json.loads(post(args.root,"/v1/chat/completions",payload))
            answer = result["choices"][0]["message"]["content"]
            if not isinstance(answer,str) or answer.strip().strip(".!").casefold() != phrase.strip(".").casefold():
                raise ValueError("Expected %r, got %r" % (phrase, answer))
            return {"answer":answer}
        check("transcription_"+lang,transcription_check)
    print(json.dumps({"suite":"audio","failed":failures,"total":6}))
    return bool(failures)
if __name__ == "__main__":
    raise SystemExit(main())
