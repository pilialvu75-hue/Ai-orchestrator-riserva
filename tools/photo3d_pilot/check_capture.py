"""Experimental local pose diagnostic. It does not create masks or a 3D model."""
import argparse
from hashlib import file_digest
import json
from pathlib import Path
import tempfile

from PIL import Image, UnidentifiedImageError
import pycolmap

EXTENSIONS={".jpg",".jpeg",".png"}
MIN_IMAGES=12
MAX_IMAGES=48
IMAGE_LIMIT=12*1024*1024


def check_folder(folder):
    candidates=sorted(p for p in folder.iterdir() if p.suffix.lower() in EXTENSIONS)
    if not MIN_IMAGES<=len(candidates)<=MAX_IMAGES:
        return {"stato":"altre_foto_necessarie","foto":len(candidates),"minimo":MIN_IMAGES,"massimo":MAX_IMAGES}
    if any(p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=IMAGE_LIMIT for p in candidates):
        raise ValueError("File vuoto, troppo grande o non locale.")
    seen=set()
    for file in candidates:
        try:
            with Image.open(file) as im:
                if im.format not in {"JPEG","PNG"} or im.width*im.height > 24_000_000 or min(im.size)<200:
                    raise ValueError("Formato o risoluzione non supportati.")
            with file.open("rb") as stream:
                seen.add(file_digest(stream,"sha256").digest())
        except (UnidentifiedImageError,Image.DecompressionBombError) as error:
            raise ValueError("Una delle immagini non è valida.") from error
    if len(seen)!=len(candidates):
        return {"stato":"foto_duplicate","foto":len(candidates),"uniche":len(seen),"mesh_generata":False}
    names=[p.name for p in candidates]
    with tempfile.TemporaryDirectory(prefix="aivexus-sfm-") as work:
        scratch=Path(work)
        db=scratch/"poses.db"
        maps=scratch/"models"
        maps.mkdir()
        extract=pycolmap.FeatureExtractionOptions()
        extract.max_image_size=1280
        extract.num_threads=4
        extract.sift.max_num_features=3200
        reader=pycolmap.ImageReaderOptions()
        reader.camera_model="SIMPLE_RADIAL"
        pycolmap.extract_features(db,folder,image_names=names,camera_mode=pycolmap.CameraMode.SINGLE,
                                  reader_options=reader,extraction_options=extract,device=pycolmap.Device.cpu)
        match=pycolmap.FeatureMatchingOptions()
        match.num_threads=4
        pycolmap.match_exhaustive(db,matching_options=match,device=pycolmap.Device.cpu)
        mapper=pycolmap.IncrementalPipelineOptions()
        mapper.num_threads=4
        mapper.max_runtime_seconds=90
        mapper.min_model_size=6
        models=pycolmap.incremental_mapping(db,folder,maps,options=mapper)
        picked=max(models.values(),key=lambda m:m.num_reg_images(),default=None)
        registered=picked.num_reg_images() if picked is not None else 0
        error=round(picked.compute_mean_reprojection_error(),3) if registered else None
        points=picked.num_points3D() if registered else 0
        good=registered>=MIN_IMAGES and registered/len(candidates)>=.75 and points>=100 and error is not None and error<=3
        return {"stato":"pose_stimate_da_verificare" if good else "pose_insufficienti",
                "foto":len(candidates),"registrate":registered,"punti":points,"errore_medio_px":error,
                "copertura_e_scontorno_verificati":False,"mesh_generata":False}


def cli():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("foto",type=Path)
    a=p.parse_args()
    try:
        # Keep COLMAP logs on stderr. Only the aggregate JSON leaves the diagnostic.
        print(json.dumps(check_folder(a.foto),ensure_ascii=False))
    except (ValueError,OSError) as exc:
        p.exit(2,f"Serie non valida: {exc}\n")


if __name__=="__main__":
    cli()
