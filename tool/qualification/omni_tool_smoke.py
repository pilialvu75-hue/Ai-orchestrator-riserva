#!/usr/bin/env python3
"""Exercise structured arithmetic tool selection and grounded continuation."""
import argparse
import json
import time
import urllib.request

TOOL = {"type":"function","function":{"name":"multiply","description":"Return the exact product of two integer operands.","parameters":{"type":"object","properties":{"a":{"type":"integer"},"b":{"type":"integer"}},"required":["a","b"],"additionalProperties":False}}}

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default="http://127.0.0.1:18080")
    args = parser.parse_args()
    def chat(messages):
        payload = {"messages":messages,"tools":[TOOL],"temperature":0,"max_tokens":128}
        request = urllib.request.Request(args.root+"/v1/chat/completions",data=json.dumps(payload).encode(),headers={"Content-Type":"application/json"})
        with urllib.request.urlopen(request,timeout=180) as response:
            return json.load(response)["choices"][0]["message"]
    failures = []
    for case, prompt, a, b in [
        ("tool_fr","Utilise obligatoirement l'outil multiply pour calculer 17 fois 48. Après réception du résultat, réponds uniquement par le nombre.",17,48),
        ("tool_it","Usa obbligatoriamente lo strumento multiply per calcolare 23 per 37. Dopo il risultato, rispondi solo con il numero.",23,37)
    ]:
        start = time.monotonic()
        try:
            messages = [{"role":"user","content":prompt}]
            assistant = chat(messages)
            calls = assistant.get("tool_calls") or []
            if len(calls) != 1 or calls[0]["function"]["name"] != "multiply":
                raise ValueError("Missing or unexpected tool call: "+repr(calls))
            call = calls[0]
            operands = json.loads(call["function"]["arguments"])
            if set(operands) != {"a","b"} or any(type(v) is not int for v in operands.values()) or sorted(operands.values()) != sorted((a,b)):
                raise ValueError("Wrong operands: "+repr(operands))
            exact = operands["a"] * operands["b"]
            messages.extend([assistant,{"role":"tool","tool_call_id":call["id"],"content":str(exact)}])
            final = chat(messages)
            answer = final.get("content")
            if final.get("tool_calls") or not isinstance(answer,str) or answer.strip() != str(exact):
                raise ValueError("Tool result was not respected: "+repr(final))
            print(json.dumps({"case":case,"pass":True,"answer":answer,"elapsed_s":round(time.monotonic()-start,3)}),flush=True)
        except Exception as error:
            failures.append(case)
            print(json.dumps({"case":case,"pass":False,"error":str(error),"elapsed_s":round(time.monotonic()-start,3)}),flush=True)
    print(json.dumps({"suite":"tool_calling","total":2,"failed":failures}))
    return bool(failures)
if __name__ == "__main__":
    raise SystemExit(main())
