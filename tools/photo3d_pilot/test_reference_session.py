"""Known geometry captured in perspective with a synthetic printed reference."""
from itertools import product
import math
from pathlib import Path
import tempfile
import unittest

import cv2 as cv
import numpy as np
from scipy import ndimage
import trimesh

from check_charuco_pose import target_board
from fit_multiview import carve, read_views
from scan_reference_session import prepare, run

BOUNDS=[36,-204,-12,164,-76,151]
BOXES=[[54,-184,67,146,-96,75],[54,-104,73,146,-95,135]]
BOXES += [[x-4,y-4,2,x+4,y+4,70] for x,y in product((60,140),(-176,-104))]

def make_series(root):
    frames,masks=root/"photos",root/"masks"
    frames.mkdir();masks.mkdir()
    width,height=1000,800
    k=np.array([[850.,0.,500.],[0.,850.,400.],[0.,0.,1.]])
    d=np.array([[-.065,.013,.0007,-.0004,0.]])
    calib=root/"camera.yml"
    o=cv.FileStorage(str(calib),cv.FILE_STORAGE_WRITE)
    try:
        for key,val in {"image_width":width,"image_height":height,"camera_matrix":k,"distortion_coefficients":d}.items():
            o.write(key,val)
    finally:o.release()
    # Inverse of the scan step: turn ideal synthetic renders into distorted sensor images.
    y,x=np.indices((height,width),dtype=np.float32)
    pixels=np.dstack((x,y)).reshape(-1,1,2)
    src=cv.undistortPoints(pixels,k,d,P=k).reshape(height,width,2)
    board=target_board(9,11,40,20).generateImage((900,1100))
    boardpoints=np.array([[0,0,0],[360,0,0],[360,-440,0],[0,-440,0]])
    for i in range(24):
        a=math.tau*i/24
        c=np.array([100+420*math.cos(a),-140+420*math.sin(a),330 if i%2 else 410])
        f=np.array([100,-140,53])-c;f/=np.linalg.norm(f)
        side=np.cross(f,[0.,0.,1.]);side/=np.linalg.norm(side)
        rot=np.array([side,np.cross(f,side),f]); translation=-rot@c
        def project(p):
            x=(np.asarray(p)@rot.T+translation)@k.T
            return x[:,:2]/x[:,2,None]
        warp=cv.getPerspectiveTransform(np.float32([[0,0],[900,0],[900,1100],[0,1100]]),
                                       project(boardpoints).astype(np.float32))
        im=cv.warpPerspective(board,warp,(width,height),borderValue=255)
        mask=np.zeros((height,width),np.uint8)
        for coords in BOXES:
            lo,hi=np.array(coords).reshape(2,3)
            pts=list(product(*zip(lo,hi)))
            hull=cv.convexHull(np.rint(project(pts)).astype(np.int32))
            cv.fillConvexPoly(mask,hull,255)
        im[mask>0]=72
        im=cv.remap(im,src,None,cv.INTER_LINEAR,borderMode=cv.BORDER_CONSTANT,borderValue=255)
        mask=cv.remap(mask,src,None,cv.INTER_NEAREST,borderMode=cv.BORDER_CONSTANT,borderValue=0)
        name=f"view-{i:02}.png"
        assert cv.imwrite(str(frames/name),im)
        assert cv.imwrite(str(masks/name),mask)
    return frames,masks,calib

class ScanTest(unittest.TestCase):
    def test_end_to_end_and_missing_reference(self):
        with tempfile.TemporaryDirectory() as work:
            folder=Path(work)
            photos,masks,cam=make_series(folder)
            out=folder/"result"
            meta=run(photos,masks,cam,out,BOUNDS,108,cols=9,rows=11)
            self.assertEqual(meta["foto_con_posa"],24)
            self.assertEqual(meta["unita_stl"],"mm")
            self.assertLess(meta["errore_massimo_riferimento_px"],1.5)
            model=trimesh.load_mesh(out/"modello.stl")
            self.assertTrue(model.is_watertight)
            self.assertLess(abs(model.extents[2]-133),8)
            gltf=trimesh.load(out/"modello.glb",force="mesh")
            self.assertAlmostEqual(max(gltf.extents),max(model.extents)/1000,places=5)
            self.assertEqual({p.name for p in out.iterdir()},{"modello.stl","modello.glb","risultato.json"})
            prep=folder/"prep";prep.mkdir()
            path,_=prepare(photos,masks,cam,prep,cols=9,rows=11)
            grid,_,_,_=carve(read_views(path),BOUNDS,2,108,1)
            j=int(round((22-BOUNDS[2])/(BOUNDS[5]-BOUNDS[2])*(grid.shape[2]-1)))
            labs,n=ndimage.label(grid[:,:,j])
            areas=np.bincount(labs.ravel())[1:]
            self.assertEqual(int((areas>=8).sum()),4)
            self.assertGreater(n,0)
            cv.imwrite(str(photos/"view-00.png"),np.full((800,1000),170,np.uint8))
            with self.assertRaisesRegex(ValueError,"foglio di riferimento non affidabile"):
                run(photos,masks,cam,folder/"reject",BOUNDS,108,cols=9,rows=11)
            self.assertFalse((folder/"reject").exists())

if __name__=="__main__":
    unittest.main()
