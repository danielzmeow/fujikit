# Which recipe settings survive a transfer?

Keep the **original v2 archive** when editing a look in a v1 client. Pass only the nested `recipe` object to that editor. It will see the fallback values. To save the edit, reattach the original extras and validate the result. If the new white balance or dynamic range conflicts with an override, ask the user which setting to keep.

<!-- evidence:start -->

Checked 2026-12-26. **Native v2 file support is unverified for every snapshot below.** The independent checks were run separately by FujiKit. Adoption and camera compatibility remain separate questions.

| Upstream snapshot | Recipe handling or relevant feature | Independent check | Limits |
| --- | --- | --- | --- |
| [Cassini 0.3.0](https://github.com/charlesbeaumont/cassini/blob/f9bd9322aaaa11f6f12e9b20e22bd51d2da7e8fd/Sources/Cassini/Model/CameraRecipe.swift#L5-L28) | **Swift model only** · Cassini adds priority, skin, tint and reminders to a Swift recipe. | [f9bd932](https://github.com/charlesbeaumont/cassini/tree/f9bd9322aaaa11f6f12e9b20e22bd51d2da7e8fd) · The Mac app compiled against FujiKit 0.9.0. Two isolated model tests passed, including Auto White Priority, inactive tint, Off and zero. | Keep ISO and exposure reminders separately. The test mapping refuses Underwater, DR Auto, automatic D-Range Priority and missing tint. |
| [Koma 1.0.0](https://github.com/danielzmeow/Koma/blob/932bc21ac0452ea8af92e8f7309495e28d13fc91/Koma/Services/FujiKit/CameraStudioService.swift#L401-L420) | **Single recipe or list** · The importer accepts either shape. RecipeDocument exports a list. | [75af34e](https://github.com/danielzmeow/Koma/tree/75af34e0048333d6b9bdbcefb7cf7e347ca61e47) · Mac and iOS compiled against FujiKit 0.9.0. A separate SDK test read seven slots and checked RAW mode on one simulated connection. | File round trips, the live tab switch and camera rendering were not exercised. |
| [OpenFugaku](https://github.com/openfugaku/openfugaku-tools/blob/cba84f101c3dd0c348c18b0ba57ab13a479965c6/crates/fuji-ptp/src/fujikit.rs#L295-L387) | **V1 reader and writer** · The module covers recipes, lists and day or moment plans. | [907cb91](https://github.com/openfugaku/openfugaku-tools/tree/907cb91e688e9dd2f1ccc181268babc4c0b7615b) · FujiKit’s Rust helper 0.1.1 kept the extras alongside the v1 reader and writer. All 54 cases passed (13 valid, 41 rejected). | Three upstream modules ran in a separate adapter. The v1 reader alone never sees the extras. |
| [Darkgrade](https://github.com/darkgrade/darkgrade/commit/62b79ce0cd0be03925d6f358adcb16c1254b06cf) | **V1 unverified** · The X100VI driver credits FujiKit for wireless connection behavior. | Source review only. | Bluetooth and Wi-Fi integration gives no evidence of recipe file support. |
| [Shutterline 0.8.38](https://github.com/ReVaas/shutterline/releases/tag/v0.8.38) | **V1 unverified** · The release reports corrected X-T50 menu codes and says USB recipe reading is still pending. | [e2466e1](https://github.com/ReVaas/shutterline/tree/e2466e1569063b1560df92e25168b5ee5c419a55) · A simulated USB read reached an in-memory Kotlin profile. All 136 integer mappings emitted by the [Android preview](../../examples/AndroidStarter/) matched the pinned codec across 917,504 single-word cases. Five more were held for review. | Base settings only. App integration, phone USB behavior, file interchange and the active custom slot remain unverified. |

**Example downgrade.** The sample changes from Auto White Priority and DR Auto to Auto and DR100. A v1 export drops 6 fields — `d_range_priority`, `dynamic_range`, `mono_mg`, `mono_wc`, `smooth_skin`, `white_balance`. FujiKit refuses this conversion by default.

<!-- evidence:end -->

### Try a file without a camera

Run these from the repository root with Node 22. The first command checks the table and local reference fixtures. The second runs the archive suite against the reference adapter. Neither command downloads or runs a third-party app.

```sh
node conformance/clients/check.mjs
node conformance/recipe-archive-v2/check.mjs --reference
```

- [Inspect the sample archive](../recipe-archive-v2/examples/white-priority.json). Its DR Auto setting falls outside the tested Cassini mapping. Even zero and Off count as lost values when discarding the extras.
- [Check your own importer](../recipe-archive-v2/README.md#check-your-own-app) or [test an existing v1 client](../recipe-v1/). Keep a missing v1 `why` distinct from an empty note. A v2 archive requires that field.
- [Swift migration examples](../../docs/UPGRADING.md) · [Shared USB session](../../docs/SHARED-SESSION.md) · [Rust adapter](../recipe-archive-v2/README.md#keep-an-existing-rust-editor)

### Updating the evidence

Record an upstream revision, source link, check and limit in [manifest.json](manifest.json). The checker pins the archive suite by hashing each case’s ID, expected verdict, byte count and raw input in order. When the suite changes, rerun the external adapter before refreshing its counts and digest. Run `node conformance/clients/check.mjs --write` to refresh the generated section and review the diff. The checker verifies local files only. Recheck upstream links and external build results separately.
