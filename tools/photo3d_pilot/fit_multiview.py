"""Offline calibrated silhouette reconstruction, separate from the single-photo mode."""
import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import math
import time

import numpy as np
from PIL import Image
from scipy import ndimage
from skimage.measure import marching_cubes
import trimesh

MIN_VIEWS = 12
MAX_VIEWS = 80
MAX_MASK_PIXELS = 4_000_000


@dataclass(frozen=True)
class View:
    matrix: np.ndarray
    center: np.ndarray
    mask: np.ndarray


def read_views(path):
    if path.stat().st_size > 128_000:
        raise ValueError("File di calibrazione troppo lungo.")
    rows = path.read_text().splitlines()
    if not MIN_VIEWS <= len(rows) <= MAX_VIEWS:
        raise ValueError(f"Servono da {MIN_VIEWS} a {MAX_VIEWS} maschere calibrate.")
    seen, views = set(), []
    for line in rows:
        name, *numbers = line.split()
        if Path(name).name != name or name in seen or len(numbers) != 21:
            raise ValueError("Riga di calibrazione o nome maschera non valido.")
        seen.add(name)
        k, r, t = np.split(np.array(numbers, dtype=np.float64), [9, 18])
        k, r = k.reshape(3, 3), r.reshape(3, 3)
        if (not all(np.isfinite(z).all() for z in (k, r, t)) or
                not np.allclose(k[2], [0, 0, 1], atol=1e-4) or min(k[0,0], k[1,1]) <= 0 or
                not np.allclose(r.T@r, np.eye(3), atol=1e-3) or abs(np.linalg.det(r)-1)>1e-3):
            raise ValueError("Parametri non validi: servono fotocamere calibrate senza distorsione.")
        with Image.open(path.parent/name) as image:
            if image.format != "PNG" or image.width*image.height > MAX_MASK_PIXELS or min(image.size)<64:
                raise ValueError("Servono maschere PNG della dimensione originale.")
            mask = np.array(image.convert("L")) >= 128
        if not .003 < mask.mean() < .90:
            raise ValueError(f"Maschera vuota o non isolata: {name}.")
        views.append(View(k@np.column_stack([r, t]), -r.T@t, mask))
    return views


class CoverageGap(ValueError):
    """The largest uncovered arc, bounded by 1-based calibrated view numbers."""
    def __init__(self, gap_degrees, sectors, previous_view, next_view):
        self.gap_degrees = gap_degrees
        self.sectors = sectors
        self.previous_view = previous_view
        self.next_view = next_view
        if previous_view == next_view:
            hint = "Fotografa l’oggetto da più lati, non dalla stessa posizione."
        else:
            hint = (f"Parti da una foto circa a metà dell’arco scoperto tra le "
                    f"viste calibrate n. {previous_view} e n. {next_view}; "
                    "poi ripeti il controllo.")
        super().__init__(f"Copertura incompleta: arco senza viste di {gap_degrees:.0f}°. {hint}")


def coverage(views, middle, up):
    axes = [i for i in range(3) if i != up]
    xy = np.array([v.center[axes]-middle[axes] for v in views])
    selected = np.flatnonzero(np.linalg.norm(xy, axis=1) > 1e-8)
    if not len(selected):
        raise ValueError("Posizioni delle camere non distinte.")
    xy = xy[selected]
    angles = np.mod(np.arctan2(xy[:, 1], xy[:, 0]), 2*np.pi)
    order = np.argsort(angles, kind="stable")
    angles = angles[order]
    view_numbers = selected[order] + 1
    gaps = np.diff(np.r_[angles, angles[0] + 2*np.pi])
    largest = int(np.argmax(gaps))
    gap = math.degrees(float(gaps[largest]))
    sectors = len(np.unique((angles/(np.pi/4)).astype(int)))
    if gap > 100 or sectors < 6:
        raise CoverageGap(gap, sectors, int(view_numbers[largest]),
                          int(view_numbers[(largest+1) % len(view_numbers)]))
    return gap, sectors


