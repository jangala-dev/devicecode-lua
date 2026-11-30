/** Always call this abstraction. Reduced-motion and browsers without native
 * View Transitions receive a deliberately simple synchronous mock. */
export function transition(action) {
  if (matchMedia('(prefers-reduced-motion: reduce)').matches ||
      typeof document.startViewTransition !== 'function') {
    action();
    return {finished: Promise.resolve()};
  }
  return document.startViewTransition(action);
}
export function focusHeading() {
  requestAnimationFrame(() => {
    const h = document.querySelector('[data-view-heading]');
    if (h) h.focus({preventScroll: true});
  });
}
