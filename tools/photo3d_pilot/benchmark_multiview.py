"""Public Middlebury SparseRing benchmark. The archives are fetched separately."""
import argparse
from hashlib import file_digest
from io import BytesIO
import json
from pathlib import Path
import re
import zipfile

import numpy as np
from PIL import Image
from scipy import ndimage
import trimesh

from fit_multiview import build, read_views

ARCHIVE_SHA256 = {
    "dino":"64b82733c560678b9a7a9e11560ff9d8486468fcf593acd5ebfea03d5da3eac2",
    "temple":"b4684adcfda53b47b0964355b4142c53cb28940bbb448e0e974f92748e428de9",
}

BOUNDS = {
    "dino": ((-.061897,-.018874,-.057845),(.010897,.068227,.015495)),
    "temple": ((-.073568,.021728,-.012445),(.028855,.181892,.062736)),
}


def prepare(archive, name, folder):
    with archive.open("rb") as stream:
        if file_digest(stream,"sha256").hexdigest()!=ARCHIVE_SHA256[name]:
            raise ValueError("L’archivio non corrisponde al set pubblico verificato.")
    folder.mkdir(mode=0o700,parents=True,exist_ok=False)
    prefix=name+"SparseRing"
    with zipfile.ZipFile(archive) as z:
        param=z.read(f"{prefix}/{name}SR_par.txt").decode("ascii").splitlines()
        count=int(param[0])
        if count!=16 or len(param)!=count+1:
            raise ValueError("Archivio SparseRing inatteso.")
        for line in param[1:]:
            basename=line.split()[0]
            if not re.fullmatch(rf"{name}SR\d{{4}}\.png",basename):
                raise ValueError("Nome foto inatteso.")
            with Image.open(BytesIO(z.read(f"{prefix}/{basename}"))) as image:
                if image.size != (640,480):raise ValueError("Foto inattesa.")
                rgb=np.asarray(image.convert("RGB"))
            ink=rgb.max(axis=2)>28
            ink=ndimage.binary_closing(ink,iterations=2)
            pieces,n=ndimage.label(ink)
            bins=np.bincount(pieces.ravel());bins[0]=0
            if not n:raise ValueError("Sagoma assente.")
            ink=ndimage.binary_dilation(ndimage.binary_fill_holes(pieces==bins.argmax()),iterations=2)
            Image.fromarray(ink.astype(np.uint8)*255).save(folder/basename)
    calibration=folder/"calibration.txt"
    calibration.write_text("\n".join(param[1:])+"\n")
    return calibration


def main():
    q=argparse.ArgumentParser(description=__doc__)
    q.add_argument("name",choices=BOUNDS)
    q.add_argument("archive",type=Path)
    q.add_argument("out",type=Path)
    a=q.parse_args()
    file=prepare(a.archive,a.name,a.out/"masks")
    lo,hi=np.array(BOUNDS[a.name]);margin=(hi-lo)*.22
    views=read_views(file)
    try:
        meta=build(views,np.r_[lo-margin,hi+margin],1,144,2,a.out/"model",80)
    except ValueError as exc:
        # Simple black-background masks capture the Temple turntable along with the model.
        # This is a refusal regression, not a reconstruction success.
        if a.name!="temple" or "tagliato ai bordi" not in str(exc):
            raise
        assert not (a.out/"model"/"modello.stl").exists()
        print(json.dumps({"esito":"rifiuto_atteso","viste":len(views),"motivo":str(exc)},ensure_ascii=False))
        return
    if a.name=="temple":
        raise AssertionError("Il supporto della scena non è stato isolato: atteso rifiuto.")
    model=trimesh.load_mesh(a.out/"model"/"modello.stl")
    assert model.is_watertight and len(model.split())==1 and abs(model.extents[2]-80)<1e-4
    try:build(views[:4],np.r_[lo-margin,hi+margin],1,64,1,a.out/"must_reject",80)
    except ValueError:pass
    else:raise AssertionError("Aspettata copertura insufficiente")
    print(json.dumps(meta,ensure_ascii=False))


if __name__=="__main__":
    main()
