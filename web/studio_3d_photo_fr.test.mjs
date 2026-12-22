import test from 'node:test';
import assert from 'node:assert/strict';
import { photoDimensions } from './studio_3d_photo.mjs';

for (const [description, expected] of [
  ['Hauteur réelle : 12,5 cm ; largeur : 60 mm ; profondeur : 4,8 cm', [60, 48, 125]],
  ['largeur : 6 cm', [60, null, null]],
  ['profondeur : 48 mm', [null, 48, null]],
  ['diamètre : 40 mm', [40, null, null]],
  ['épaisseur : 4 mm', [null, null, null]],
  ['altezza reale: 12,5 cm', [null, null, 125]],
]) {
  test(description, () => assert.deepEqual(photoDimensions(description), expected));
}
