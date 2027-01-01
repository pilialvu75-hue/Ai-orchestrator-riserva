export const TESTER_MENUS = Object.freeze({ app: 1, cad: 2, game: 4, image: 8, comic: 16 });
export const DEFAULT_TESTER_MENUS = Object.freeze(['cad', 'image', 'comic']);
export const PERSISTENT_TESTER_EXPIRY = 253402300799; // Year 9999, only after signed acceptance.
export function testerMenuMask(menus) {
  if (!Array.isArray(menus) || menus.length > Object.keys(TESTER_MENUS).length ||
      new Set(menus).size !== menus.length || menus.some(menu => typeof menu !== 'string' || !Object.hasOwn(TESTER_MENUS, menu))) return null;
  return menus.reduce((mask, menu) => mask | TESTER_MENUS[menu], 0);
}
export function testerMenus(mask) {
  return Object.keys(TESTER_MENUS).filter(menu => (mask & TESTER_MENUS[menu]) !== 0);
}