def carve(views, bounds, up, resolution, miss):
    lo, hi = np.array(bounds,dtype=np.float64).reshape(2,3)
    spans = hi-lo
    if not np.isfinite(spans).all() or np.any(spans<=0) or min(spans)/max(spans)<.04:
        raise ValueError("Limiti di ricostruzione non validi.")
    if not 64 <= resolution <= 192 or not 0 <= miss <= 2:
        raise ValueError("Risoluzione o tolleranza fuori intervallo.")
    gap, sectors = coverage(views, (lo+hi)/2, up)
    step = spans.max()/(resolution-1)
    sizes = np.ceil(spans/step).astype(int)+1
    step_xyz = spans/(sizes-1)
    ijk = np.indices(tuple(sizes), dtype=np.int16).reshape(3,-1).T
    xyz = (ijk.astype(np.float32)*step_xyz+lo).astype(np.float32)
    rejection = np.zeros(len(xyz), dtype=np.uint8)
    visible = np.zeros_like(rejection)
    for view in views:
        ids = np.flatnonzero(rejection<=miss)
        if not len(ids):
            raise ValueError("Le sagome non si sovrappongono: controlla maschere e calibrazione.")
        p = xyz[ids] @ view.matrix[:,:3].astype(np.float32).T + view.matrix[:,3]
        valid = p[:,2]>1e-7
        pixels=np.zeros((len(ids),2),dtype=np.int32)
        pixels[valid] = np.floor(p[valid,:2]/p[valid,2,None]+.5).astype(np.int32)
        x,y = pixels.T
        h,w = view.mask.shape
        valid &= (x>=0)&(x<w)&(y>=0)&(y<h)
        q = ids[valid]
        visible[q] += 1
        rejection[q] += ~view.mask[y[valid],x[valid]]
        rejection[ids[p[:,2]<=1e-7]] = miss+1
    grid = ((rejection<=miss)&(visible>=max(8,math.ceil(.70*len(views))))).reshape(tuple(sizes))
    if grid.mean() < .001:
        raise ValueError("Nessuna sagoma 3D coerente: ricontrolla immagini e calibrazione.")
    if any(np.take(grid,i,axis=axis).any() for axis in range(3) for i in (0,-1)):
        raise ValueError("Volume tagliato ai bordi: allarga i limiti o acquisisci altre viste.")
    return grid,step_xyz,lo,{"viste":len(views),"settori_coperti":sectors,"arco_senza_viste_gradi":round(gap,2),
                            "dimensioni_griglia":sizes.tolist()}


def build(views, bounds, up, resolution, miss, output, height=None, *, units_mm=False):
    if height is not None and not 1<=height<=1000:
        raise ValueError("L’altezza deve essere compresa fra 1 e 1000 mm.")
    start=time.monotonic()
    grid, step, lo, meta = carve(views,bounds,up,resolution,miss)
    verts, faces, _, _ = marching_cubes(grid.astype(np.float32), level=.5, spacing=step, allow_degenerate=False)
    mesh = trimesh.Trimesh(verts+lo,faces,process=False)
    parts = mesh.split(only_watertight=False)
    # Reject large disconnected pieces rather than dropping a major part or bridging it.
    parts=sorted(parts,key=lambda p: len(p.faces),reverse=True)
    mesh=parts[0]
    discarded=sum(len(part.faces) for part in parts[1:])
    if discarded/(discarded+len(mesh.faces)) > .08:
        raise ValueError("Parti importanti scollegate: verifica maschere e copertura.")
    mesh.fix_normals()
    if not mesh.is_watertight or mesh.volume<=0:
        raise ValueError("La superficie non è chiusa.")
    if up == 1: mesh.apply_transform(trimesh.transformations.rotation_matrix(math.pi/2,[1,0,0]))
    elif up == 0: mesh.apply_transform(trimesh.transformations.rotation_matrix(-math.pi/2,[0,1,0]))
    if height is not None:mesh.apply_scale(height/mesh.extents[2])
    mesh.apply_translation([0,0,-mesh.bounds[0,2]])
    output.mkdir(mode=0o700,parents=True,exist_ok=False)
    mesh.export(output/"modello.stl")
    color=mesh.copy()
    if height is not None or units_mm:color.apply_scale(.001)
    color.apply_transform(trimesh.transformations.rotation_matrix(-math.pi/2,[1,0,0]))
    color.export(output/"modello.glb")
    meta.update(triangoli=len(mesh.faces), triangoli_scartati=discarded, chiuso=True,
                metodo="sagome_calibrate", altezza_mm=height,
                stato="bozza_da_verificare", prontezza_stampa="non_verificata",
                unita_stl="mm" if height is not None or units_mm else "arbitraria",
                ingombro_stl=np.round(mesh.extents,5).tolist(),
                secondi=round(time.monotonic()-start,2))
    (output/"risultato.json").write_text(json.dumps(meta,ensure_ascii=False,indent=2))
    return meta


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("calibrazione",type=Path,help="File K R t con maschere PNG nello stesso percorso")
    p.add_argument("destinazione",type=Path)
    p.add_argument("--limiti",type=float,nargs=6,required=True,metavar=("XMIN","YMIN","ZMIN","XMAX","YMAX","ZMAX"))
    p.add_argument("--su",choices=("x","y","z"),default="z")
    p.add_argument("--risoluzione",type=int,default=128)
    p.add_argument("--tolleranza-sagome",type=int,default=1)
    p.add_argument("--altezza-mm",type=float)
    a=p.parse_args()
    try:
        print(json.dumps(build(read_views(a.calibrazione),a.limiti,"xyz".index(a.su),
                         a.risoluzione,a.tolleranza_sagome,a.destinazione,a.altezza_mm),ensure_ascii=False))
    except (ValueError,OSError) as exc:
        p.exit(2,f"Ricostruzione respinta: {exc}\n")
