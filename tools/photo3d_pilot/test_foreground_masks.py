"""Contract checks that don't download weights."""
import tempfile
import unittest
from pathlib import Path
import numpy as np
from foreground_masks import Foreground, check_weights


class MaskTests(unittest.TestCase):
    def test_requires_exact_weights(self):
        with tempfile.TemporaryDirectory() as work:
            folder=Path(work)
            (folder/"encoder.onnx").write_bytes(b"not an ONNX file")
            (folder/"decoder.onnx").write_bytes(b"not an ONNX file")
            with self.assertRaisesRegex(ValueError,"non corrisponde"):
                check_weights(folder)

    def test_crop_preserves_photo_coordinates_and_binary(self):
        fake=object.__new__(Foreground)
        def synthetic(im,box):
            out=np.zeros(im.shape[:2],dtype=bool)
            x0,y0,x1,y1=np.asarray(box).astype(int)
            out[y0+2:y1-1,x0+2:x1-1]=True
            return out, .9
        fake.infer=synthetic
        source=np.zeros((100,160,3),np.uint8)
        out,score=fake.segment(source,[40,25,90,80])
        self.assertEqual(out.shape,source.shape[:2])
        self.assertEqual(set(np.unique(out)),{0,255})
        self.assertEqual(out[40,50],255)
        self.assertFalse(out[:24].any())
        with self.assertRaisesRegex(ValueError,"fuori dall"):
            fake.segment(source,[-1,25,90,80])
        fake.infer=lambda im,box:(np.ones(im.shape[:2],dtype=bool),.7)
        with self.assertRaisesRegex(ValueError,"incerta"):
            fake.segment(source,[40,25,90,80])

if __name__=="__main__":
    unittest.main()
