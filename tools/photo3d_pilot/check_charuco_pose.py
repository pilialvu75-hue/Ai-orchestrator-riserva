"""Experimental, offline reference-board pose. Does not reconstruct a mesh."""
import argparse
import json
from pathlib import Path

import cv2 as cv
import numpy as np


def target_board(cols, rows, square_mm, marker_mm, legacy=False):
    if (not 3<=cols<=12 or not 3<=rows<=12 or
            not 2 <= marker_mm < square_mm <= 500):
        raise ValueError("Griglia o misure del riferimento non valide.")
    board=cv.aruco.CharucoBoard((cols,rows),square_mm,marker_mm,
                               cv.aruco.getPredefinedDictionary(cv.aruco.DICT_6X6_250))
    board.setLegacyPattern(legacy)
    return board


def read_camera(path):
    fs=cv.FileStorage(str(path),cv.FILE_STORAGE_READ)
    if not fs.isOpened():raise ValueError("File di calibrazione assente.")
    try:
        size=tuple(int(fs.getNode(key).real()) for key in ("image_width","image_height"))
        k=fs.getNode("camera_matrix").mat()
        d=fs.getNode("distortion_coefficients").mat()
    finally:
        fs.release()
    if (k is None or k.shape!=(3,3) or not np.isfinite(k).all()
        or d is None or not np.isfinite(d).all() or d.size not in (4,5,8,12,14)
        or min(size)<100 or min(k[0,0],k[1,1])<=0 or not np.allclose(k[2],[0,0,1])):
        raise ValueError("Calibrazione non valida.")
    return size,k,d


def estimate(im, board, k, d):
    params=cv.aruco.CharucoParameters()
    params.cameraMatrix=k
    params.distCoeffs=d
    detector=cv.aruco.CharucoDetector(board,params)
    corners,ids,_,_=detector.detectBoard(im)
    n=0 if ids is None else len(ids)
    if n<6 or board.checkCharucoCornersCollinear(ids):
        raise ValueError(f"Riferimento non leggibile: {n} angoli, ne servono almeno 6 non allineati.")
    points,pixels=board.matchImagePoints(corners,ids)
    ok, r, t, inliers=cv.solvePnPRansac(points,pixels,k,d,iterationsCount=120,reprojectionError=2.5,
                                    confidence=.99,flags=cv.SOLVEPNP_ITERATIVE)
    threshold=max(6,int(np.ceil(.75*n)))
    used=0 if inliers is None else len(inliers)
    if not ok or used<threshold:
        # ChArUco is planar: the generic RANSAC initializer can be unstable
        # on that geometry. Check both planar solutions, not just the first.
        _, rots, trans, _=cv.solvePnPGeneric(points,pixels,k,d,flags=cv.SOLVEPNP_IPPE)
        candidates=[]
        for rr,tt in zip(rots,trans):
            rotation,_=cv.Rodrigues(rr)
            depth=(points.reshape(-1,3)@rotation.T+tt.ravel())[:,2]
            projected,_=cv.projectPoints(points,rr,tt,k,d)
            error=np.linalg.norm(projected.reshape(-1,2)-pixels.reshape(-1,2),axis=1)
            keep=np.flatnonzero(np.isfinite(error)&(error<=2.5)&(depth>0))
            if len(keep)>=threshold:
                candidates.append((-len(keep),float(np.median(error[keep])),rr,tt,keep))
        if not candidates:
            raise ValueError("Posizione non coerente con il riferimento.")
        _,_,r,t,ii=min(candidates,key=lambda x:x[:2])
        used=len(ii)
    else:
        ii=inliers.ravel()
    r,t=cv.solvePnPRefineLM(points[ii],pixels[ii],k,d,r,t)
    predicted,_=cv.projectPoints(points[ii],r,t,k,d)
    rms=float(np.sqrt(np.mean(np.sum((predicted.reshape(-1,2)-pixels[ii].reshape(-1,2))**2,axis=1))))
    rotation,_=cv.Rodrigues(r)
    depths=(points[ii].reshape(-1,3)@rotation.T+t.ravel())[:,2]
    if not np.isfinite(rms) or rms>2.0 or not np.all(depths>0):
        raise ValueError("Errore di proiezione troppo alto o posa non fisica.")
    return {"riferimento_rilevato":True,"angoli":n,"angoli_coerenti":used,"errore_medio_px":round(rms,3),
            "rotazione":rotation.tolist(),"traslazione_mm":t.ravel().tolist()}


def cli():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("foto",type=Path)
    p.add_argument("calibrazione",type=Path)
    p.add_argument("--colonne",type=int,default=5)
    p.add_argument("--righe",type=int,default=7)
    p.add_argument("--quadrato-mm",type=float,default=40)
    p.add_argument("--marcatore-mm",type=float,default=20)
    p.add_argument("--schema-pre-4-6",action="store_true")
    a=p.parse_args()
    try:
        size,k,d=read_camera(a.calibrazione)
        im=cv.imread(str(a.foto),cv.IMREAD_GRAYSCALE|cv.IMREAD_IGNORE_ORIENTATION)
        if im is None or im.shape[::-1]!=size:
            raise ValueError("La foto non corrisponde alla risoluzione di calibrazione.")
        board=target_board(a.colonne,a.righe,a.quadrato_mm,a.marcatore_mm,a.schema_pre_4_6)
        print(json.dumps(estimate(im,board,k,d),ensure_ascii=False))
    except (ValueError,cv.error,OSError) as exc:
        p.exit(2,f"Posa non verificata: {exc}\n")


if __name__=="__main__":
    cli()
