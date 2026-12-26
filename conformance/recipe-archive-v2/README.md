# Exchange one extended Fujifilm recipe

[Download the portable examples](https://github.com/maam00/fujikit/releases/download/v0.9.0/RecipeStarter.zip) or run these commands from a FujiKit checkout. The Node reference needs no dependencies. Use Node 22.18 or later for the TypeScript example.

~~~sh
node conformance/recipe-archive-v2/example.mts
node conformance/recipe-archive-v2/check.mjs --reference
~~~

The [example](examples/white-priority.json) carries six settings that a flat v1 recipe cannot preserve. Auto White Priority and DR Auto sit above explicit v1 fallbacks. Check the extra before displaying the fallback. Keep zero, Off and missing fields distinct. [Read the format and loss rules](https://github.com/maam00/fujikit/blob/v0.9.0/docs/RECIPE-ARCHIVE.md).

## Choose an implementation

| Client | Code to use | Run the same cases |
| --- | --- | --- |
| Swift 6 | [RecipeArchive](https://github.com/maam00/fujikit/blob/v0.9.0/Sources/FujiKit/RecipeArchive.swift) in the FujiKit package | Install the fuji CLI, then run the Swift command below. |
| TypeScript or JavaScript | [Typed API](archive.d.mts), [implementation](archive.mjs), [example](example.mts) and [v1 reader](../../site/recipes/exchange.js). Use Node or a bundler that handles CommonJS. | Use the reference command above. |
| Python 3.12+ | [archive.py](../../benchmarks/fujibench/archive.py) and [exchange.py](../../benchmarks/fujibench/exchange.py) need only the standard library. | Run the Python command below from the source tree. |
| Rust | [Library and test](rust/src/lib.rs) with a local path dependency on the [crate](rust/). First build fetches serde_json and its dependencies. | Build once and run the executable below. |

~~~sh
node conformance/recipe-archive-v2/check.mjs -- fuji recipe-archive adapter
(cd benchmarks && node ../conformance/recipe-archive-v2/check.mjs -- python3 -B -m fujibench.archive)
cargo build --locked --manifest-path conformance/recipe-archive-v2/rust/Cargo.toml
node conformance/recipe-archive-v2/check.mjs -- conformance/recipe-archive-v2/rust/target/debug/fujikit-recipe
~~~

Each implementation validates original bytes before editing and checks the modified document at export. For example, when working in the benchmarks directory or with the optional wheel installed, keep extras alongside the edited recipe.

~~~python
from fujibench import archive

def edit_shadow(data: bytes) -> bytes:
    look = archive.decode(data)
    look["recipe"]["shadow"] = 0.5
    return archive.encode(look)
~~~

## Check your own app

~~~sh
node conformance/recipe-archive-v2/check.mjs -- ./my-local-adapter
~~~

The runner launches a trusted local program separately for each case and passes the exact bytes on stdin. Exit 0 and write either **reject** on one line, or **archive** on the first line followed by your re-encoded JSON. Keep diagnostics on stderr. Unexpected exits and timeouts fail the run. Never send the runner a command supplied by an untrusted file.

The [cases](cases.mjs) exercise active and hidden settings, missing fields, fallback conflicts, Unicode, duplicates, precision and byte limits. The runner validates output bytes again and reports the first changed field. Include the [v1 schema](../recipe-v1/schema.json) when registering the [2020-12 archive schema](schema.json) with a validator. A schema alone cannot detect duplicate keys and numeric spelling after parsing. File conformance establishes no camera permissions or color accuracy. Continue using the [v1 suite](../recipe-v1) for legacy files, lists and plans.
