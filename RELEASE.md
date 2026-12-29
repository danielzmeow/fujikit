## FujiKit 0.9.2 · Camera backups and predictable rehearsals

- **Browser Lab.** Importing a look keeps the camera’s original backup available under its own filename. Long recipe names stay intact in the exported archive. Slot files show the temporary alias.
- **Recipe editor.** Open archives from Lab and inspect extra settings without losing the original. A failed replacement disables export. Review changes before converting to v1.
- **Swift.** Simulated slot loads check model restrictions and process targets in the same order as the USB adapter. An X-T4 simulator now rejects Reala Ace before the backup callback.
- **CLI.** Request help without discovering a camera. Commands that need v1 recipes explain how to inspect a v2 archive first.

The browser tools have a separate Pages deployment. The SDK and CLI retain their existing interfaces and firmware allowlist. Simulation does not qualify new hardware.

For an existing Homebrew installation, run `brew upgrade maam00/tap/fuji`. For a new installation on Apple silicon with macOS 15 or newer, run `brew install maam00/tap/fuji`.

[Upgrade notes](https://github.com/maam00/fujikit/blob/main/docs/UPGRADING.md) · [Camera support](https://github.com/maam00/fujikit/blob/main/docs/COMPATIBILITY.md) · [Recovery](https://github.com/maam00/fujikit/blob/main/docs/SAFETY.md)
