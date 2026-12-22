# Changelog

All notable changes to `MoonGraft` (`snozzz/moongraft`) are documented in this file.

## [0.4.0] - 2026-12-22 (source candidate)

- Preserved full lines for configuration conflicts and kept forced `zdiff3` rejections visible. `SolveResult` now includes `syntax_valid` and `is_clean()`. Callers constructing this record directly need to provide the new field.
- Corrected paragraph folding, plain colon validation and flow collection checks in YAML. Ambiguous typed keys require explicit quoting. Anonymous sequence verification now distinguishes deletion, replacement and insertion positions.
- Kept every distinct edit in workspace deletion conflicts. The CLI drains large output before returning status 1 and rejects unknown language or marker options with status 2.
- Added cross-backend tests and a local package consumer check. The manual publication workflow now accepts credentials through repository secrets only.
- Added the read-only `verify_config_merge` API and `verify-merge` command for checking a proposed merge against the three input revisions. The report identifies lost edits and invalid inputs.
- Fixed the loss of trailing hash-prefixed script lines in YAML workflow steps. Preserve physical line endings, folding, literal whitespace and quoted `<<` keys. Merge independent edits to adjacent anonymous steps when each position has an unambiguous result.
- Fixed TOML literal strings, nested collections, multiline continuations, raw control characters, and descendant headers under dotted keys. The Node CLI rejects undecodable input before any output write.
- Decode escaped Unicode pairs without collapsing different scalars to replacement characters. Reject TOML-only numeric forms in JSON.
- Added a real Git driver test, 36 YAML script checks, a pinned TOML 1.0 corpus check and runnable [configuration examples](examples/config-merge). All 120 generated MoonBit outputs are now compiler-checked.

## [0.3.1] - 2026-12-13 (release candidate)

This entry records the work relative to baseline commit `4aebe72` (`0.3.0`). Publication status and registry resolution are controlled by the release process. The commands below should be run from the exact checkout being reviewed.

### Added and fixed

- TOML strict validation now tracks an implicit parent after a dotted-key write, validates calendar and clock ranges instead of accepting a prefix, and rejects signed or non-decimal integers outside the stored Int64 range.
- The configuration merge path is being tightened so a clean TOML/YAML result must pass syntax validation and three-way modification conservation. Unsafe candidates must remain conflicts with a nonzero CLI status.
- YAML sequence conservation keeps element order and insertion positions in the comparison. Reordering one branch while another branch edits an element must either preserve both changes or remain a conflict.
- Added focused TOML regression cases and a Chinese reproducibility guide at `docs/config-merge-verification.zh-CN.md`.
- Updated CI/documentation instructions to distinguish source checkout verification from a published `mooncakes.io` version.

### Verification commands

Run `moon check --target all --deny-warn`, `moon test --deny-warn`, and `python3 scripts/verify_harness.py` after building the JavaScript bundle. Results depend on the installed MoonBit and Node.js toolchains and should be recorded from the current checkout.

## [0.3.0] - 2026-12-05

### Added
- **Strict Configuration Semantic Model & 3-Way Conservation Gate (`src/config_model`)**: Added strict parsers and semantic conservation checks for the TOML, YAML, and JSON cases covered by the implementation, together with `semantic_config_diff` and `verify_3way_config_conservation`.
- **Structural AST & Config Patch + 3-Way Cherry-Pick Engine (`src/patch`)**: Added `extract_patch`, `apply_patch`, and `cherry_pick` APIs and CLI subcommands (`cherry-pick`, `validate-config`, `config-diff`) for porting declarations and config path deltas across diverged/reordered branches.
- **Differential & Conservation Harness (`scripts/verify_harness.py`)**: Added external-parser checks, conflict-marker checks, CLI subcommand checks, and randomized scenarios. Run it locally to obtain results for the current toolchain.

### Fixed
- **TOML merge safety (`src/lang/toml_cst.mbt`, `src/merger`)**: Added checks for the known inline-table, root-key ordering, array-of-tables, and cross-form table cases. Unsupported or ambiguous results must be surfaced as conflicts.
- **YAML modification conservation (`src/lang/yaml_cst.mbt`, `src/cst`, `src/merger`)**: Added handling for the tested multi-document, block-scalar, duplicate-key, indentation, and scalar-edit cases. The current worktree extends the conservation comparison to sequence order and insertion points.

## [0.2.0] - 2026-11-26

### Added
- **Go (`.go`) Structural CST Merge Support (`src/lang`, `src/merger`)**: Lossless parsing and commutative 3-way merging for Go grouped `import ( ... )` blocks, `type Name struct` / `interface` member blocks (including backtick struct tags), and receiver-qualified `func (r *Recv) Method(...)` declarations.
- **C/C++ (`.c`, `.h`, `.cpp`, `.hpp`) Structural CST Merge Support (`src/lang`)**: Commutative `#include` header weaving, `namespace` member blocks, and typed free-function Move + Edit resolution.
- **Expanded Multi-Language Benchmark Corpus (`src/report`)**: Extended built-in benchmark suite to 18 scenarios (`15/15` resolvable clean vs `1/15` for line `diff3`; `3/3` true conflicts preserved).
- **Automated `mooncakes.io` Release Workflow (`.github/workflows/publish.yml`)**: Added manual `workflow_dispatch` release pipeline and badges in `README.mbt.md`.

## [0.1.0] - 2026-11-25

### Added
- **Lossless Concrete Syntax Tree (`src/cst`)**: Immutable Red-Green trivia-preserving CST nodes, dual 64-bit SplitMix64/FNV-1a structural (commutative multiset) and exact Merkle hashes, `SourceMap` line/column lookup, duplicate signature detector, and S-expression formatter.
- **3-Way Line & Sub-Line Fallback Engine (`src/diff3`)**: Patience/Myers 3-way `diff3`, zealous `zdiff3` common prefix/suffix hoisting, standard `merge`/`diff3`/`zdiff3` marker rendering, and atomic-literal-safe intra-line token merge.
- **Six Lossless Language Parsers (`src/lang`)**: Full-fidelity round-trip parsers and structural well-formedness validators for MoonBit (`.mbt`/`.mbti`), MoonBit manifests (`moon.pkg`/`moon.mod`), JSON/JSONC, TOML, YAML, and TypeScript/JavaScript, Python, and Rust.
- **Two-Phase GumTree + Signature Matcher (`src/matcher`)**: Top-down height-priority isomorphic subtree matching, semantic signature declaration matching across moves, bottom-up Dice container recovery, Patience child alignment, and LIS move detection.
- **3-Way Structural CST Merger (`src/merger`)**: Commutative key/block weaving, Move + Edit composition, comma and `///|` separator normalization, concurrent new-section merging, Delete-Modify conflict protection, and post-merge syntactic soundness gate.
- **Post-Facto Conflict Solver (`src/solver`)**: `moongraft solve` parser and resolver for existing `<<<<<<< / ||||||| / ======= / >>>>>>>` and 2-way conflict markers.
- **Rename & Stale Reference Analyzer (`src/refactor`)**: Cross-branch declaration rename detection via Dice body token similarity and stale call-site hazard reporting/rewriting.
- **Multi-Agent Octopus Workspace Reconciler (`src/workspace`)**: N-way iterative CST merge across $K$ parallel agent file snapshots.
- **CLI, Web Workbench & Verification Harness**: Cross-target `moongraft` CLI (`merge`, `solve`, `diff`, `inspect`, `bench-suite`, `setup`), browser playground (`web/index.html`), `moon bench` microbenchmarks, and `scripts/verify_harness.py` (120 randomized trials + real `git merge-file` & `moon check` verification).
