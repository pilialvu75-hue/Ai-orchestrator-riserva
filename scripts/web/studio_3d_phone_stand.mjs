import { readStudioStl } from '../../web/studio_3d_preview.mjs';
import { renderFixedCadSource, verifyClosedCadMesh } from './studio_3d_open_box.mjs';

import { phoneStandDimensions } from '../../web/studio_3d_phone_stand.mjs';
export { phoneStandDimensions };

export async function renderPhoneStand(parameters, options) {
  const dimensions = phoneStandDimensions(parameters);
  const { supportWidth, depth, height, slot, tilt } = dimensions;
  // Triangular backrest with an open, angled seat; dimensions are in millimetres.
  const source = `// AIVEXUS desktop phone stand
supportWidth = ${supportWidth};
depth = ${depth};
height = ${height};
slot = ${slot};
tilt = ${tilt};
seatFront = 19;
base = 6;
overlap = 0.2;
slope = tan(tilt);
seatBack = seatFront + slot;
union() {
    cube([supportWidth, depth, base]);
    // Convert a Y/Z profile into a solid spanning the X axis.
    rotate([90, 0, 90])
        linear_extrude(supportWidth)
            polygon([[seatBack - overlap*slope, base-overlap],
                [depth, base-overlap],
                [seatBack + (height-base)*slope, height]]);
    rotate([90, 0, 90])
        linear_extrude(supportWidth)
            polygon([[seatFront-4, base-overlap],
                [seatFront-overlap*slope, base-overlap],
                [seatFront+6*slope, base+6],
                [seatFront+6*slope-4, base+6]]);
}
`;
  const stl = await renderFixedCadSource(source, options);
  const { faces, bounds } = readStudioStl(stl.toString('ascii'));
  const vertices = faces.flat();
  verifyClosedCadMesh(vertices);
  const expected = [[0, supportWidth], [0, depth], [0, height]];
  if (bounds.some((axis, i) => axis.some((value, j) => Math.abs(value - expected[i][j]) > 0.002))) {
    throw new Error('STL dimensions differ from the support parameters');
  }
  const edgesOfSeat = vertices.filter(([, , z]) => Math.abs(z - 6) < 0.002);
  if (![19, 19 + slot].every(edge => edgesOfSeat.some(([, y]) => Math.abs(y - edge) < 0.002))) {
    throw new Error('STL does not include both sides of the intended fit');
  }
  return { source, stl, verification: { ...dimensions, triangles: faces.length } };
}
