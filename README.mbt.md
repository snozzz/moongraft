# MoonGraft (`snozzz/moongraft`)

[![CI](https://github.com/snozzz/moongraft/actions/workflows/ci.yml/badge.svg)](https://github.com/snozzz/moongraft/actions/workflows/ci.yml)
[![mooncakes.io](https://img.shields.io/badge/mooncakes.io-snozzz%2Fmoongraft-5c4ee5)](https://mooncakes.io/docs/snozzz/moongraft)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

MoonGraft is a pure MoonBit library and CLI for syntax-aware three-way merges of MoonBit sources, manifests, and structured configuration files. It parses a lossless concrete syntax tree, matches declarations and keyed entries, and combines `base`, `left`, and `right`. It also exposes structural diff, conflict-marker solving, structural cherry-pick, rename analysis, and multi-workspace reconciliation.

For JSON/JSONC, TOML and YAML, MoonGraft parses a proposed clean result and compares its values with all three revisions. An invalid or lossy candidate must remain a conflict. These checks cover the syntax and cases implemented in this repository. They do not claim complete support for every feature in every language specification and do not replace compilers, schemas, or application tests.

**[中文复核指南](docs/config-merge-verification.zh-CN.md)** · [December changes](CHANGELOG.md) · [Runnable YAML and TOML inputs](examples/config-merge)

## Check an existing merge

A syntactically valid workflow can still lose a step. Run these commands from a checkout with MoonBit and Node.js. The first command combines edits to two adjacent steps. The next two check a complete merge and a deliberately incomplete one.

```bash
cli=./scripts/moongraft-cli.sh
d=examples/config-merge
"$cli" merge "$d/base.yml" "$d/left.yml" "$d/right.yml" -o _build/result.yml
"$cli" verify-merge "$d/base.yml" "$d/left.yml" "$d/right.yml" _build/result.yml --json
# Expected exit 1. Using only the right revision loses the script edit.
"$cli" verify-merge "$d/base.yml" "$d/left.yml" "$d/right.yml" "$d/right.yml" --json
```

The first report has `passed: true`. The second names `$.jobs.build.steps`. The read-only `verify-merge` command takes `BASE LEFT RIGHT CANDIDATE`, detects the format from the candidate extension, and accepts `-p app.yaml` or `--lang yaml` for temporary paths. Run `./demo.sh` to check both outcomes and a TOML conflict automatically.

## Install and run

### Reproduce the source checkout

Use this path when reviewing the current implementation or the hackathon changes:

```bash
git clone https://github.com/snozzz/moongraft.git
cd moongraft
moon check --target all --deny-warn
moon test --deny-warn
moon run cmd/demo
```

The full demo script also runs the script-mode example and, when Node.js is available, the JavaScript CLI:

```bash
./demo.sh
```

### Install a published module

Use `moon add` when consuming a registry release. Pin the candidate release only after it is listed by the registry:

```bash
# Run after snozzz/moongraft 0.4.0 is published:
moon add snozzz/moongraft@0.4.0
```

Without a version suffix, MoonBit selects the version available under the registry's normal resolution rules. A registry package and a Git checkout can be at different revisions, so record the selected version when reporting a result.

## Public library

Import `"snozzz/moongraft"` in `moon.pkg` and use `merge`, `solve_conflicts`, `structural_diff`, `validate_config`, `verify_config_merge`, `semantic_config_diff`, `extract_patch`, `apply_patch`, `cherry_pick`, `analyze_renames`, or `reconcile_workspaces`.

The examples below are compiled by `moon test --deny-warn` as part of this README:

```mbt check
///|
test "readme quickstart: merge parallel package.json edits" {
  let base = "{\n  \"name\": \"app\",\n  \"dependencies\": {\n    \"react\": \"^19.0.0\"\n  }\n}\n"
  let ours = "{\n  \"name\": \"app\",\n  \"dependencies\": {\n    \"react\": \"^19.0.0\",\n    \"zod\": \"^3.23.8\"\n  }\n}\n"
  let theirs = "{\n  \"name\": \"app\",\n  \"dependencies\": {\n    \"react\": \"^19.0.0\",\n    \"vite\": \"^6.0.0\"\n  }\n}\n"

  let result = @moongraft.merge(base, ours, theirs, path="package.json")
  inspect(result.conflict_count, content="0")
  assert_true(result.line_diff3_conflicts >= 1)
  inspect(result.syntax_valid, content="true")
  assert_true(result.merged_text.contains("\"zod\": \"^3.23.8\""))
  assert_true(result.merged_text.contains("\"vite\": \"^6.0.0\""))
}

///|
test "a well-formed YAML candidate can still omit the left edit" {
  let base = "port: 80\nmode: dev\n"
  let left = "port: 443\nmode: dev\n"
  let right = "port: 80\nmode: prod\n"
  let audit = @moongraft.verify_config_merge(
    base,
    left,
    right,
    right,
    path="app.yaml",
  )
  assert_false(audit.passed)
  assert_true(audit.issues[0].contains("$.port"))
}

///|
test "readme configuration quickstart: strict TOML conservation and cherry-pick" {
  let base = "[server]\nhost = \"127.0.0.1\"\nport = 8080\n"
  let commit = "[server]\nhost = \"127.0.0.1\"\nport = 9090\ntls = true\n"
  let target = "title = \"prod\"\n\n[Auth]\nenabled = true\n\n[server]\nhost = \"127.0.0.1\"\nport = 8080\n"

  let picked = @moongraft.cherry_pick(base, commit, target, path="config.toml")
  assert_true(picked.is_clean())
  assert_true(
    @moongraft.validate_config(picked.merged_text, path="config.toml").valid,
  )
}
```

Always inspect `conflict_count` and `syntax_valid` before writing a clean result. A structural merge does not compile the target program or validate application-specific configuration.

## Why MoonGraft

Line-oriented `git merge` treats source and configuration as arrays of lines. The structural path is intended for cases such as:

- parallel additions or moves of MoonBit `///|` declarations;
- dependency additions that would otherwise fight over a comma or neighboring line;
- parallel manifest, workflow, and configuration changes with independent keys;
- a declaration rename on one branch while another branch still calls the old name.

The result remains a normal text file with conflict markers when the structural matcher or the configuration gate cannot make a safe decision.

## Architecture overview

```mermaid
flowchart LR
  B["base"] --> P["lossless CST parsers"]
  L["left"] --> P
  R["right"] --> P
  P --> M["matching and structural merge"]
  M --> V["syntax and configuration conservation gate"]
  V -->|clean and conserved| O["merged source"]
  V -->|unsafe or ambiguous| F["conflict-preserving fallback"]
```

The main responsibilities are split across `src/cst` and `src/lang` for lossless trees and language frontends, `src/matcher` for pairing nodes, `src/merger` for three-way weaving, `src/config_model` for strict configuration checks, `src/patch` for structural patches and cherry-pick, `src/solver` for existing markers, and `src/workspace` for multi-agent snapshots.

## Package layout

| Package | Responsibility |
| :--- | :--- |
| `snozzz/moongraft` | Public library facade |
| `src/cst` | CST nodes, trivia, spans, and hashes |
| `src/config_model` | TOML, YAML, and JSON semantic parsers and conservation checks |
| `src/diff3` | Line-based conflict-preserving fallback |
| `src/lang` | MoonBit, manifest, JSON, TOML, YAML, and code frontends |
| `src/matcher` | Structural and signature matching |
| `src/merger` | Three-way CST merge and separator synthesis |
| `src/patch` | Portable structural patches and cherry-pick |
| `src/solver` | Post-facto conflict-marker solver |
| `src/refactor` | Rename and stale-reference analysis |
| `src/workspace` | N-way workspace reconciliation |
| `cmd/demo` | Minimal runnable MoonBit demo |
| `cmd/main` | CLI and browser JavaScript bridge |

## CLI and Git merge driver

The helper uses MoonBit's incremental JavaScript build when the toolchain is available. Set `-p` to the logical path so language detection is deterministic, use `-o` to write output, and use `--json` for a structured report:

```bash
./scripts/moongraft-cli.sh merge \
  examples/moonbit_move_edit/base.mbt \
  examples/moonbit_move_edit/ours.mbt \
  examples/moonbit_move_edit/theirs.mbt

./scripts/moongraft-cli.sh merge base.toml left.toml right.toml \
  -p config.toml -o merged.toml --json
./scripts/moongraft-cli.sh solve examples/conflicted_sample.mbt
./scripts/moongraft-cli.sh diff old.mbt new.mbt --json
./scripts/moongraft-cli.sh cherry-pick base.toml commit.toml target.toml
./scripts/moongraft-cli.sh validate-config merged.toml
./scripts/moongraft-cli.sh config-diff old.yaml new.yaml --json
./scripts/moongraft-cli.sh analyze-renames base.mbt left.mbt right.mbt
./scripts/moongraft-cli.sh setup
```

For `merge`, `solve`, `cherry-pick` and `verify-merge`, status `0` means success. Status `1` means an unresolved merge or a rejected candidate. Status `2` indicates an argument, I/O or UTF-8 decoding error. A decoding failure leaves the destination untouched. With `--json`, check the exit code as well as the report.

Use `SolveResult.is_clean()` in MoonBit. For a configuration file, both `remaining_conflicts == 0` and `syntax_valid == true` are required. A malformed file can have no recognizable markers. Git conflict markers now start on their own lines. Legacy inline markers remain in place for manual resolution. A two-way hunk with one empty side cannot establish which side deleted or added the content.

`setup` prints the Git configuration for review. Its command assumes `moongraft` is on `PATH`. A checkout can instead use the absolute path to `scripts/moongraft-cli.sh`. Keep the argument order `%O %A %B -o %A -p %P`. The harness installs the generated driver in an isolated test repository and checks both the Git index and the resulting files.

## Browser workbench

Build the browser bundle from the checkout, then serve `web/` through a local static server:

```bash
moon build --target js --release
cp _build/js/release/build/cmd/main/main.js web/moongraft.bundle.js
python3 -m http.server 8000 --directory web
```

Open `http://127.0.0.1:8000/` to compare the three inputs interactively. The bundle is generated output. Rebuild it whenever the MoonBit source changes. A missing bundle or missing Node/MoonBit toolchain is an environment problem, not a passing verification result.

## Verification and safety regression

The independent harness uses Python 3.11 or newer, `tomllib`, and PyYAML's duplicate-key-rejecting loader to inspect clean output. Check the parser dependency before running it:

```bash
python3 -c "import tomllib, yaml; print('Python TOML/YAML parsers ready')"
```

It also checks conflict markers and CLI subcommands:

```bash
python3 scripts/verify_harness.py
python3 scripts/check_package.py
```

The package check builds a local zip, verifies its metadata and public interface, and compiles a separate consumer against the extracted module. It also compares the CLI version with `moon.mod`. This step does not publish a release. The optional publish workflow runs only on manual dispatch and reads authentication from the repository secret `MOONCAKES_CREDENTIALS` or `MOONCAKES_OAUTH_CODE`. Never put credentials in a workflow input, issue or log.

CI also runs `scripts/check_toml_corpus.py` against a pinned revision of [toml-lang/toml-test](https://github.com/toml-lang/toml-test/tree/96fd088448ec0f4d9f061c730ed7854399c46faf) (MIT). The fixtures are fetched separately. The check compares acceptance, rejection and byte preservation on identical merges. It does not compare the complete decoded value tree against the upstream JSON files.

The stable TOML namespace-reopen regression, invalid date/time and Int64 examples, ordered YAML sequence case, and expected statuses are documented in [docs/config-merge-verification.zh-CN.md](docs/config-merge-verification.zh-CN.md). The current architecture and support boundaries are in [ARCHITECTURE.md](ARCHITECTURE.md), with release notes in [CHANGELOG.md](CHANGELOG.md).

## Scope and references

The [December 5 design draft](docs/archive/PROPOSAL-2026-12-05.md) is archived. Its claims of complete parser coverage exceed the implemented scope. Current parser coverage and limitations are described here and in the verification guide. JSON and JSONC share a parser that permits comments and trailing commas. YAML support targets common workflows and configuration files with string keys. Quote scalar keys such as `"true"` and `"42"`. Tags, complex keys, numeric overflow and unsupported anchor names are rejected or outside scope. Anonymous arrays with competing moves, overlapping edits or ambiguous duplicate deletions can require manual review. Comments outside scalar content and presentation-only edits are outside the semantic comparison.

The current implementation includes frontends for MoonBit and its manifests, JSON/JSONC, TOML, YAML, TypeScript/JavaScript, Python, Rust, Go, and C/C++. It intentionally does not load foreign `tree-sitter` grammars or expand C preprocessor macros. The configuration parser follows the covered portions of the [TOML 1.0.0 specification](https://toml.io/en/v1.0.0) and [YAML 1.2.2 specification](https://yaml.org/spec/1.2.2/).

MoonGraft is released under the [Apache License 2.0](LICENSE). The project is a clean-room MoonBit implementation. Algorithm and workflow references are limited to published ideas:

- [GumTree](https://github.com/GumTreeDiff/gumtree), whose repository lists LGPL-3.0/GPL-3.0 licensing. MoonGraft uses the published tree-differencing ideas and paper, with no source or grammar copied.
- [Difftastic](https://github.com/Wilfred/difftastic), MIT licensed. Its syntax-aware diff and merge-driver workflow are conceptual references only.
- [Mergiraf](https://mergiraf.org/) and its [Rust crate documentation](https://docs.rs/crate/mergiraf/latest), released under GPL-3.0. Only CLI/workflow conventions are referenced. No Mergiraf source, grammar, or generated artifact is included.

`README.md` is kept as the GitHub-facing link to this module README so that installation, doctests, CLI, browser, and reference information have one maintained source.
