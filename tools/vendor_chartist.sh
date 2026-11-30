#!/bin/sh
# Offline verification of the Chartist v2.2.1 distribution committed to source.
# There is no network fetch, npm install or deployment build step.
set -eu
cd "$(dirname "$0")/.."
ROOT=src/services/ui/www-demo/vendor/chartist-2.2.1
for FILE in index.js index.css LICENSE-MIT LICENSE-WTFPL README.md; do
  test -s "$ROOT/$FILE" || { echo "Missing bundled Chartist asset: $ROOT/$FILE" >&2; exit 1; }
done
node --input-type=module -e "import('./$ROOT/index.js').then(m => { if (typeof m.lineChart !== 'function') process.exit(1); }).catch(e => { console.error(e); process.exit(1); });"
printf 'Chartist v2.2.1 is bundled and importable (offline).\n'
