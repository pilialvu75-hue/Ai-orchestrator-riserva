"""Known-geometry regressions for camera coverage and thin chair legs."""
from itertools import product
import math
import tempfile
from pathlib import Path
import unittest

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage
import trimesh

from fit_multiview import CoverageGap, View, build, carve, coverage, read_views

BOXES=[[-.48,-.46,.65,.48,.46,.74],[-.48,.35,.72,.48,.45,1.32]]
BOXES += [[x-.035,y-.035,.02,x+.035,y+.035,.67] for x,y in product((-.40,.40),(-.38,.38))]
LIMITS = [-.67,-.67,-.14,.67,.67,1.46]


def demo_capture(path):
    rows=[]
    for i in range(24):
        a=math.tau*i/24
        c=np.array([2.6*math.cos(a),2.6*math.sin(a),1.15 if i%2 else 1.65])
        f=np.array([0,0,.62])-c;f/=np.linalg.norm(f)
        side=np.cross(f,[0.,0.,1.]);side/=np.linalg.norm(side)
        down=np.cross(f,side)
        r=np.array([side,down,f]); t=-r@c
        k=np.array([[395.,0.,225.],[0.,395.,180.],[0.,0.,1.]])
        im=Image.new("L",(450,360)); pen=ImageDraw.Draw(im)
        for coords in BOXES:
            lo,hi=np.array(coords).reshape(2,3)
            pts=np.array(list(product(*zip(lo,hi))))
            p=(pts@r.T+t)@k.T;p=p[:,:2]/p[:,2,None]
            for face in [[0,1,3,2],[4,5,7,6],[0,1,5,4],[2,3,7,6],[0,2,6,4],[1,3,7,5]]:
                pen.polygon(list(map(tuple,p[face])),fill=255)
        name=f"view-{i:02}.png"
        im.save(path/name)
        rows.append(name+" "+" ".join(map(str,np.r_[k.ravel(),r.ravel(),t])))
    calib=path/"calibration.txt";calib.write_text("\n".join(rows)+"\n")
    return calib


class ReconstructionTest(unittest.TestCase):
    def test_four_legs_and_reject_missing_half(self):
        with tempfile.TemporaryDirectory() as work:
            folder=Path(work)
            views=read_views(demo_capture(folder))
            rejected_output = folder / "incomplete"
            with self.assertRaisesRegex(CoverageGap, "Copertura incompleta") as error:
                build(views[:12], LIMITS, 2, 96, 0, rejected_output, 80)
            self.assertAlmostEqual(error.exception.gap_degrees, 195)
            self.assertEqual((error.exception.previous_view, error.exception.next_view), (12, 1))
            self.assertIn("metà dell’arco scoperto", str(error.exception))
            self.assertFalse(rejected_output.exists())
            grid,_,_,_=carve(views,LIMITS,2,112,0)
            j=int(round((.22-LIMITS[2])/(LIMITS[5]-LIMITS[2])*(grid.shape[2]-1)))
            labs,n=ndimage.label(grid[:,:,j])
            areas=np.bincount(labs.ravel())[1:]
            self.assertEqual(int((areas>=8).sum()),4)
            self.assertGreater(n,0)
            meta=build(views,LIMITS,2,112,0,folder/"mesh",80)
            mesh=trimesh.load_mesh(folder/"mesh"/"modello.stl")
            self.assertTrue(mesh.is_watertight)
            self.assertAlmostEqual(mesh.extents[2],80,places=4)
            self.assertEqual(meta["settori_coperti"],8)
            self.assertEqual(meta["stato"], "bozza_da_verificare")
            self.assertEqual(meta["prontezza_stampa"], "non_verificata")

    def test_missing_arc_uses_capture_numbers_after_sorting_and_filtering(self):
        def view(angle):
            r = math.radians(angle)
            return View(None, np.array([math.cos(r), math.sin(r), 0.]), None)
        unsorted = [view(85), View(None, np.zeros(3), None), view(30), view(145)]
        with self.assertRaises(CoverageGap) as error:
            coverage(unsorted, np.zeros(3), 2)
        self.assertAlmostEqual(error.exception.gap_degrees, 245)
        self.assertEqual((error.exception.previous_view, error.exception.next_view), (4, 3))

    def test_reject_short_calibration(self):
        with tempfile.TemporaryDirectory() as work:
            path=Path(work)/"short.txt"
            path.write_text("")
            with self.assertRaisesRegex(ValueError,"maschere calibrate"):
                read_views(path)


if __name__=="__main__":
    unittest.main()
