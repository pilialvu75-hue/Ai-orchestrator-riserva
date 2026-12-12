"""Private, offline photo-to-mesh pilot; requires local pinned TripoSR files."""
from pathlib import Path
import argparse, sys, os, time, json, types, math, zipfile
ROOT = Path(os.environ.get("AIVEXUS_MODEL_HOME", Path(__file__).parent / "runtime")).resolve()
os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1")
sys.path[:0] = [str(ROOT / "extras"), str(ROOT / "deps"), str(ROOT / "code")]
os.environ.setdefault("HF_HOME",str(ROOT / ".cache"))
os.environ.setdefault("OMP_NUM_THREADS","6")
os.environ.setdefault("MKL_NUM_THREADS","6")
import numpy as np
from PIL import Image, ImageOps, UnidentifiedImageError
from pillow_heif import register_heif_opener
register_heif_opener(thumbnails=False, depth_images=False)
from skimage.measure import marching_cubes
from scipy import ndimage
import torch
import trimesh
from omegaconf import OmegaConf

# Reconstruct the official neural density with reference CPU marching cubes.
cube = types.ModuleType("torchmcubes")
def extract(level, threshold):
    v, f, _, _ = marching_cubes(level.detach().cpu().contiguous().numpy(), level=threshold, allow_degenerate=False)
    return torch.from_numpy(v[:,::-1].copy()), torch.from_numpy(f.astype(np.int64, copy=True))
cube.marching_cubes = extract
sys.modules["torchmcubes"] = cube
sys.modules["rembg"] = types.ModuleType("rembg")  # the external segmenter below controls all image I/O
import tsr.models.tokenizers.image as tokenizer
from tsr.system import TSR
from tsr.utils import resize_foreground

def segment(im):
    import onnxruntime as ort
    so = ort.SessionOptions()
    so.intra_op_num_threads = 2
    so.inter_op_num_threads = 1
    model = ort.InferenceSession(str(ROOT / "u2netp.onnx"), so, providers=["CPUExecutionProvider"])
    x = np.asarray(im.convert("RGB").resize((320,320),Image.Resampling.LANCZOS), dtype=np.float32)
    x /= max(float(x.max()),1)
    x = (x - np.array([.485,.456,.406],dtype=np.float32)) / np.array([.229,.224,.225],dtype=np.float32)
    y = model.run(None,{model.get_inputs()[0].name:x.transpose(2,0,1)[None]})[0][0,0]
    lo, hi = float(y.min()), float(y.max())
    if not np.isfinite(y).all() or hi-lo<.08:
        raise ValueError("Non riesco a distinguere il soggetto. Riprova con uno sfondo semplice.")
    y = (y-lo)/(hi-lo)
    labels,n=ndimage.label(y>.40)
    area=np.bincount(labels.flatten())
    area[0]=0
    if n==0 or area.max()<200 or area.max()>88000:
        raise ValueError("Ritaglio senza un soggetto distinto. Riprova con un oggetto isolato.")
    main=ndimage.binary_dilation(labels==area.argmax(),iterations=2)
    y=np.where(main,np.minimum(y*1.12,1.0),0)
    out=im.convert("RGBA")
    out.putalpha(Image.fromarray((y*255).astype(np.uint8)).resize(im.size,Image.Resampling.LANCZOS))
    return out

def trim_dark_matte(image):
    """Trim long, paired near-black margins, not an ordinary dark object."""
    if image.getchannel("A").getextrema()[0] != 255:
        return image, False
    sample = image.copy()
    sample.thumbnail((640, 640), Image.Resampling.BOX)
    probe = np.asarray(sample.convert("RGB")).max(axis=2)
    def inset(is_dark):
        n = len(is_dark)
        non_dark = np.flatnonzero(~is_dark)
        if not len(non_dark):
            return 0, 0
        left, right = int(non_dark[0]), n - 1 - int(non_dark[-1])
        if min(left, right) < .065*n or left+right > .57*n or abs(left-right) > .075*n:
            return 0, 0
        core = is_dark[left:n-right]
        if len(core) == 0 or core.mean() > .15:
            return 0, 0
        return left, right
    top, bottom = inset((probe <= 14).mean(axis=1) >= .995)
    left, right = inset((probe <= 14).mean(axis=0) >= .995)
    if not any((top, bottom, left, right)):
        return image, False
    # Keep one sample pixel of padding to avoid trimming the actual content.
    mx, my = image.width/sample.width, image.height/sample.height
    lower = lambda n,m: max(0,math.floor((n-1)*m))
    box = (lower(left,mx),lower(top,my),image.width-lower(right,mx),image.height-lower(bottom,my))
    return image.crop(box), True

