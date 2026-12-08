"""Reproducible, offline benchmark after intentionally fetching public fixtures.

    python benchmark_photo.py --fetch-public /path/inputs
    python benchmark_photo.py /path/inputs /path/new-results

Only technical metrics are automatic. Compare all four views manually for fidelity.
"""
import argparse, concurrent.futures, hashlib, json, struct, subprocess, sys
from pathlib import Path
from urllib.parse import quote
from urllib.request import Request, urlopen

FIXTURES={
 "bici.jpg":("Cykel.JPG","dd416fe3c5c5514920ff432823019578c0ea35a485f549d18f532772556c8e42"),
 "papera.jpg":("Yellow Rubber Duck.jpg","1d9021834d9a4a986138ebbf4805aeaf3e3305f750b001663603291bb8d22dad"),
 "sedia-legno.jpg":("Eames Wood Chair.jpg","a3a5d3079c8a856a0bf36e50cc8712303924bcb536e684a046c829691d3fa8bc"),
 "sedia.jpg":("Chair by Pierre Jeanneret (PJ-SI-06-A), P! Galerie.jpg","6479c11bc991f75d7d1de2add5c922795eba22f93b9c00942dcbf5dd6bb8c758"),
 "tazza.jpg":("White Ceramic Mug Filled With Coffee Beside Coffee Beans (43087322071).jpg","b2166d1ebfd7bd26f2ac157d2b7d865a35252d2239a60a2074e5b37523c5eec3"),
 "peluche.jpg":("captured.jpeg","c6eb2768703a0e3d6034daa7fd5e0b286450b1077a90f36da8110749bb1cb8a8"),
 "controllo-sedia.png":("chair.png","2503c12a74419d91a4c6c9f1affc48fee6e2b8b9091956ca6211e91ada57b5bf"),
 "controllo-teiera.png":("teapot.png","66b0b8f7dd759e97d20665999885e0548f96c95dadee6bf9762ccd877c596b8c"),
}
CONTROL_NAMES={"peluche.jpg","controllo-sedia.png","controllo-teiera.png"}
ROOT=Path(__file__).resolve().parent
LIMIT=12*1024*1024
def digest(data):
    return hashlib.sha256(data).hexdigest()
def get_url(name, title):
    if name in CONTROL_NAMES:
        return f"https://raw.githubusercontent.com/VAST-AI-Research/TripoSR/107cefdc/examples/{title}"
    text=title.replace(" ","_")
    slug=hashlib.md5(text.encode(),usedforsecurity=False).hexdigest()
    return f"https://upload.wikimedia.org/wikipedia/commons/{slug[0]}/{slug[:2]}/{quote(text)}"
def read_fixture(path, digest_expected):
    if not path.is_file() or path.stat().st_size>LIMIT or digest(path.read_bytes())!=digest_expected:
        raise ValueError(f"{path.name}: fixture mancante o diversa dal riferimento")
def fetch(dest):
    dest.mkdir(parents=True,exist_ok=True)
    for name,(title,expected) in FIXTURES.items():
        path=dest/name
        if not path.exists():
            req=Request(get_url(name,title),headers={"User-Agent":"AIVEXUS-Foto3D-QA/1.0"})
            with urlopen(req,timeout=30) as reply:
                if not reply.geturl().startswith("https://"):
                    raise ValueError(f"{name}: reindirizzamento non HTTPS")
                data=reply.read(LIMIT+1)
            if len(data)>LIMIT or digest(data)!=expected:
                raise ValueError(f"{name}: sorgente non corrispondente")
            path.write_bytes(data)
        read_fixture(path,expected)
def run(source,out,name):
    sub=out/Path(name).stem
    cmd=[sys.executable,str(ROOT/"fit_photo.py"),str(source/name),str(sub),"--altezza-mm","80"]
    try:
        p=subprocess.run(cmd,capture_output=True,text=True,timeout=150)
        (out/(sub.name+".log")).write_text(p.stdout+p.stderr,encoding="utf-8")
        if p.returncode!=0:return {"file":name,"esporta":False}
        meta=json.loads((sub/"risultato.json").read_text())
        stl=(sub/"modello.stl").read_bytes()
        count=struct.unpack_from("<I",stl,80)[0]
        if (len(stl)!=84+50*count or count!=meta["triangoli"] or
            not meta["superficie_chiusa"] or abs(meta["ingombro_stl"][2]-80)>0.001 or
            (sub/"modello-colore.glb").read_bytes()[:4]!=b"glTF"):
            raise ValueError("invalid output")
        faces=struct.iter_unpack("<12fH",stl[84:])
        heights=[face[z] for face in faces for z in (5,8,11)]
        if abs(min(heights))>0.001 or abs(max(heights)-80)>0.001:
            raise ValueError("invalid measured height")
        return {"file":name,"esporta":True,**meta,"fedelta":"non valutata automaticamente"}
    except (OSError,ValueError,KeyError,struct.error,subprocess.TimeoutExpired):
        return {"file":name,"esporta":False}
def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fetch-public",action="store_true")
    parser.add_argument("--jobs",type=int,choices=(1,2),default=1)
    parser.add_argument("input",type=Path)
    parser.add_argument("output",type=Path,nargs="?")
    a=parser.parse_args()
    if a.fetch_public:
        fetch(a.input)
    if a.output is None:
        if not a.fetch_public:parser.error("specificare una directory risultati")
        return
    for name,(_,expected) in FIXTURES.items():
        read_fixture(a.input/name,expected)
    a.output.mkdir(parents=True,exist_ok=False)
    with concurrent.futures.ThreadPoolExecutor(a.jobs) as pool:
        rows=list(pool.map(lambda name:run(a.input.resolve(),a.output.resolve(),name),FIXTURES))
    (a.output/"benchmark.json").write_text(json.dumps(rows,ensure_ascii=False,indent=2),encoding="utf-8")
    print(f"{sum(r['esporta'] for r in rows)}/{len(rows)} esportati; la fedeltà richiede revisione visiva.")
if __name__=="__main__":
    main()
