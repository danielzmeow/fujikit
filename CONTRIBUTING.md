# Contributing to FujiKit

Contributions are welcome — especially **camera & firmware qualification records**, protocol observations from other Fujifilm bodies, and bug fixes.

## Ways to Help

1. **Qualify your camera or firmware.** Start with [the guided test](docs/QUALIFICATION-GUIDE.md). Rehearse offline, then check the connected camera read-only. A supervised live test temporarily replaces the last slot. Only submit a reviewed, redacted hardware record. See [compatibility](docs/COMPATIBILITY.md).
2. **Improve the protocol spec:** Corrections and hardware observations for [`docs/FUJIFILM-PROTOCOL.md`](docs/FUJIFILM-PROTOCOL.md) are always welcome. Please tag every observation with its evidence level (`VERIFIED-HW <date>`, `CODE`, `CITED`, or `HYPOTHESIS`).
3. **Fix bugs & add tests:** Run `make test` before opening a PR. Every camera-safety invariant (`ReadOnlyPTP`, `RestoreGuard`, fresh-backup-before-write) must stay covered by unit tests.

## Privacy & Hardware Rules

- **Never commit real `.dat` settings backups, camera serial numbers, pairing keys, SSIDs, or personal photographs.** Use synthetic fixtures only.
- **Never commit `.unsafeFlags` in `Package.swift`.** Keep `Info.plist` embedding in `Makefile`, `Formula/fuji.rb`, and `.github/workflows/`.
- **Never enable writes for a new body/firmware** without a passing qualification record (write, readback, exact restore, and restart persistence).

### Toolkit website and reference app

The Swift library and CLI are the root package. Keep UI, personal photo preferences, and app-specific dependencies in the separate package under `Apps/Darkroom`. A CLI release can ship without a new app build.

The site source lives in `site/`. The `gh-pages` branch holds the generated Darkroom edition under `demo/` and the X100VI comparison under `looks/`. Keep both directories intact when copying the site source to a Pages worktree. Never publish a development checkout, private photographs, or a user's edit receipt.

Run `node --test Tests/RecipeSite/*.test.cjs` to check the browser recipe tool, verified firmware links, and both gallery manifests. To preview the complete site in a clean checkout and run the additional media checks, stage the reviewed assets first.

```sh
git fetch origin gh-pages
git archive origin/gh-pages demo looks | tar -xf - -C site
node --test Tests/RecipeSite/*.test.cjs
```

### Check an assembled website before publication

Build the browser kit and stage a fresh directory. These commands read the existing Pages branch for reviewed gallery files and the sensor page. They never publish. Use the same tested directory for a future release. Copying just `site/` would lose the generated assets.

```sh
git fetch origin gh-pages
(cd browser && npm ci --ignore-scripts && npm test && node scripts/check-lab.mjs)
export FUJIKIT_SITE_DIR="$(mktemp -d)/public-site"
python3 -B scripts/stage-site.py "$FUJIKIT_SITE_DIR"
node --test Tests/RecipeSite/*.test.cjs
(cd browser && node scripts/check-lab.mjs)
unset FUJIKIT_SITE_DIR
```
