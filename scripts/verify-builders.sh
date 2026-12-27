#!/bin/bash
# Build and run the standalone source downloads in isolation. No hardware or photo library.
set -euo pipefail
dest="$(cd "$1" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
for starter in StudioStarter RecipeStarter; do
  # Check this exact archive. A copied sidecar for the other starter
  # could otherwise verify that starter twice and leave this one unchecked.
  (cd "$dest" && shasum -a 256 "$starter.zip" | cmp - "$starter.zip.sha256")
  scripts/verify-release-paths.sh "$dest/$starter.zip"
  unzip -q "$dest/$starter.zip" -d "$work"
done
(
  cd "$work/RecipeStarter"
  node conformance/recipe-archive-v2/check.mjs --reference
  node conformance/recipe-archive-v2/example.mts
  cd benchmarks
  node ../conformance/recipe-archive-v2/check.mjs -- python3 -B -m fujibench.archive
)
(
  cd "$work/StudioStarter"
  swift run
  swift test
)
