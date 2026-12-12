"""Experimental, offline AIVEXUS bridge: calibrated photos + silhouettes to STL/GLB."""
import argparse
import json
from pathlib import Path
import tempfile

import cv2 as cv
import numpy as np
from PIL import Image, UnidentifiedImageError

from check_charuco_pose import estimate, read_camera, target_board
from fit_multiview import build, read_views

MIN_COUNT=12
MAX_COUNT=40
MAX_WORK_PIXELS=100_000_000


def load_gray(path,size,formats,cap):
    if path.is_symlink() or not path.is_file() or not 0<path.stat().st_size<=cap:
        raise ValueError(f"{path.name}: file mancante o fuori limite.")
    try:
        with Image.open(path) as src:
            if src.format not in formats or src.size!=size or getattr(src,"n_frames",1)!=1:
                raise ValueError(f"{path.name}: formato o dimensione non corrispondenti.")
    except (UnidentifiedImageError,Image.DecompressionBombError) as error:
        raise ValueError(f"{path.name}: immagine non leggibile.") from error
    image=cv.imread(str(path),cv.IMREAD_GRAYSCALE|cv.IMREAD_IGNORE_ORIENTATION)
    if image is None or image.shape[::-1]!=size:
        raise ValueError(f"{path.name}: lettura della foto non riuscita.")
    return image


def prepare(photos,masks,camera,work,cols=5,rows=7,square=40,marker=20):
    frames=sorted(p for p in photos.iterdir() if p.suffix.lower() in {".jpg",".jpeg",".png"})
    if not MIN_COUNT<=len(frames)<=MAX_COUNT:
        raise ValueError(f"Servono da {MIN_COUNT} a {MAX_COUNT} foto della stessa serie.")
    if len({p.stem.casefold() for p in frames})!=len(frames):
        raise ValueError("Le foto della serie devono avere nomi distinti.")
    if camera.is_symlink() or not camera.is_file() or not 0<camera.stat().st_size<=65536:
        raise ValueError("File di calibrazione assente o fuori limite.")
    size,k,d=read_camera(camera)
    if size[0]*size[1]>4_000_000 or size[0]*size[1]*len(frames)>MAX_WORK_PIXELS:
        raise ValueError("Serie troppo grande per il laboratorio: usa una fotocamera calibrata in una modalità a risoluzione ridotta.")
    board=target_board(cols,rows,square,marker)
    new_k,_=cv.getOptimalNewCameraMatrix(k,d,size,0,size)
    mapx,mapy=cv.initUndistortRectifyMap(k,d,None,new_k,size,cv.CV_32FC1)
    # An out-of-frame source location is not background evidence. With alpha=0
    # the remapped viewport must have full source coverage, otherwise reject.
    px,py=mapx[2:-2,2:-2],mapy[2:-2,2:-2]
    if min(size)<100 or not np.isfinite(mapx).all() or not np.isfinite(mapy).all() or (
        px.min()<-.5 or py.min()<-.5 or px.max()>size[0]-.5 or py.max()>size[1]-.5):
        raise ValueError("Calibrazione non coerente con le dimensioni delle foto.")
    reproj=[]
    calibration=[]
    for frame in frames:
        mask_path=masks/(frame.stem+".png")
        gray=load_gray(frame,size,{"JPEG","PNG"},12*1024*1024)
        mask=load_gray(mask_path,size,{"PNG"},5*1024*1024)
        if not np.all((mask==0)|(mask==255)):
            raise ValueError(f"{mask_path.name}: esporta una maschera PNG binaria, oggetto bianco su nero.")
        try:
            pose=estimate(gray,board,k,d)
        except (ValueError,cv.error) as error:
            raise ValueError(f"{frame.name}: foglio di riferimento non affidabile; rifai lo scatto.") from error
        corrected=cv.remap(mask,mapx,mapy,cv.INTER_NEAREST,borderMode=cv.BORDER_CONSTANT,borderValue=0)
        if (not .003 < float((corrected>0).mean()) < .85 or
                corrected[0].any() or corrected[-1].any() or corrected[:,0].any() or corrected[:,-1].any()):
            raise ValueError(f"{frame.name}: sagoma assente, troppo grande o tagliata.")
        png=f"view-{len(calibration):03}.png"
        if not cv.imwrite(str(work/png),corrected):
            raise OSError("Scrittura della maschera rettificata non riuscita.")
        # OpenCV board axes point right/down/into the sheet. Use an upright
        # right-handed workspace (right/toward the printed top/up).
        rotation=np.asarray(pose["rotazione"])@np.diag([1.,-1.,-1.])
        translation=np.asarray(pose["traslazione_mm"])
        if (-rotation.T@translation)[2]<=1:
            raise ValueError(f"{frame.name}: la fotocamera non è sopra il riferimento.")
        values=np.r_[new_k.ravel(),rotation.ravel(),translation]
        calibration.append(png+" "+" ".join(f"{v:.12g}" for v in values))
        reproj.append(float(pose["errore_medio_px"]))
    path=work/"calibration.txt"
    path.write_text("\n".join(calibration)+"\n")
    return path,{"foto_con_posa":len(calibration),"errore_medio_riferimento_px":round(float(np.mean(reproj)),3),
                 "errore_massimo_riferimento_px":round(max(reproj),3)}


def run(photos,masks,camera,out,bounds,resolution=128,cols=5,rows=7,square=40,marker=20):
    if photos.resolve()==masks.resolve():
        raise ValueError("Tieni foto e maschere in due cartelle distinte.")
    with tempfile.TemporaryDirectory(prefix="aivexus-board-") as work:
        path,poses=prepare(photos,masks,camera,Path(work),cols,rows,square,marker)
        meta=build(read_views(path),bounds,2,resolution,1,out,units_mm=True)
        meta.update(poses, scala="millimetri_stimati_dal_riferimento")
        (out/"risultato.json").write_text(json.dumps(meta,ensure_ascii=False,indent=2))
    return meta


def cli():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("foto",type=Path)
    p.add_argument("maschere",type=Path)
    p.add_argument("calibrazione",type=Path)
    p.add_argument("destinazione",type=Path)
    p.add_argument("--limiti",type=float,nargs=6,required=True,help="xmin ymin zmin xmax ymax zmax in mm; x a destra, y verso il bordo alto, z sopra il foglio")
    p.add_argument("--risoluzione",type=int,default=128)
    p.add_argument("--colonne",type=int,default=5)
    p.add_argument("--righe",type=int,default=7)
    p.add_argument("--quadrato-mm",type=float,default=40)
    p.add_argument("--marcatore-mm",type=float,default=20)
    a=p.parse_args()
    try:
        print(json.dumps(run(a.foto,a.maschere,a.calibrazione,a.destinazione,
                              a.limiti,a.risoluzione,a.colonne,a.righe,a.quadrato_mm,a.marcatore_mm),ensure_ascii=False))
    except (ValueError,cv.error,OSError) as exc:
        p.exit(2,f"Serie non ricostruita: {exc}\n")


if __name__=="__main__":
    cli()
