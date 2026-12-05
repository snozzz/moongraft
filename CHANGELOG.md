# Changelog

All notable changes to `MoonGraft` (`snozzz/moongraft`) are documented in this file.

## [0.3.0] - 2026-12-05

### Added
- **Strict Configuration Semantic Model & 3-Way Conservation Gate (`src/config_model`)**: Full-specification TOML 1.0 parser (`[table]` vs `[[aot]]` vs contextual `[aot.sub]`, super-table vs dotted-key vs sealed inline-table immutability, single-line no-trailing-comma inline tables, canonical bare/quoted keys), YAML 1.2 parser (multi-document `---`/`...` streams, chomping/indented block scalars `|`/`>`/`|2`/`|-`/`|+`, flow collections, `&anchor`/`*alias`/`<<` merge keys, strict duplicate-key & tab-indent rejection), JSON/JSONC strict parser, `semantic_config_diff`, and mathematical `verify_3way_config_conservation`.
- **Structural AST & Config Patch + 3-Way Cherry-Pick Engine (`src/patch`)**: Added `extract_patch`, `apply_patch`, and `cherry_pick` APIs and CLI subcommands (`cherry-pick`, `validate-config`, `config-diff`) for porting declarations and config path deltas across diverged/reordered branches.
- **1,000-Trial Differential & Conservation Fuzzer (`scripts/verify_harness.py`)**: Expanded verification suite to 24 corpus scenarios (`18/18` clean + `6/6` conflicts) and 1,000 randomized adversarial trials verified against Python `tomllib`, `PyYAML` (`StrictYamlLoader`), `json`, and `moon check`.

### Fixed
- **TOML 1.0 Merge Soundness (`src/lang/toml_cst.mbt`, `src/merger`)**: Eliminated trailing commas in merged TOML inline tables, pinned root preamble keys ahead of uppercase `[Section]` headers, nested contextual `[aot.sub]` subtables under their owning `[[aot]]` entry, and enforced explicit conflict markers whenever cross-form TOML edits (`serde = "1.0"` vs `[dependencies.serde]`, `server.host` vs `[server]`, sealed inline tables) violate TOML 1.0—even when line `diff3` would emit 0 conflicts.
- **YAML 1.2 Modification Conservation (`src/lang/yaml_cst.mbt`, `src/cst`, `src/merger`)**: Preserved exact whitespace/indentation in `StringLiteral` structural hashes for block scalars, split multi-document `---` YAML streams into distinct `ModuleBlock` documents, canonicalized quoted/unquoted mapping keys, normalized mixed 2/4-space sibling indentation, supported empty mapping headers (`config:\n`) populated on both branches, and disabled unsafe sub-line token splicing on config scalars (`app:v2` vs `worker:v1`).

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
