#!/bin/bash
# Fetches the pinned preview libraries from the npm registry and keeps only the files the app uses.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Resources/web/vendor"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
get() { # name version dir
  mkdir -p "$TMP/$3"
  (cd "$TMP/$3" && npm pack --silent --ignore-scripts "$1@$2" >/dev/null && tar xzf ./*.tgz)
}
get markdown-it 15.2.1 mdit
get markdown-it-task-lists 2.1.1 tasks
get markdown-it-footnote 4.1.0 foot
get dompurify 3.5.2 purify
get @highlightjs/cdn-assets 11.13.0 hljs
get katex 0.19.1 katex
get mermaid 13.0.0 mermaid
if [ "${1:-}" = "--list" ]; then (cd "$TMP" && find . -path '*dist*' -name '*.min.*' -maxdepth 5 | grep -v languages; ls */package); exit; fi
mkdir -p "$OUT/fonts" "$OUT/licenses"
cp "$TMP/mdit/package/dist/browser/markdown-it.umd.min.js" "$OUT/markdown-it.min.js"
cp "$TMP/tasks/package/dist/markdown-it-task-lists.min.js" "$OUT/"
cp "$TMP/foot/package/dist/markdown-it-footnote.min.js" "$OUT/"
cp "$TMP/purify/package/dist/purify.min.js" "$OUT/"
cp "$TMP/hljs/package/highlight.min.js" "$OUT/"
cp "$TMP/katex/package/dist/katex.min.js" "$TMP/katex/package/dist/katex.min.css" "$OUT/"
cp "$TMP"/katex/package/dist/fonts/*.woff2 "$OUT/fonts/"
cp "$TMP/mermaid/package/dist/mermaid.min.js" "$OUT/"
for d in mdit tasks foot purify hljs katex mermaid; do
  f="$(find "$TMP/$d/package" -maxdepth 1 -iname 'LICENSE*' | head -1)"
  [ -n "$f" ] && cp "$f" "$OUT/licenses/$d.txt"
done
cp "$TMP/mermaid/package/THIRD_PARTY_NOTICES" "$OUT/licenses/mermaid-third-party.txt"
du -sh "$OUT"
