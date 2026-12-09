import { readStudioStl } from '../../web/studio_3d_preview.mjs';
import { renderFixedCadSource, verifyClosedCadMesh } from './studio_3d_open_box.mjs';

export function phoneStandDimensions(parameters) {
  const { width, thickness } = parameters ?? {};
  if (Object.keys(parameters ?? {}).length !== 2 ||
      !Number.isFinite(width) || width < 50 || width > 185 ||
      !Number.isFinite(thickness) || thickness < 3 || thickness > 30) {
    throw new RangeError('Invalid phone width or thickness');
  }
  const fitClearance = 1.2;
  const tilt = 12;
  const slot = Number((thickness / Math.cos(tilt * Math.PI / 180) + fitClearance).toFixed(3));
  return { supportWidth: Number((width + 8).toFixed(3)), depth: 86, height: 66, slot, fitClearance, tilt };
}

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
