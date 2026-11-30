# Vendored Chartist v2.2.1

`index.js` is a self-contained ES module containing the **actual Chartist
v2.2.1 `lineChart` implementation**, compiled from the user-provided upstream
Chartist 2.2.1 TypeScript source archive. It includes the transitive modules
required for the line preset; no alternate chart renderer is bundled.

`index.css` contains the matching core line-chart styling derived from
Chartist's `src/styles/index.scss`, supplemented by Jangala's own chart styles
in `app/workbench.css`. This is a line-chart-only build, not the upstream npm
package's full distributable stylesheet or complete library surface.

The bundled chart is served by the Devicecode UI service from local assets.
There is **no runtime CDN, npm install, build step or fallback chart renderer**.

Upstream: `https://github.com/chartist-js/chartist` · version `2.2.1`.
Licensing: MIT or WTFPL; see the included licence files.

The bundled entry also exports `lineChartConfig`. Chartist v2 `handle.update()`
requires a single compiled configuration; it does **not** accept the v1-style
`update(data, options)` call. The UI uses `lineChartConfig(data, options)`
for in-place updates so both observations and the sliding time axis change.


## Devicecode local DOM adaptation

The bundled DOM renderer reconciles each newly generated scene against the
previous SVG output, retaining its root and matching descendants. This is a
local adaptation of the vendored Chartist DOM adapter, not a new chart engine.
Scene construction, axes, scale calculation, and path generation remain
Chartist's. The scene-to-element mapping is retained for Chartist lifecycle
callbacks; a genuinely removed SVG is recreated. Zero-sized hidden containers
do not trigger resize redraws. Reapply and test these changes if the bundle is
regenerated from upstream.
