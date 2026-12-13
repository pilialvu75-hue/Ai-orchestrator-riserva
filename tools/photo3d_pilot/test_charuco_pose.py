"""Small truth-based checks for the optional pose helper."""
import unittest
import cv2 as cv
import numpy as np
from check_charuco_pose import estimate, target_board


class ReferencePoseTests(unittest.TestCase):
    def setUp(self):
        self.board=target_board(5,7,40,20)
        self.k=np.array([[850.,0.,450.],[0.,850.,390.],[0.,0.,1.]])
        self.d=np.zeros((1,5))

    def test_perspective_known_distance(self):
        r=np.array([.21,-.19,.07])
        t=np.array([-80.,-115.,570.])
        coords=np.array([[0,0,0],[200,0,0],[200,280,0],[0,280,0]],dtype=float)
        pix,_=cv.projectPoints(coords,r,t,self.k,self.d)
        image=self.board.generateImage((600,840))
        perspective=cv.getPerspectiveTransform(np.float32([[0,0],[600,0],[600,840],[0,840]]),
                                               pix.reshape(-1,2).astype(np.float32))
        im=cv.warpPerspective(image,perspective,(900,780),borderValue=255)
        pose=estimate(im,self.board,self.k,self.d)
        self.assertGreaterEqual(pose["angoli_coerenti"],20)
        self.assertLess(float(np.linalg.norm(np.asarray(pose["traslazione_mm"])-t)),3)
        self.assertLess(pose["errore_medio_px"],1)

    def test_blank_is_rejected(self):
        with self.assertRaisesRegex(ValueError,"Riferimento non leggibile"):
            estimate(np.full((780,900),155,np.uint8),self.board,self.k,self.d)


if __name__=="__main__":
    unittest.main()
