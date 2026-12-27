## FujiKit 0.9.1 · Core transport hardening, data safety, and hardware-verified USB fixes

A corrective release for the zero-dependency Swift 6 SDK (`FujiKit`) and macOS CLI (`fuji`), verified on physical X100VI (`fw 1.31`) USB hardware across backup, raw-PTP import, `qualify-usb` C7 write/readback/restore, and single/batch in-camera RAW conversion.

- **Core safety fixes:** Descriptor-pinned `O_DIRECTORY | O_NOFOLLOW` traversal, post-`flock` `.part` validation, inode-bound resume ownership, Wi-Fi reconnect prefix checks, and SHA-256 receipts (`contentSHA256`) in `ImportLibrary` (`FolderSource` / `SourceDownload` / `PTPCardSource`); single-slot actor lock (`cursorBusy`), workflow-exclusive qualification binding, and upfront lossless-restore checks (refusing `DR Auto` before any write while preserving `D-Range Priority`) in `FujiCamera` / `USBQualification`; and validated persist-before-delete + cleanup-failure result preservation in `FujiRawConverter` / `SharedCameraSession`.
- **macOS USB & additive `ImageCaptureTransport` hooks:** Accepts `ptpcamerad`-rewritten wire transaction IDs (`VERIFIED-HW 2026-12-27`, X100VI `fw 1.31`), adds `onChange`, `arrival`, `open(timeout:catalogTimeout:)` (skipping catalog wait on `<= .zero`), safe mode-switch replacement, FIFO delegate ordering, immediate `Task` cancellation, and wire-drained `SharedPTPTransport.closeSession()`.
- **Runtime performance:** `PreviewKit` LUT rendering sped up via L1-resident O(1) axis indexing and multi-core tiling (**464 ms → 79 ms** on 12 MP end-to-end with 0 byte diff), `fuji import-usb --ptp` defaults to `--catalog 0` (skipping card-catalog stalls), and `FujiPTPIPTransport` uses a read cursor instead of copying the receive buffer per read.
- **Compatibility & scope:** Preserves all `v0.9.0` public declarations, labeled call sites, and exact byte-identical [`conformance/qualify-usb.trace.json`](https://github.com/maam00/fujikit/blob/v0.9.1/conformance/qualify-usb.trace.json). See [UPGRADING.md](https://github.com/maam00/fujikit/blob/v0.9.1/docs/UPGRADING.md#from-090-to-091) and [SAFETY.md](https://github.com/maam00/fujikit/blob/v0.9.1/docs/SAFETY.md).

### Install or upgrade the CLI

~~~sh
brew install maam00/tap/fuji
~~~

For an existing installation, run `brew upgrade maam00/tap/fuji`. The ad hoc signed CLI is for Apple silicon Macs. No new body or firmware gained USB write permissions in this release; Darkroom (`v0.7.1`) and browser/Android prototypes remain separate and experimental.
