/** One History API navigation model for product routes and the development workbench. */
export const WORKBENCH_ROOT = '/dev/workbench';
export const WORKBENCH_PANELS = Object.freeze(['bandwidth','components','resources','appearance']);
export function workbenchPanel(pathname) {
  if (pathname === WORKBENCH_ROOT || pathname === `${WORKBENCH_ROOT}/`) return 'bandwidth';
  const match = /^\/dev\/workbench\/([a-z-]+)\/?$/.exec(pathname);
  return match && WORKBENCH_PANELS.includes(match[1]) ? match[1] : null;
}
export function workbenchPath(panel) {
  if (!WORKBENCH_PANELS.includes(panel)) throw Error(`Unknown workbench panel: ${panel}`);
  return `${WORKBENCH_ROOT}/${panel}`;
}
export function destinationAt(manifest,pathname) {
  return manifest.navigation.destinations.find(dest=>dest.route===pathname)?.id || null;
}
/** A connection detail is a focused sub-route of Internet Sources. */
export function uplinkPath(id) {
  if(typeof id!=='string'||!(/^[a-z][a-z0-9-]{0,63}$/).test(id))throw Error('Invalid uplink ID');
  return `/internet/${id}`;
}
export function uplinkAt(pathname) {
  return /^\/internet\/([a-z][a-z0-9-]{0,63})\/?$/.exec(pathname)?.[1]||null;
}
