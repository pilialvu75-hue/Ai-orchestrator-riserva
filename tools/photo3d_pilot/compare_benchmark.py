from pathlib import Path
import math, sys
import numpy as np
from PIL import Image,ImageOps,ImageDraw
import trimesh
def small(im):
    return ImageOps.contain(im.convert("RGB"),(158,135),Image.Resampling.LANCZOS)
def render(stl, azim):
    v=np.asarray(stl.vertices); f=np.asarray(stl.faces); n=np.asarray(stl.face_normals)
    v=(v-(stl.bounds[0]+stl.bounds[1])/2)/float(max(stl.extents))
    a=math.radians(azim); e=math.radians(20)
    camera=np.array([math.cos(a)*math.cos(e),math.sin(a)*math.cos(e),math.sin(e)])
    right=np.array([-math.sin(a),math.cos(a),0.])
    up=np.cross(camera,right)
    p=np.column_stack(((v@right)*122+80,-(v@up)*122+68))
    ds=(v@camera)[f].mean(1)
    dot=np.clip(n@((camera+up*.7-right*.45)/1.31),0,1)
    img=Image.new("RGB",(160,136),"#172235"); d=ImageDraw.Draw(img)
    for i in np.argsort(ds):
        if float(n[i]@camera)>0:
            s=0.35+0.65*dot[i]
            d.polygon(list(map(tuple,p[f[i]])),fill=tuple(int(x*s) for x in (110,210,194)))
    return img
def row(target,y,name,photo,out):
    d=ImageDraw.Draw(target)
    d.text((7,y+6),name[:24],fill="white")
    for x,p in [(120,photo),(285,out/"anteprima-ritaglio.png")]:
        if p.is_file():
            im=small(Image.open(p));target.paste(im,(x+(160-im.width)//2,y+(136-im.height)//2))
    if (out/"modello.stl").is_file():
        stl=trimesh.load_mesh(out/"modello.stl")
        for j,a in enumerate((210,300,30,120)):target.paste(render(stl,a),(455+j*165,y))
    else:d.text((455,y+55),"Nessun STL",fill="pink")
if __name__=="__main__":
    if len(sys.argv)!=3:
        sys.exit("Uso: python compare_benchmark.py inputs results")
    source,root=map(Path,sys.argv[1:])
    names=sorted(p for p in source.iterdir() if (root/(p.stem+".log")).is_file())
    if not names:
        sys.exit("Nessuna prova trovata.")
    target=Image.new("RGB",(1120,len(names)*148+31),"#0d1624");d=ImageDraw.Draw(target)
    for x,t in [(7,"CASO"),(120,"FOTO"),(285,"SCONTORNO"),(455,"VISTA A"),(620,"VISTA B"),(785,"VISTA C"),(950,"VISTA D")]:d.text((x,8),t,fill="white")
    for i,p in enumerate(names):row(target,30+i*148,p.stem,p,root/p.stem)
    target.save(root/"confronto.jpg",quality=90)
