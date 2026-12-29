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

The Swift library and CLI live in the root package. Send Mac UI, personal selection and app packaging changes to [Darkroom](https://github.com/maam00/fujikit-darkroom). Report camera behavior and SDK issues here. Existing issue reports stay open in their original repository. We keep the earlier `Apps/Darkroom` package available for existing build scripts during the transition.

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

### Check downstream clients locally

On a Mac with Xcode, supply local git clones containing [Cassini 0.4.0](https://github.com/charlesbeaumont/cassini/tree/v0.4.0) and [Koma 1.0.0](https://github.com/danielzmeow/Koma/tree/v1.0.0). Review their test code first. This opt-in command exports pinned snapshots and the current **committed** FujiKit HEAD to temporary directories. It runs Cassini’s offline tests, builds Koma for Mac and iOS, and compiles its iOS tests. Add `--simulator <disposable-UDID>` to run Koma’s tests in a dedicated simulator. It does not sign a distribution or modify the source clones.

```sh
python3 -B scripts/verify-client-builds.py --cassini ../cassini --koma ../Koma
```

Run the clients at their original pins separately to establish a baseline. A passing result is a check against those snapshots only. It does not establish hardware support or adoption.

Koma 1.0.0 pins an SDK older than the RAW payload checks. Its shared transport can wrap physical devices. Its simulated render test uses a header-only RAF and an undecodable JPEG. Public 0.9.1 already rejects the RAF. Run the unchanged tests first. For a second run add `--koma-simulated-raw` alongside `--simulator`. The temporary **test** target uses the same sectioned fixture as [FujiKit’s in-memory adapter tests](Tests/FujiKitTests/RawTransportTests.swift) and the grayscale JPEG generator in [FakeRawConvCamera](Sources/FujiKit/RawConv/FakeRawConvCamera.swift). The test assertions, client application, SDK and transport gates stay unchanged. Record these results separately. Never send a synthetic file to a camera or mark a physical, forwarding or switchable transport as simulated.
