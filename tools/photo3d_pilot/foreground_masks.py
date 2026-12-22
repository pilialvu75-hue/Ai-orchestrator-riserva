"""Offline box-guided silhouettes using externally supplied, pinned MobileSAM graphs."""
from hashlib import file_digest
from pathlib import Path

import cv2 as cv
import numpy as np
from PIL import Image
import onnxruntime as ort

ASSETS={
 "encoder.onnx":"69e5ab89f4aa8b10350e147dc33f3b280b6dcac1c9791cf315b818ecf2c984a3",
 "decoder.onnx":"6d0602745ee8f93e8c57d9f660d824fbfec1cfd600b9ee8a060638e076feb266",
}
MODEL_SOURCE="https://huggingface.co/moonbox-dev/MobileSAM-ONNX/tree/b9c04f7aa9855152521728def8ac956f8746ed03/fp16"
_MEAN=np.array([123.675,116.28,103.53],dtype=np.float32)[:,None,None]
_STD=np.array([58.395,57.12,57.375],dtype=np.float32)[:,None,None]

def check_weights(folder):
    for name,digest in ASSETS.items():
        p=folder/name
        if p.is_symlink() or not p.is_file() or not 1<=p.stat().st_size<=32*1024*1024:
            raise ValueError(f"{name}: modello mancante o fuori limite.")
        with p.open("rb") as stream:
            if file_digest(stream,"sha256").hexdigest()!=digest:
                raise ValueError(f"{name}: il modello non corrisponde alla versione verificata.")

class Foreground:
    def __init__(self, models):
        models=Path(models)
        check_weights(models)
        opts=ort.SessionOptions()
        opts.intra_op_num_threads=3; opts.inter_op_num_threads=1
        self.encoder=ort.InferenceSession(str(models/"encoder.onnx"),opts,providers=["CPUExecutionProvider"])
        self.decoder=ort.InferenceSession(str(models/"decoder.onnx"),opts,providers=["CPUExecutionProvider"])

    def infer(self,rgb,box):
        if rgb.ndim!=3 or rgb.shape[2]!=3 or rgb.dtype!=np.uint8:
            raise ValueError("È richiesta una foto RGB a 8 bit.")
        h,w=rgb.shape[:2]
        if min(h,w)<64 or h*w>4_000_000:
            raise ValueError("Dimensione della foto fuori limite.")
        x0,y0,x1,y1=np.asarray(box,dtype=np.float32)
        if not (0<=x0<x1<=w-1 and 0<=y0<y1<=h-1 and min(x1-x0,y1-y0)>=12):
            raise ValueError("Riquadro del soggetto fuori dall’immagine.")
        ratio=1024/max(h,w)
        sh,sw=int(h*ratio+.5),int(w*ratio+.5)
        image=np.asarray(Image.fromarray(rgb).resize((sw,sh),Image.Resampling.BILINEAR),dtype=np.float32).transpose(2,0,1)
        padded=np.zeros((1,3,1024,1024),np.float32)
        padded[0,:,:sh,:sw]=(image-_MEAN)/_STD
        emb=self.encoder.run(None,{"image":padded})[0]
        xy=np.array([[[x0*sw/w,y0*sh/h],[x1*sw/w,y1*sh/h]]],np.float32)
        logits,scores,*_=self.decoder.run(None,{
          "image_embeddings":emb,"point_coords":xy,"point_labels":np.array([[2,3]],np.float32),
          "mask_input":np.zeros((1,1,256,256),np.float32),"has_mask_input":np.zeros(1,np.float32),
          "orig_im_size":np.array([h,w],np.float32)})
        mask=logits[0,0]>0
        score=float(scores[0,0])
        if mask.shape!=(h,w) or not np.isfinite(score):
            raise ValueError("Sagoma non valida.")
        return mask,score

    def segment(self,rgb,box):
        # Give small targets more pixels than the whole camera frame does.
        # Keep a context ring and retain the original mask coordinate system.
        if rgb.ndim!=3 or rgb.shape[2]!=3 or rgb.dtype!=np.uint8:
            raise ValueError("È richiesta una foto RGB a 8 bit.")
        h,w=rgb.shape[:2]
        x0,y0,x1,y1=np.asarray(box,dtype=float)
        if not (0<=x0<x1<=w-1 and 0<=y0<y1<=h-1 and min(x1-x0,y1-y0)>=12):
            raise ValueError("Riquadro del soggetto fuori dall’immagine.")
        pad=max(24,round(max(x1-x0,y1-y0)*.20))
        l,t=max(0,int(x0)-pad),max(0,int(y0)-pad)
        r,b=min(w,int(x1)+pad+1),min(h,int(y1)+pad+1)
        crop=rgb[t:b,l:r]
        height,width=crop.shape[:2]
        longest=min(max(height,width),768)
        ratio=longest/max(height,width)
        H,W=round(height*ratio),round(width*ratio)
        resized=crop if (H,W)==(height,width) else cv.resize(crop,(W,H),interpolation=cv.INTER_AREA)
        coords=(np.asarray(box,dtype=float)-[l,t,l,t])*np.array([(W-1)/(width-1),(H-1)/(height-1)]*2)
        mask,score=self.infer(resized,coords)
        x0,y0,x1,y1=coords
        area=int(mask.sum())
        inside=int(mask[int(y0):int(y1)+1,int(x0):int(x1)+1].sum())
        if area<200 or area>0.85*H*W or inside<.90*area or score<.65:
            raise ValueError("Sagoma automatica incerta: verifica il riquadro o usa una maschera manuale.")
        out=np.zeros((h,w),np.uint8)
        out[t:b,l:r]=cv.resize(mask.astype(np.uint8)*255,(width,height),interpolation=cv.INTER_NEAREST)
        return out,score