def prepare(path, preprocessed):
    if path.stat().st_size>12*1024*1024:
        raise ValueError("Foto troppo grande: massimo 12 MB.")
    with Image.open(path) as src:
        if src.format not in {"JPEG","PNG","WEBP","HEIF"}:
            raise ValueError("Formato non supportato: scegli JPEG, PNG, WebP o HEIC.")
        if src.width*src.height>24_000_000 or min(src.width,src.height)<64:
            raise ValueError("Risoluzione non supportata: tra 64 pixel per lato e 24 megapixel.")
        rgba=ImageOps.exif_transpose(src).convert("RGBA")
    rgba, matte_trimmed = trim_dark_matte(rgba)
    rgba.thumbnail((960,960),Image.Resampling.LANCZOS)
    lo,hi=rgba.getchannel("A").getextrema()
    if hi==0:
        raise ValueError("La foto è completamente trasparente.")
    if lo==255:
        rgba=segment(rgba)
    alpha=rgba.getchannel("A").point(lambda x:0 if x<12 else x)
    if alpha.getbbox() is None:
        raise ValueError("Soggetto vuoto dopo lo scontorno.")
    rgba.putalpha(alpha)
    rgba.thumbnail((512,512),Image.Resampling.LANCZOS)
    rgba=resize_foreground(rgba,.85)
    colored=Image.new("RGBA",rgba.size,(128,128,128,255)); colored.alpha_composite(rgba)
    colored=colored.convert("RGB");colored.save(preprocessed)
    return colored, matte_trimmed

def make(photo,out,mm=None):
    if mm is not None and (not math.isfinite(mm) or not 1<=mm<=1000):
        raise ValueError("Inserisci un’altezza tra 1 e 1000 mm.")
    torch.set_num_threads(6)
    torch.set_num_interop_threads(2)
    out.mkdir(parents=True,exist_ok=False)
    print("fase:scontorno",flush=True)
    t0=time.perf_counter()
    img,matte_trimmed=prepare(photo,out/"anteprima-ritaglio.png")
    t1=time.perf_counter()
    cfg=OmegaConf.load(ROOT/"config.yaml"); OmegaConf.resolve(cfg)
    tokenizer.hf_hub_download=lambda **_:str(ROOT/"dino.json")
    print("fase:motore",flush=True)
    model=TSR(cfg)
    weights=torch.load(ROOT/"model.ckpt",map_location="cpu",mmap=True,weights_only=True)
    model.load_state_dict(weights,strict=True); del weights
    model.eval();model.renderer.set_chunk_size(8192)
    print("fase:ricostruzione",flush=True)
    with torch.inference_mode():
        scene=model([img],device="cpu")
        mesh=model.extract_mesh(scene,has_vertex_color=True,resolution=96)[0]
    print("fase:verifica",flush=True)
    if len(mesh.faces)<100 or not np.isfinite(mesh.vertices).all():
        raise ValueError("La foto non ha prodotto un modello valido.")
    generated_faces=len(mesh.faces)
    components=mesh.split(only_watertight=False)
    if len(components)>1:
        mesh=max(components,key=lambda x:len(x.faces))
    if mesh.volume<0: mesh.invert()
    mesh.fix_normals()
    if not mesh.is_watertight or mesh.volume<=0:
        raise ValueError("La superficie non è chiusa: prova un’altra foto prima di stampare.")
    if mm is not None:
        if mesh.extents[2]<1e-6:
            raise ValueError("Altezza del modello non valida.")
        mesh.apply_scale(mm/mesh.extents[2])
    mesh.apply_translation([0,0,-mesh.bounds[0,2]])
    mesh.export(out/"modello.stl")
    color=mesh.copy()
    # glTF uses meters and Y-up. STL uses Z-up and bare numeric vertices.
    if mm is not None:color.apply_scale(.001)
    color.apply_transform(trimesh.transformations.rotation_matrix(-math.pi/2,[1,0,0]))
    color.export(out/"modello-colore.glb")
    meta=dict(triangoli=len(mesh.faces),superficie_chiusa=True,altezza_mm=mm,
              ingombro_stl=np.round(mesh.extents,4).tolist(),componenti_rimosse=len(components)-1,
              percentuale_facce_scartate=round(max(0,1-len(mesh.faces)/generated_faces)*100,1),
              bande_nere_rimosse=matte_trimmed,
              preparazione_secondi=round(t1-t0,2),totale_secondi=round(time.perf_counter()-t0,2))
    (out/"risultato.json").write_text(json.dumps(meta,ensure_ascii=False,indent=2),encoding="utf-8")
    with zipfile.ZipFile(out/"progetto-3d.zip","w",compression=zipfile.ZIP_DEFLATED) as z:
        for name in ("modello.stl","modello-colore.glb","risultato.json"):
            z.write(out/name,name)
        advice="Bozza generata da una singola foto: parti visibili o nascoste possono mancare o essere deformate. Controlla forma, orientamento e supporti nello slicer."
        scale=(f"Altezza impostata: {mm:g} mm." if mm is not None else "Scala non impostata. Imposta almeno una misura reale prima della stampa.")
        z.writestr("LEGGIMI.txt",f"{scale}\n{advice}\nLa foto e il suo ritaglio non sono inclusi.\n")
    print(json.dumps(meta,ensure_ascii=False),flush=True)

if __name__=="__main__":
    p=argparse.ArgumentParser()
    p.add_argument("foto",type=Path);p.add_argument("destinazione",type=Path);p.add_argument("--altezza-mm",type=float)
    a=p.parse_args()
    try:make(a.foto,a.destinazione,a.altezza_mm)
    except (ValueError,UnidentifiedImageError,Image.DecompressionBombError) as e:
        print(f"Impossibile elaborare: {e}",file=sys.stderr,flush=True)
        sys.exit(2)
