"""Small regressions for upload preparation; no model weights are used here."""
from PIL import Image, ImageDraw
from fit_photo import trim_dark_matte
import unittest

class InputQualityTests(unittest.TestCase):
    def assert_unchanged(self,img):
        result, trimmed=trim_dark_matte(img)
        self.assertFalse(trimmed)
        self.assertIs(result,img)

    def test_paired_letterbox(self):
        im=Image.new("RGBA",(400,880),(0,0,0,255))
        ImageDraw.Draw(im).rectangle((0,160,399,719),fill=(160,155,90,255))
        ans, ok=trim_dark_matte(im)
        self.assertTrue(ok)
        self.assertEqual(ans.width,400)
        self.assertLessEqual(ans.height,570)
        self.assertGreaterEqual(ans.height,560)

    def test_paired_pillarbox(self):
        im=Image.new("RGBA",(880,400),(0,0,0,255))
        ImageDraw.Draw(im).rectangle((160,0,719,399),fill=(160,155,90,255))
        ans,ok=trim_dark_matte(im)
        self.assertTrue(ok)
        self.assertEqual(ans.height,400)
        self.assertLessEqual(ans.width,570)

    def test_all_dark_and_only_one_margin(self):
        im=Image.new("RGBA",(400,880),(0,0,0,255))
        self.assert_unchanged(im)
        ImageDraw.Draw(im).rectangle((0,160,399,879),fill=(160,155,90,255))
        self.assert_unchanged(im)

    def test_alpha_and_dark_object(self):
        im=Image.new("RGBA",(400,880),(0,0,0,0))
        ImageDraw.Draw(im).ellipse((45,39,360,845),fill=(0,0,0,255))
        self.assert_unchanged(im)
        im=Image.new("RGBA",(400,880),(180,180,180,255))
        ImageDraw.Draw(im).ellipse((4,4,395,875),fill=(0,0,0,255))
        self.assert_unchanged(im)

if __name__=="__main__":
    unittest.main()
