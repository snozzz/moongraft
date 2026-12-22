# MoonGraft architecture and verification

This document describes the current source checkout. It records the safety decisions that matter for a merge driver and points to reproducible checks. It does not claim complete implementation of every language specification or a formal proof for arbitrary input.

## Pipeline

```text
base, left, right
        |
        v
lossless language CSTs  --->  structural/signature matching
        |                                  |
        +---------------------------->  three-way CST merge
                                           |
                              syntax and duplicate-key checks
                                           |
                           JSON/TOML/YAML conservation check
                              |                       |
                         clean result             conflict result
```

The `src/cst` package stores source trivia with nodes. Language frontends in `src/lang` group entries that have stable identities, such as object keys, table headers, imports, declarations, and named sequence items. `src/matcher` pairs unchanged, moved, and edited nodes. `src/merger` combines the paired nodes and synthesizes separators for keyed containers.

`src/patch` builds portable structural patches and applies them for the `cherry-pick` API. `src/solver` handles files that already contain Git conflict markers. `src/workspace` folds several agent snapshots over one base. `cmd/main` exposes the library operations through the CLI and JavaScript bridge.

## Configuration safety gate

The config path is intentionally stricter than the generic source path:

1. Parse `base`, `left`, and `right` with the relevant strict parser.
2. Produce a structural candidate.
3. Parse the candidate again. A malformed candidate cannot be reported clean.
4. Compare the candidate with the three inputs using the configuration conservation routine. Added, removed, changed, and ordered sequence entries must be accounted for.
5. If the candidate is unsafe, try the conflict-preserving fallback. A fallback that remains invalid or lossy must retain explicit conflict markers and a nonzero result.

The TOML model tracks table ownership, implicit super-tables, dotted-key tables, explicit headers, array-of-tables, and sealed inline tables. It also validates the ranges used by the TOML date/time forms and the signed Int64 representation exposed by the public `ConfigValue` type.

The YAML model keeps document boundaries, scalar indentation and the physical line break at EOF. A line such as `# build` at the content column of a literal script counts as data. In a sequence the item parser keeps those lines until scalar parsing determines their meaning. An equal-length sequence of anonymous items can merge positionally when every slot has a unique winner. The resulting sequence must still pass the order and count checks. Sequence comparison keeps identity, order, and insertion positions. A keyed sequence is not treated as an unordered map when order is part of the source change. When order and edits cannot be reconciled safely, the result can remain a conflict.

These checks protect the syntax and semantic cases implemented in this repository. They do not validate a deployment schema, a program's application-level constraints, or compilation of every supported source language.

## Exit and API behavior

`MergeResult` exposes the merged text, conflict count, syntax status, and the line-diff conflict count. A clean result is usable only when `conflict_count == 0` and `syntax_valid` is true. The CLI uses status `0` for a clean result and a nonzero status when a conflict remains or a validation step fails. Git callers must pass `%O`, `%A`, `%B` in the documented order and must preserve the output when the status is nonzero.

The public `merge` entry point, `cherry_pick`, `solve_conflicts`, workspace reconciliation, and the JavaScript bridge share the same safety expectations. Fast-forward paths are required to pass the same config checks as structural paths while preserving a valid branch byte-for-byte.

`verify_config_merge` and the read-only `verify-merge` CLI take four documents. They run the same semantic parser and conservation check used to judge a candidate, without constructing a new merge. A one-sided change that disappears from a nested mapping is reported at the affected key path. Unkeyed sequence mismatches are reported at the sequence path. Unsupported languages are rejected. This operation cannot certify that a manually supplied resolution to conflicting scalar edits matches the author's intent.

## Verification workflow

The local checks are:

```bash
moon check --target all --deny-warn
moon test --deny-warn
moon build --target js --release
cp _build/js/release/build/cmd/main/main.js web/moongraft.bundle.js
python3 scripts/verify_harness.py
```

The MoonBit tests exercise language frontends, merge behavior, regression cases, and API laws. The Python harness independently parses clean JSON/TOML/YAML output with `json`, `tomllib`, and a duplicate-key-rejecting PyYAML loader. It also checks conflict markers, CLI subcommands, and Git's line-based baseline. The harness needs the JavaScript bundle and the installed toolchains. A skipped command is not a passing result.

The concrete TOML and YAML acceptance scenarios are maintained in [docs/config-merge-verification.zh-CN.md](docs/config-merge-verification.zh-CN.md). That guide keeps a stable TOML namespace-reopen regression and an ordered YAML sequence regression suitable for a manual acceptance run.

## Language and project boundaries

The repository contains MoonBit, MoonBit manifest, JSON/JSONC, TOML, YAML, TypeScript/JavaScript, Python, Rust, Go, and C/C++ frontends. The implementation intentionally avoids loading foreign `tree-sitter` grammars and does not expand C preprocessor macros. Structural output still needs the target language compiler and application tests.

MoonGraft is licensed under Apache-2.0. Algorithm and workflow references are listed in [README.md](README.md). In particular, the project refers to GumTree's published ideas and paper, Difftastic's MIT-licensed syntax-aware workflow, and Mergiraf's GPL-3.0 CLI conventions. No source, grammar, or generated artifact from those projects is included.
