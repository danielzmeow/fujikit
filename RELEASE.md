## FujiKit 0.9.0 · Shared USB, extended recipes and an offline editing demo

[Download StudioStarter](https://github.com/maam00/fujikit/releases/download/v0.9.0/StudioStarter.zip), unzip it and run `swift run` inside the folder on macOS 15+ with Swift 6. You get the Swift source, local preview tables, a simulated USB camera and five integration tests. No photo library, camera or network connection is required to run it.

- **[Share one camera](https://github.com/maam00/fujikit/blob/v0.9.0/docs/SHARED-SESSION.md)** across slot editing and RAW conversion. Workflows run in order. Hand off to an unopened card reader after closing USB. Switching camera modes is still manual.
- **[Preserve extended recipes](https://github.com/maam00/fujikit/blob/v0.9.0/docs/RECIPE-ARCHIVE.md)** from a slot backup or supported photo. Keep Auto White Priority, Underwater, DR Auto, Smooth Skin, D-Range Priority and both monochrome tints. The CLI explains which fields a v1 export would drop and refuses by default.
- **[Preview edits](https://github.com/maam00/fujikit/tree/v0.9.0/examples/StudioStarter)** locally, discard stale results and explicitly request a separate render. The optional preview code stays outside the Swift SDK. The example uses synthetic images and simulated JPEGs. Offline estimates cover the base simulation only.
- **[Test your own importer](https://github.com/maam00/fujikit/releases/download/v0.9.0/RecipeStarter.zip)** with TypeScript, Python and Rust examples. The same 54 cases run against the Swift CLI.

### Install the CLI

~~~sh
brew install maam00/tap/fuji
fuji recipe-archive --help
~~~

For an existing installation, use `brew upgrade maam00/tap/fuji`. The ad hoc signed CLI is for Apple silicon Macs. [Upgrade notes](https://github.com/maam00/fujikit/blob/v0.9.0/docs/UPGRADING.md) cover existing Swift clients. The SDK retains its original dependencies and v1 formats. No new body or firmware gained write permissions. Shared USB, real camera refinement and card-reader handoff need physical validation. Darkroom remains a separate download.
