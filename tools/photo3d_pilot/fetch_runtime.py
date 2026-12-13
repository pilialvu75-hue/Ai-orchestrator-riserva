"""Install only the pinned public TripoSR assets; never downloads user photos."""
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256, file_digest
from pathlib import Path
import tarfile, tempfile, urllib.request, os

ROOT=Path(__file__).resolve().parent
URLs={
    "code.tgz":"https://codeload.github.com/VAST-AI-Research/TripoSR/tar.gz/107cefdc",
    "config.yaml":"https://huggingface.co/stabilityai/TripoSR/resolve/5b521936/config.yaml",
    "model.ckpt":"https://huggingface.co/stabilityai/TripoSR/resolve/5b521936/model.ckpt",
    "dino.json":"https://huggingface.co/facebook/dino-vitb16/resolve/main/config.json",
    "u2netp.onnx":"https://github.com/danielgatis/rembg/releases/download/v0.0.0/u2netp.onnx",
}
EXPECTED={line.split()[1]:line.split()[0] for line in (ROOT/"models.sha256").read_text().splitlines() if line.strip()}
LIMIT=1_700_000_000
dest=ROOT/"runtime"
dest.mkdir(exist_ok=True)

def hash_file(path):
    with path.open("rb") as f:
        return file_digest(f,"sha256").hexdigest()
def get(key):
    path=dest/key
    if path.exists() and hash_file(path)==EXPECTED[key]:
        print(f"{key}: già verificato",flush=True)
        return
    with tempfile.NamedTemporaryFile(dir=dest,prefix="download-",delete=False) as f:
        temporary=Path(f.name)
        try:
            secure=urllib.request.Request(URLs[key],headers={"User-Agent":"AIVEXUS-Foto3D-Pilot"})
            total=0; check=sha256()
            with urllib.request.urlopen(secure,timeout=40) as raw:
                if not raw.geturl().startswith("https://"):
                    raise ValueError(f"{key}: reindirizzamento non HTTPS")
                while chunk:=raw.read(1024*1024):
                    total+=len(chunk)
                    if total>LIMIT:raise ValueError(f"{key}: download troppo grande")
                    f.write(chunk);check.update(chunk)
            if check.hexdigest()!=EXPECTED[key]:raise ValueError(f"{key}: impronta SHA-256 non corrispondente")
            f.close()
            os.replace(temporary,path)
        finally:
            temporary.unlink(missing_ok=True)
    print(f"{key}: verificato",flush=True)

if __name__=="__main__":
    with ThreadPoolExecutor(max_workers=5) as pool:
        list(pool.map(get, URLs))
    installed=dest/"code"
    if not installed.exists():
        with tempfile.TemporaryDirectory(dir=dest) as tmp:
            with tarfile.open(dest/"code.tgz") as t:
                members=t.getmembers()
                top={Path(m.name).parts[0] for m in members}
                if len(top)!=1:raise ValueError("Archivio del progetto inatteso.")
                t.extractall(path=tmp,filter="data")
            source=Path(tmp)/top.pop()
            if not (source/"tsr/system.py").is_file():raise ValueError("Sorgente TripoSR incompleta.")
            os.replace(source,installed)
    print("Runtime verificato. Avvia con: python pilot_web.py")
