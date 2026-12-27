# BLE access point wake, version 1

[Seven synthetic cases](cases.json) from FujiKit's [kits-v0.1.0](https://github.com/maam00/fujikit/releases/tag/kits-v0.1.0) Darkgrade archive, unchanged. No app source, pairing keys, network names or camera captures are needed.

Queue the hex strings before `launch` as stale AP_STATE notifications. Subscribe, read credentials and drain stale notifications before sending FUNCTION_LAUNCH `0300` for image viewing. Deliver the remaining hex strings in order. Each string encodes bytes in wire order. End of input represents a timeout.

| Input | Decision |
| --- | --- |
| `0280` | Keep waiting without launching again. |
| `00`, `0000`, `0080` | Busy. Wait 200 ms and retry. The third busy reply ends the attempt, even if a later reply says the AP is up. |
| `01`, `0180`, `0380` | Launched. The last value indicates a reserved transfer. |
| Timeout | Unconfirmed. FujiKit can still return credentials to try joining. |

Compare the terminal state, total launches and retry delays with `want`. A fake clock can compare the exact delays. [Swift replay](../../Tests/FujiKitTests/PortableCameraCasesTests.swift) runs the production `FujiWifiWake.run` over `WakeGATT`. It checks the command order, terminal outcome, launch count and minimum retry delay using a monotonic clock. Run `swift test --filter PortableCameraCasesTests` from the repository root.

This covers AP notifications only. It establishes neither network association nor readiness for image transfer. A passing replay says nothing about a particular camera, firmware or downstream app.
