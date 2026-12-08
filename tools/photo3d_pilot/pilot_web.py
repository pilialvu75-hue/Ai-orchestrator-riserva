"""Loopback-only UI for the private Photo→3D pilot. Do not expose to the internet."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json, pathlib, secrets, tempfile, subprocess, sys, threading, re, time
from urllib.parse import urlparse
ROOT=pathlib.Path(__file__).resolve().parent
LIMIT=12*1024*1024
FILES={"anteprima-ritaglio.png":"image/png","modello.stl":"model/stl","modello-colore.glb":"model/gltf-binary","risultato.json":"application/json"}
WORK=tempfile.TemporaryDirectory(prefix="aivexus-foto3d-")
JOBS={}; LOCK=threading.Lock()

def run(token,photo,out,scale):
    args=[sys.executable,str(ROOT/"fit_photo.py"),str(photo),str(out)]
    if scale: args+=["--altezza-mm",str(scale)]
    try:
        p=subprocess.run(args,capture_output=True,encoding="utf-8",timeout=180,check=False)
        if p.returncode:
            error=next((x for x in p.stderr.splitlines() if x.startswith("Impossibile elaborare:")), "Il motore non ha completato il modello. Riprova con un’altra foto.")
            data={"stato":"errore","errore":error}
        else:
            data={"stato":"pronto","risultato":json.loads((out/"risultato.json").read_text(encoding="utf-8"))}
    except (OSError,ValueError,subprocess.TimeoutExpired):
        data={"stato":"errore","errore":"Il motore non ha completato il modello entro il limite."}
    finally:
        photo.unlink(missing_ok=True)
    with LOCK:JOBS[token]["risposta"]=data

class Handler(BaseHTTPRequestHandler):
    def send_bytes(self,p,status=200,mime="application/json",download=None):
        if not isinstance(p,bytes):p=json.dumps(p,ensure_ascii=False).encode()
        self.send_response(status);self.send_header("Content-Type",mime)
        self.send_header("Content-Length",str(len(p)));self.send_header("Cache-Control","no-store")
        self.send_header("X-Content-Type-Options","nosniff")
        self.send_header("Content-Security-Policy","default-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; form-action 'self'; base-uri 'none'")
        if download:self.send_header("Content-Disposition",f'attachment; filename="{download}"')
        self.end_headers();self.wfile.write(p)
    def is_local(self):
        return self.headers.get("Host")==f"127.0.0.1:{self.server.server_port}"
    def do_GET(self):
        if not self.is_local():return self.send_bytes({"errore":"Host non valido."},403)
        path=urlparse(self.path).path
        static={"/":("index.html","text/html; charset=utf-8"),"/app.js":("app.js","text/javascript; charset=utf-8")}
        if path in static:
            name,mime=static[path]
            return self.send_bytes((ROOT/"web"/name).read_bytes(),mime=mime)
        match=re.fullmatch(r"/api/foto3d/([0-9a-f]{24})(?:/([a-z0-9.-]+))?",path)
        if not match:return self.send_bytes({"errore":"Percorso non trovato."},404)
        token,name=match.groups()
        with LOCK:
            row=JOBS.get(token)
            if row:
                if not name:return self.send_bytes(row["risposta"])
                if name in FILES and row["risposta"].get("stato")=="pronto":
                    return self.send_bytes((row["out"]/name).read_bytes(),mime=FILES[name],
                                           download=name if name.endswith((".stl",".glb")) else None)
        return self.send_bytes({"errore":"Risultato non trovato."},404)
    def do_POST(self):
        if not self.is_local() or self.headers.get("Origin")!=f"http://127.0.0.1:{self.server.server_port}":
            return self.send_bytes({"errore":"Origine non valida."},403)
        if self.path!="/api/foto3d":
            return self.send_bytes({"errore":"Percorso non trovato."},404)
        if self.headers.get_content_type() not in ("image/jpeg","image/png","image/webp"):
            return self.send_bytes({"errore":"Usa JPEG, PNG o WebP."},415)
        try:
            n=int(self.headers.get("Content-Length","0"));scale=self.headers.get("X-Altezza-MM","")
            if scale and not 1<=float(scale)<=1000:raise ValueError()
        except ValueError:
            return self.send_bytes({"errore":"Altezza o dimensione non valida."},400)
        if not 0<n<=LIMIT:return self.send_bytes({"errore":"Foto vuota o oltre 12 MB."},413)
        now=time.monotonic(); token=secrets.token_hex(12)
        with LOCK:
            expired=[k for k,v in JOBS.items() if now-v["start"]>7200 and v["risposta"]["stato"]!="elaborazione"]
            for k in expired:
                import shutil
                shutil.rmtree(JOBS.pop(k)["out"].parent,ignore_errors=True)
            if any(j["risposta"]["stato"]=="elaborazione" for j in JOBS.values()):
                return self.send_bytes({"errore":"Un’altra foto è già in lavorazione."},409)
            if len(JOBS)>=12:
                return self.send_bytes({"errore":"Limite di prove raggiunto. Riavvia il laboratorio per pulire i risultati."},429)
            here=pathlib.Path(WORK.name)/token
            here.mkdir(mode=0o700)
            photo=here/"photo";out=here/"output"
            JOBS[token]={"out":out,"start":now,"risposta":{"stato":"elaborazione"}}
        try:
            self.connection.settimeout(15);blob=self.rfile.read(n)
            if len(blob)!=n:raise OSError()
            photo.write_bytes(blob)
        except OSError:
            with LOCK:JOBS.pop(token,None)
            return self.send_bytes({"errore":"Trasferimento non completato."},400)
        threading.Thread(target=run,args=(token,photo,out,scale),daemon=True).start()
        return self.send_bytes({"prova":token,"stato":"elaborazione"},202)

if __name__=="__main__":
    port=int(sys.argv[1]) if len(sys.argv)>1 else 8787
    print(f"http://127.0.0.1:{port}/",flush=True)
    with ThreadingHTTPServer(("127.0.0.1",port),Handler) as server:
        server.serve_forever()
