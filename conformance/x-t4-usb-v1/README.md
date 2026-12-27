# X-T4 USB slot decisions, version 1

[Twelve synthetic cases](cases.json) from FujiKit's [kits-v0.1.0](https://github.com/maam00/fujikit/releases/tag/kits-v0.1.0) FujiTone archive, unchanged. These describe what an editor can offer before it opens a USB session. They never grant permission to write.

Fix the model to X-T4. Feed each row to your implementation and compare the result to `want`. The labels describe the first applicable decision.

1. Return `read-only` for unverified, missing or unknown firmware.
2. Return `outside-slots` for targets outside C1 through C7. C0 is a live control.
3. Return `unverified-film` for an unknown simulation name or `unavailable-film` for a recognized simulation that the X-T4 lacks.
4. Return `omit-setting` for a property the writer omits on this model. The fixture uses Smooth Skin (`0xD198`).
5. Return `in-profile` when the supplied fields pass these checks.

[Swift replay](../../Tests/FujiKitTests/PortableCameraCasesTests.swift) exercises the production firmware gate, slot bounds, recipe checks and model-specific property encoder. Run `swift test --filter PortableCameraCasesTests` from the repository root.

The [2.12 hardware record](../../records/verified/X-T4-2.12.json) covers the supervised C7 exercise and preservation of C1 through C6. It does not establish writes to every slot or every combination of settings. Keep connected-camera validation, backup, explicit approval and readback in the real flow. This fixture does not exercise hardware, iOS teardown or any downstream application.
