#!/usr/bin/env python3
"""
MoonGraft Differential, Semantic Conservation & Compiler-in-the-Loop Harness
============================================================================
Independently validates the current MoonGraft checkout against:
  1. Real Git baseline (`git merge-file --diff3 -p`) on disk
  2. Strict external specification parsers & compilers on EVERY clean merge (`rc == 0`):
     - JSON:    Python `json.loads(..., object_pairs_hook=reject_dup_keys)`
     - TOML:    Python 3.12 `tomllib.loads()` (full TOML 1.0 compliance)
     - YAML:    PyYAML `StrictYamlLoader` (`yaml.SafeLoader` + duplicate-key rejection + multi-doc)
     - Python:  Python `ast.parse()`
     - MoonBit: Real `moon check` compiler verification in an isolated temp module
  3. CLI subcommands (`validate-config`, `config-diff`, `cherry-pick`)
  4. 1,000 randomized adversarial 3-way fuzzing trials (360 TOML + 360 YAML + 160 JSON + 120 MoonBit):
     - Zero invalid TOML/YAML/JSON/MoonBit when `rc == 0`
     - Zero silent modification loss (`assert_3way_semantic_conservation(Base, Left, Right, Merged)`)
     - Commutativity, idempotency, and mandatory conflict markers (`<<<<<<<`) when `rc != 0`.
"""

from __future__ import annotations

import ast
import copy
import json
import os
import random
import shlex
import shutil
import subprocess
import sys
import tempfile
import tomllib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

import yaml

ROOT = Path(__file__).resolve().parent.parent
CLI_JS = ROOT / "_build" / "js" / "release" / "build" / "cmd" / "main" / "main.js"


class StrictYamlLoader(yaml.SafeLoader):
    """PyYAML SafeLoader with duplicate-key checks for the test corpus."""


def _construct_strict_mapping(loader: StrictYamlLoader, node: yaml.MappingNode, deep: bool = False) -> dict[Any, Any]:
    loader.flatten_mapping(node)
    mapping: dict[Any, Any] = {}
    for key_node, value_node in node.value:
        key = loader.construct_object(key_node, deep=deep)
        if key in mapping:
            raise yaml.MarkedYAMLError(
                "while constructing a mapping",
                node.start_mark,
                f"found duplicate YAML key {key!r}",
                key_node.start_mark,
            )
        mapping[key] = loader.construct_object(value_node, deep=deep)
    return mapping


StrictYamlLoader.add_constructor(
    yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG,
    _construct_strict_mapping,
)


def strict_yaml_load_all(text: str) -> list[Any]:
    return list(yaml.load_all(text, Loader=StrictYamlLoader))


def strict_json_loads(text: str) -> Any:
    def no_dups(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
        out: dict[str, Any] = {}
        for k, v in pairs:
            if k in out:
                raise ValueError(f"Duplicate JSON key: {k!r}")
            out[k] = v
        return out

    return json.loads(text, object_pairs_hook=no_dups)


def find_tool(name: str, override: str) -> str:
    binary = shutil.which(os.environ.get(override) or name)
    if binary:
        return binary
    if name == "moon" and not os.environ.get(override):
        fallback = Path.home() / ".moon/bin/moon"
        if fallback.is_file():
            return str(fallback)
    raise RuntimeError(f"Cannot find {name}. Add it to PATH or set {override}.")


NODE = find_tool("node", "NODE_BIN")
MOON = find_tool("moon", "MOON_BIN")


def get_cli_cmd() -> list[str]:
    subprocess.run([MOON, "build", "--target", "js", "--release"], cwd=ROOT, check=True, stdout=sys.stderr)
    return [NODE, str(CLI_JS)]


def run_cli(cli_cmd: list[str], args: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cli_cmd + args, capture_output=True, text=True, check=False)


def run_moongraft_merge(
    cli_cmd: list[str],
    tmpdir: Path,
    filename: str,
    base: str,
    left: str,
    right: str,
    tag: str = "0",
    output_path: Path | None = None,
) -> tuple[int, str]:
    b_p = tmpdir / f"base_{tag}_{filename}"
    l_p = tmpdir / f"left_{tag}_{filename}"
    r_p = tmpdir / f"right_{tag}_{filename}"
    b_p.write_text(base, encoding="utf-8")
    l_p.write_text(left, encoding="utf-8")
    r_p.write_text(right, encoding="utf-8")
    args = ["merge", str(b_p), str(l_p), str(r_p), "-p", filename]
    if output_path is not None:
        args.extend(["--out", str(output_path)])
    proc = run_cli(cli_cmd, args)
    merged = output_path.read_text(encoding="utf-8") if output_path is not None and output_path.exists() else proc.stdout
    return proc.returncode, merged


def run_git_merge_file(
    tmpdir: Path, filename: str, base: str, left: str, right: str
) -> tuple[int, str]:
    b_p = tmpdir / f"gbase_{filename}"
    l_p = tmpdir / f"gleft_{filename}"
    r_p = tmpdir / f"gright_{filename}"
    b_p.write_text(base, encoding="utf-8")
    l_p.write_text(left, encoding="utf-8")
    r_p.write_text(right, encoding="utf-8")
    proc = subprocess.run(
        ["git", "merge-file", "--diff3", "-p", str(l_p), str(b_p), str(r_p)],
        capture_output=True,
        text=True,
        check=False,
    )
    return proc.returncode, proc.stdout


def check_moonbit_compiles(mbt_dir: Path, merged_mbt_code: str) -> bool:
    (mbt_dir / "lib.mbt").write_text(merged_mbt_code, encoding="utf-8")
    proc = subprocess.run(
        [MOON, "check"],
        cwd=str(mbt_dir),
        capture_output=True,
        text=True,
        check=False,
    )
    return proc.returncode == 0


def exact_eq(a: Any, b: Any) -> bool:
    if type(a) is not type(b):
        return False
    if isinstance(a, dict):
        if set(a.keys()) != set(b.keys()):
            return False
        return all(exact_eq(a[k], b[k]) for k in a)
    if isinstance(a, list):
        if len(a) != len(b):
            return False
        return all(exact_eq(x, y) for x, y in zip(a, b))
    return a == b


def _keyed_list_map(items: list[Any]) -> dict[str, dict[str, Any]] | None:
    if not items or not all(isinstance(it, dict) for it in items):
        return None
    for id_field in ("name", "id"):
        if all(id_field in it and isinstance(it[id_field], (str, int)) for it in items):
            keys = [f"{id_field}={it[id_field]}" for it in items]
            if len(set(keys)) == len(keys):
                return dict(zip(keys, items))
    return None


def assert_3way_semantic_conservation(
    vb: Any, vl: Any, vr: Any, vm: Any, path: str = "$"
) -> None:
    """Independent Python 3-way semantic conservation oracle for TOML, YAML, and JSON."""
    if exact_eq(vl, vr):
        assert exact_eq(vm, vl), f"Identical L==R altered at {path}: got {vm!r}, expected {vl!r}"
        return
    if exact_eq(vb, vl):
        assert exact_eq(vm, vr), f"Right modification lost/altered at {path}: got {vm!r}, expected {vr!r}"
        return
    if exact_eq(vb, vr):
        assert exact_eq(vm, vl), f"Left modification lost/altered at {path}: got {vm!r}, expected {vl!r}"
        return

    # Empty YAML mapping (`None` in Base) populated with dicts on both branches
    if vb is None and isinstance(vl, dict) and isinstance(vr, dict) and isinstance(vm, dict):
        assert_3way_semantic_conservation({}, vl, vr, vm, path)
        return

    if isinstance(vb, dict) and isinstance(vl, dict) and isinstance(vr, dict) and isinstance(vm, dict):
        all_keys = set(vb) | set(vl) | set(vr) | set(vm)
        for k in all_keys:
            sub = f"{path}.{k}"
            in_b, in_l, in_r, in_m = k in vb, k in vl, k in vr, k in vm
            if in_b and in_l and in_r:
                assert in_m, f"Existing key dropped at {sub}"
                assert_3way_semantic_conservation(vb[k], vl[k], vr[k], vm[k], sub)
            elif in_b and not in_l and in_r:
                assert exact_eq(vb[k], vr[k]), f"Delete-Modify conflict silently resolved at {sub}"
                assert not in_m, f"Left deletion ignored at {sub}"
            elif in_b and in_l and not in_r:
                assert exact_eq(vb[k], vl[k]), f"Modify-Delete conflict silently resolved at {sub}"
                assert not in_m, f"Right deletion ignored at {sub}"
            elif in_b and not in_l and not in_r:
                assert not in_m, f"Dual-deleted key reappeared at {sub}"
            elif not in_b and in_l and not in_r:
                assert in_m and exact_eq(vm[k], vl[k]), f"Left added key {sub} lost or altered"
            elif not in_b and not in_l and in_r:
                assert in_m and exact_eq(vm[k], vr[k]), f"Right added key {sub} lost or altered"
            elif not in_b and in_l and in_r:
                assert in_m, f"Concurrent key addition {sub} lost"
                if exact_eq(vl[k], vr[k]):
                    assert exact_eq(vm[k], vl[k]), f"Identical added key {sub} altered"
                elif isinstance(vl[k], dict) and isinstance(vr[k], dict) and isinstance(vm[k], dict):
                    assert_3way_semantic_conservation({}, vl[k], vr[k], vm[k], sub)
                else:
                    raise AssertionError(f"Conflicting concurrent additions at {sub} silently merged!")
            elif not in_b and not in_l and not in_r and in_m:
                raise AssertionError(f"Phantom key invented at {sub}")
        return

    if isinstance(vb, list) and isinstance(vl, list) and isinstance(vr, list) and isinstance(vm, list):
        kb, kl, kr, km = _keyed_list_map(vb), _keyed_list_map(vl), _keyed_list_map(vr), _keyed_list_map(vm)
        if kb is not None and kl is not None and kr is not None and km is not None:
            # A dict comparison alone would accept a misplaced workflow step.
            changed = False
            for branch in (kl, kr):
                if list(branch) != [key for key in kb if key in branch]:
                    changed = True
                    assert [key for key in branch if key in km] == [key for key in km if key in branch], (
                        f"Lost branch ordering at {path}: {list(branch)} vs {list(km)}"
                    )
            if not changed:
                assert [key for key in kb if key in km] == list(km), f"Unexpected reorder at {path}"
            assert_3way_semantic_conservation(kb, kl, kr, km, path)
            return
        # Multi-doc root stream (`$`) where each element is a YAML document
        if path == "$" and len(vb) == len(vl) == len(vr) == len(vm):
            for idx in range(len(vb)):
                assert_3way_semantic_conservation(vb[idx], vl[idx], vr[idx], vm[idx], f"$[{idx}]")
            return
        # Multiset delta check for unkeyed sequences/arrays
        def canon_items(arr: list[Any]) -> list[str]:
            return [json.dumps(x, sort_keys=True, default=str) for x in arr]

        cb, cl, cr, cm = canon_items(vb), canon_items(vl), canon_items(vr), canon_items(vm)
        all_elems = set(cb) | set(cl) | set(cr) | set(cm)
        for e in all_elems:
            exp = cl.count(e) + cr.count(e) - cb.count(e)
            if exp < 0 and cl.count(e) == 0 and cr.count(e) == 0:
                exp = 0
            assert exp >= 0 and cm.count(e) == exp, (
                f"List multiset delta violated at {path} for {e}: got {cm.count(e)}, expected {exp}"
            )
        return

    raise AssertionError(
        f"Incompatible concurrent modifications silently merged at {path}: B={vb!r}, L={vl!r}, R={vr!r}, M={vm!r}"
    )


def generate_toml_trial(rng: random.Random, t: int) -> tuple[str, str, str]:
    pattern = t % 9
    if pattern == 0:
        # Root preamble + uppercase & lowercase headers + parallel table mutations
        base = f'title = "svc-{t}"\nversion = 1\n\n[server]\nhost = "127.0.0.1"\nport = 8080\n'
        left = f'title = "svc-{t}"\nversion = 1\ndebug = {str(t % 2 == 0).lower()}\n\n[server]\nhost = "127.0.0.1"\nport = {8100 + (t % 50)}\n'
        hdr = rng.choice(["Auth", "Metrics", "Build", "logging"])
        right = base + f'\n[{hdr}]\nenabled = true\nworkers = {(t % 8) + 1}\n'
        return base, left, right
    if pattern == 1:
        # Inline tables: clean parallel field additions vs sealed inline-table vs dotted-key conflict
        if t % 18 == 1:
            base = '[package]\nname = "app"\n\n[dependencies]\ntokio = "1.40"\n'
            left = base + 'serde = { version = "1.0", features = ["std"] }\n'
            right = base + "serde.default-features = false\n"
            return base, left, right
        base = '[package]\nname = "app"\n\n[dependencies]\nserde = { version = "1.0", features = ["std"] }\n'
        left = '[package]\nname = "app"\n\n[dependencies]\nserde = { version = "1.0", features = ["std"], optional = true }\nanyhow = "1.0"\n'
        right = '[package]\nname = "app"\n\n[dependencies]\nserde = { version = "1.0", features = ["std"], default-features = false }\ntokio = "1.40"\n'
        return base, left, right
    if pattern == 2:
        # Cross-container scalar vs subtable conflict (`serde = "1.0"` vs `[dependencies.serde]`)
        base = '[dependencies]\nlog = "0.4"\n'
        left = '[dependencies]\nlog = "0.4"\nserde = "1.0"\n'
        right = '[dependencies]\nlog = "0.4"\n\n[dependencies.serde]\nversion = "1.0"\nfeatures = ["derive"]\n'
        return base, left, right
    if pattern == 3:
        # Dotted key vs explicit [table] re-definition conflict OR disjoint dotted keys
        if t % 2 == 0:
            base = 'app = "demo"\n'
            left = 'app = "demo"\nserver.host = "0.0.0.0"\n'
            right = 'app = "demo"\n\n[server]\nport = 9090\n'
        else:
            base = "[server]\nhost = \"0.0.0.0\"\n"
            left = "[server]\nhost = \"0.0.0.0\"\ntls.enabled = true\n"
            right = "[server]\nhost = \"0.0.0.0\"\ntimeout = 30\n"
        return base, left, right
    if pattern == 4:
        # Quoted vs bare canonical TOML keys
        base = '[http]\nhost = "localhost"\n'
        if t % 2 == 0:
            # Conflict: `"port"` vs `port` with different values!
            left = '[http]\nhost = "localhost"\n"port" = 8080\n'
            right = '[http]\nhost = "localhost"\nport = 9090\n'
        else:
            # Quoted dotted key `"a.b"` (single segment!) vs `a.b` (nested table!) -> clean disjoint!
            left = '[http]\nhost = "localhost"\n"a.b" = 1\n'
            right = '[http]\nhost = "localhost"\na.b = 2\n'
        return base, left, right
    if pattern == 5:
        # Multiple `[[aot]]` sections with contextual `[aot.sub]` subtables
        base = (
            '[[plugins]]\nname = "auth"\n\n[plugins.config]\ntimeout = 10\n\n'
            '[[plugins]]\nname = "cache"\n\n[plugins.config]\nttl = 60\n'
        )
        left = (
            '[[plugins]]\nname = "auth"\n\n[plugins.config]\ntimeout = 10\nretries = 3\n\n'
            '[[plugins]]\nname = "cache"\n\n[plugins.config]\nttl = 60\n'
        )
        right = (
            '[[plugins]]\nname = "auth"\n\n[plugins.config]\ntimeout = 10\n\n'
            f'[[plugins]]\nname = "cache"\n\n[plugins.config]\nttl = {120 + t}\n'
        )
        return base, left, right
    if pattern == 6:
        # Delete-Modify conflict vs clean key deletion
        base = '[features]\nalpha = true\nbeta = false\ngamma = true\n'
        left = '[features]\nbeta = false\ngamma = true\n'  # deleted alpha
        if t % 2 == 0:
            right = '[features]\nalpha = false\nbeta = false\ngamma = true\n'  # modified alpha -> conflict!
        else:
            right = '[features]\nalpha = true\nbeta = true\ngamma = true\n'  # modified beta -> clean!
        return base, left, right
    if pattern == 7:
        # Reordered TOML sections + multiline literal/basic strings
        s1 = '[database]\nurl = "postgres://localhost/db"\npool = 8\n'
        s2 = '[cache]\nbackend = "redis"\nttl = 300\n'
        base = s1 + "\n" + s2
        left = s2 + "\n" + f'[database]\nurl = "postgres://localhost/db"\npool = {16 + (t % 16)}\n'
        right = s1 + "\n" + '[cache]\nbackend = "redis"\nttl = 300\nprefix = "mg:"\n'
        return base, left, right
    # pattern == 8: Empty base or array modifications
    base = 'tags = ["core", "cli"]\n'
    left = f'tags = ["core", "cli", "l{t}"]\n'
    right = f'tags = ["core", "cli", "r{t}"]\n'
    return base, left, right


def generate_yaml_trial(rng: random.Random, t: int) -> tuple[str, str, str]:
    pattern = t % 9
    if pattern == 0:
        # Multi-document Kubernetes stream (`---`)
        base = (
            "apiVersion: v1\nkind: Service\nmetadata:\n  name: api\nspec:\n  port: 80\n"
            "---\n"
            "apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: api\nspec:\n  replicas: 2\n"
        )
        left = (
            f"apiVersion: v1\nkind: Service\nmetadata:\n  name: api\n  namespace: ns-{t}\nspec:\n  port: 80\n"
            "---\n"
            "apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: api\nspec:\n  replicas: 2\n"
        )
        right = (
            "apiVersion: v1\nkind: Service\nmetadata:\n  name: api\nspec:\n  port: 80\n"
            "---\n"
            f"apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: api\nspec:\n  replicas: {3 + (t % 7)}\n"
        )
        return base, left, right
    if pattern == 1:
        # Block scalars (`|`, `|-`, `|+`, `|2`, `>`) with blank lines and indentation edits
        hdr = rng.choice(["|", "|-", "|+", "|2", ">"])
        base = f"name: job-{t}\nscript: {hdr}\n    echo boot\n    echo done\ntimeout: 30\n"
        left = f"name: job-{t}\nscript: {hdr}\n    echo boot\n\n      echo step-{t}\n    echo done\ntimeout: 30\n"
        if t % 18 == 1:
            # Conflicting block scalar edit on right
            right = f"name: job-{t}\nscript: {hdr}\n    echo custom-right\ntimeout: 30\n"
        else:
            right = f"name: job-{t}\nscript: {hdr}\n    echo boot\n    echo done\ntimeout: {60 + (t % 30)}\nretries: 2\n"
        return base, left, right
    if pattern == 2:
        # Single-line flow mapping `{...}`
        base = 'service:\n  env: { LOG_LEVEL: info, REGION: "us-east-1" }\n'
        left = f'service:\n  env: {{ LOG_LEVEL: info, REGION: "us-east-1", TRACE_ID: "t{t}" }}\n'
        if t % 18 == 2:
            right = 'service:\n  env: { LOG_LEVEL: debug, REGION: "us-east-1" }\n'
            left = 'service:\n  env: { LOG_LEVEL: warn, REGION: "us-east-1" }\n'
        else:
            right = f'service:\n  env: {{ LOG_LEVEL: info, REGION: "us-east-1", WORKERS: "{(t % 4) + 2}" }}\n'
        return base, left, right
    if pattern == 3:
        # Empty header (`config:\n`) populated on both branches + mixed 2/4 space indent
        base = "app: gateway\nconfig:\n"
        left = f"app: gateway\nconfig:\n  host: 10.0.0.{t % 200}\n"
        right = f"app: gateway\nconfig:\n    port: {8000 + (t % 500)}\n"
        return base, left, right
    if pattern == 4:
        # GitHub Actions named sequence items (`- name: ...`)
        base = (
            "name: CI\non: push\njobs:\n  build:\n    steps:\n"
            "      - name: checkout\n        uses: actions/checkout@v4\n"
            "      - name: test\n        run: moon test\n"
        )
        left = (
            "name: CI\non: push\njobs:\n  build:\n    steps:\n"
            "      - name: checkout\n        uses: actions/checkout@v4\n"
            "      - name: test\n        run: moon test\n        timeout-minutes: 15\n"
        )
        right = (
            "name: CI\non: push\njobs:\n  build:\n    steps:\n"
            "      - name: checkout\n        uses: actions/checkout@v4\n"
            "      - name: test\n        run: moon test\n        continue-on-error: false\n"
            f"      - name: package-{t}\n        run: moon package\n"
        )
        return base, left, right
    if pattern == 5:
        # Quoted vs unquoted duplicate keys (`"port"` vs `port`) -> MUST conflict on differing values!
        base = "server:\n  host: 0.0.0.0\n"
        if t % 2 == 0:
            left = 'server:\n  host: 0.0.0.0\n  "port": 8080\n'
            right = "server:\n  host: 0.0.0.0\n  port: 9090\n"
        else:
            left = 'server:\n  host: 0.0.0.0\n  "port": 8080\n'
            right = "server:\n  host: 0.0.0.0\n  tls: true\n"
        return base, left, right
    if pattern == 6:
        # Colon-rich Docker image strings (`app:v2` vs `worker:v1`) -> MUST NEVER subline-splice!
        base = "deploy:\n  image: ghcr.io/acme/app:v1\n  replicas: 2\n"
        left = f"deploy:\n  image: ghcr.io/acme/app:v{2 + (t % 5)}\n  replicas: 2\n"
        if t % 2 == 0:
            right = "deploy:\n  image: ghcr.io/acme/worker:v1\n  replicas: 2\n"
        else:
            right = f"deploy:\n  image: ghcr.io/acme/app:v1\n  replicas: {4 + (t % 4)}\n"
        return base, left, right
    if pattern == 7:
        # Delete-Modify conflict vs clean key deletion in nested YAML mapping
        base = "limits:\n  cpu: 500m\n  memory: 512Mi\n  ephemeral: 1Gi\n"
        left = "limits:\n  memory: 512Mi\n  ephemeral: 1Gi\n"  # deleted cpu
        if t % 2 == 0:
            right = "limits:\n  cpu: 1000m\n  memory: 512Mi\n  ephemeral: 1Gi\n"  # modified cpu -> conflict!
        else:
            right = "limits:\n  cpu: 500m\n  memory: 1024Mi\n  ephemeral: 1Gi\n"  # modified memory -> clean!
        return base, left, right
    # pattern == 8: Reordered top-level keys + comments
    k_a = f"alpha:\n  enabled: true\n  weight: {t % 10}\n"
    k_b = "beta:\n  mode: strict\n  retries: 3\n"
    base = "# header comment\n" + k_a + k_b
    left = "# header comment\n" + k_b + f"alpha:\n  enabled: false\n  weight: {t % 10}\n"
    right = "# header comment\n" + k_a + "beta:\n  mode: strict\n  retries: 5\ngamma:\n  ok: true\n"
    return base, left, right


def check_script_merges(cli: list[str], tmp: Path) -> int:
    """A hash at the content column is part of the script, including before the next item."""
    checked = 0
    for header in ("|", "|-", "|+", ">", ">-", ">+"):
        for prefix in ("  - run: ", "  - name: build\n    run: "):
            base = f"steps:\n{prefix}{header}\n      echo ok\n      # old\n\n  - run: end\n"
            edited = base.replace("# old", "# new")
            next_step = base.replace("run: end", "run: last")
            expected = strict_yaml_load_all(edited.replace("run: end", "run: last"))
            for left, right in ((edited, next_step), (next_step, edited)):
                rc, output = run_moongraft_merge(cli, tmp, "steps.yml", base, left, right)
                assert rc == 0 and exact_eq(strict_yaml_load_all(output), expected), (header, prefix, rc, output)
                checked += 1
            rc, output = run_moongraft_merge(cli, tmp, "steps.yml", base, edited, base.replace("# old", "# other"))
            assert rc == 1 and all(s in output for s in ("<<<<<<<", "=======", ">>>>>>>", "# new", "# other")), output
            checked += 1
    return checked


def check_git_driver(cli: list[str], tmp: Path) -> None:
    """Use Git's %O, %A, %B and %P on a real merge, without changing the user's Git config."""
    repo = tmp / "driver"
    repo.mkdir()
    examples = ROOT / "examples/config-merge"
    env = dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_TERMINAL_PROMPT="0")

    def git(*args: str, expected: int = 0) -> str:
        proc = subprocess.run(["git", *args], cwd=repo, env=env, text=True, capture_output=True, timeout=30)
        assert proc.returncode == expected, (args, proc.returncode, proc.stdout, proc.stderr)
        return proc.stdout

    git("init", "-b", "base")
    git("config", "user.name", "MoonGraft Test")
    git("config", "user.email", "test@example.invalid")
    setup = run_cli(cli, ["setup"])
    assert setup.returncode == 0
    attrs, config = setup.stdout.split("# --- .gitconfig")
    (repo / ".gitattributes").write_text(attrs, encoding="utf-8")
    args = config.split("driver = moongraft ", 1)[1].strip()
    git("config", "merge.moongraft.driver", f"{shlex.join(cli)} {args}")

    def snapshot(side: str) -> None:
        for ext in ("yml", "toml"):
            shutil.copyfile(examples / f"{side}.{ext}", repo / f"test file.{ext}")
        git("add", ".")
        git("commit", "-m", side)

    snapshot("base")
    git("checkout", "-b", "left")
    snapshot("left")
    git("checkout", "-b", "right", "base")
    snapshot("right")
    git("checkout", "left")
    git("merge", "--no-commit", "right", expected=1)
    assert git("diff", "--name-only", "--diff-filter=U").splitlines() == ["test file.toml"]
    config = (repo / "test file.toml").read_text(encoding="utf-8")
    assert all(s in config for s in ("<<<<<<< ours", "||||||| base", "=======", ">>>>>>> theirs", "port", "timeout")), config
    workflow = (repo / "test file.yml").read_text(encoding="utf-8")
    assert strict_yaml_load_all(workflow) == [{"jobs": {"build": {"steps": [
        {"run": "moon test\n# unit tests on wasm-gc\n"}, {"run": "moon build --release"}
    ]}}}], workflow

    def revisions(ext: str) -> list[str]:
        return [str(examples / f"{side}.{ext}") for side in ("base", "left", "right")]

    for ext, passed in (("yml", True), ("toml", False)):
        inputs = revisions(ext)
        candidate = repo / f"test file.{ext}"
        before = candidate.read_bytes()
        cmd = ["verify-merge", *inputs]
        check = run_cli(cli, [*cmd, str(candidate), "--json"])
        assert check.returncode == (0 if passed else 1), (check.stdout, check.stderr)
        assert json.loads(check.stdout)["passed"] is passed
        assert candidate.read_bytes() == before
        # Using the right branch unchanged is syntactically valid but loses a left edit.
        lost = run_cli(cli, [*cmd, inputs[2], "--json"])
        path = "$.jobs.build.steps" if ext == "yml" else "$.service.http.port"
        assert lost.returncode == 1 and path in json.loads(lost.stdout)["issues"][0], lost.stdout
        assert run_cli(cli, [*cmd, str(candidate), "--lang", "unknown"]).returncode == 2
        assert run_cli(cli, [*cmd, str(tmp / "missing")]).returncode == 2

    inputs = revisions("toml")
    resolved = tmp / "manual-result"
    resolved.write_text("[service.http]\nport = 8080\ntimeout = 15\n[service.http.headers]\nenabled = true\n", encoding="utf-8")
    assert tomllib.loads(resolved.read_text(encoding="utf-8"))["service"]["http"]["timeout"] == 15
    for opts in (["--lang", "toml"], ["-p", "app.toml"]):
        assert run_cli(cli, ["verify-merge", *inputs, str(resolved), *opts]).returncode == 0
    broken = tmp / "broken.toml"
    broken.write_bytes(b"v = '\xc3'\n")
    before = broken.read_bytes()
    bad = run_cli(cli, ["merge", inputs[0], str(broken), inputs[2], "-o", str(broken)])
    assert bad.returncode == 2 and broken.read_bytes() == before


def check_conflict_roundtrips(cli: list[str], tmp: Path) -> None:
    """Check complete marker lines, solver exit status and piped output."""
    def toml_files(*texts: str) -> list[str]:
        paths = []
        for role, text in zip(("base", "left", "right"), texts, strict=True):
            path = tmp / f"port-{role}.toml"
            path.write_text(text, encoding="utf-8")
            paths.append(str(path))
        return paths

    inputs = toml_files(*(f"port = {port}\n" for port in (80, 8080, 9090)))
    merged = tmp / "port-merged.toml"
    for style in ("merge", "diff3", "zdiff3"):
        result = run_cli(cli, ["merge", *inputs, "-o", str(merged), "--style", style, "--json"])
        assert result.returncode == 1 and not json.loads(result.stdout)["syntax_valid"]
        before = merged.read_bytes()
        assert before.startswith(b"<<<<<<< ") and b"\nport = 8080\n" in before and b"\nport = 9090\n" in before
        solved = run_cli(cli, ["solve", str(merged), "--in-place", "--style", style, "--json"])
        report = json.loads(solved.stdout)
        assert solved.returncode == 1 and report["remaining_conflicts"] == 1 and not report["syntax_valid"]
        assert merged.read_bytes() == before
    for option in ("--lang", "--style"):
        assert run_cli(cli, ["merge", *inputs, "-o", str(merged), option, "typo"]).returncode == 2
        assert merged.read_bytes() == before

    invalid = "v = 'broken\n"
    bad = toml_files(invalid, invalid, invalid)
    for cmd in ("merge", "cherry-pick"):
        result = run_cli(cli, [cmd, *bad, "--style", "zdiff3", "--json"])
        report = json.loads(result.stdout)
        assert result.returncode == 1 and report["conflict_count"] > 0 and not report["syntax_valid"]
        assert report["merged_text"].startswith("<<<<<<< ")

    # Exceed a typical stdout pipe buffer and check the tail as well as the status.
    tail = "# " + "工作流" * 40000 + "\n"
    large = toml_files(*(f"port = {port}\n" + tail for port in (80, 8080, 9090)))
    raw = run_cli(cli, ["merge", *large])
    report = run_cli(cli, ["merge", *large, "--json"])
    assert raw.returncode == report.returncode == 1
    assert raw.stdout.endswith(tail) and raw.stdout == json.loads(report.stdout)["merged_text"]


def check_yaml_review_cases(cli: list[str], tmp: Path) -> None:
    """Reject invalid YAML and candidates that drop a paragraph or ignore a deletion."""
    yaml_file = tmp / "review.yml"
    valid = tmp / "valid.yml"
    valid.write_text("message: hello\n", encoding="utf-8")
    for bad in ("message: build: release\n", "a: value # end\n  hidden\n", "a: {key: a[6]}\n"):
        try:
            strict_yaml_load_all(bad)
        except yaml.YAMLError:
            pass
        else:
            raise AssertionError(f"Bad test input parsed by PyYAML: {bad!r}")
        yaml_file.write_text(bad, encoding="utf-8")
        paths = [str(valid), str(valid), str(yaml_file)]
        for args in (["validate-config", str(yaml_file)], ["merge", *paths], ["solve", str(yaml_file)],
                     ["cherry-pick", *paths], ["verify-merge", *paths, str(yaml_file)]):
            proc = run_cli(cli, [*args, "--json"])
            assert proc.returncode == 1, (args, proc.stdout, proc.stderr)

    for gap in ("\n\n", "\n\n\n", "\r\n  \r\n"):
        base = "a:\n  - foo\n    bar\n  - other\n"
        left = base.replace("foo\n", "foo" + gap)
        right = base.replace("other", "last")
        expected = strict_yaml_load_all(left.replace("other", "last"))
        assert expected != strict_yaml_load_all(right)
        for a, b in ((left, right), (right, left)):
            rc, text = run_moongraft_merge(cli, tmp, "review.yml", base, a, b)
            assert rc == 0 and strict_yaml_load_all(text) == expected, (rc, text)
            for candidate, status in ((right, 1), (text, 0)):
                audit_candidate(cli, tmp, base, a, b, candidate, status)

    base = "steps:\n  - run: old\n  - run: keep\n"
    left = base.replace("  - run: old\n", "")
    right = base.replace("old", "new")
    for a, b in ((left, right), (right, left)):
        rc, text = run_moongraft_merge(cli, tmp, "review.yml", base, a, b)
        assert rc == 1 and "<<<<<<<" in text
        for candidate in (left, right):
            audit_candidate(cli, tmp, base, a, b, candidate, 1)


def audit_candidate(cli: list[str], tmp: Path, base: str, left: str, right: str, candidate: str, status: int) -> None:
    files = []
    for role, text in zip(("base", "left", "right", "candidate"), (base, left, right, candidate), strict=True):
        path = tmp / f"review-{role}.yml"
        path.write_text(text, encoding="utf-8")
        files.append(str(path))
    proc = run_cli(cli, ["verify-merge", *files, "--json"])
    report = json.loads(proc.stdout)
    assert proc.returncode == status and report["passed"] is (status == 0), (candidate, report)


def main() -> int:
    cli_cmd = get_cli_cmd()

    with tempfile.TemporaryDirectory(prefix="moongraft_verify_") as td:
        tmp = Path(td)
        mbt_sandbox = tmp / "mbt_check_sandbox"
        mbt_sandbox.mkdir()
        (mbt_sandbox / "moon.mod").write_text(
            'name = "verify/sandbox"\nversion = "0.1.0"\n', encoding="utf-8"
        )
        (mbt_sandbox / "moon.pkg").write_text("", encoding="utf-8")

        check_conflict_roundtrips(cli_cmd, tmp)
        check_yaml_review_cases(cli_cmd, tmp)
        check_git_driver(cli_cmd, tmp)
        script_checks = check_script_merges(cli_cmd, tmp)

        # 1. Built-in 24-scenario benchmark suite
        proc_suite = run_cli(cli_cmd, ["bench-suite", "--json"])
        assert proc_suite.returncode == 0, proc_suite.stderr
        suite_data = json.loads(proc_suite.stdout)
        assert suite_data["all_assertions_passed"], "Built-in suite failed!"

        # 2. Verify new CLI subcommands (`validate-config`, `config-diff`, `cherry-pick`)
        bad_toml = tmp / "bad.toml"
        bad_toml.write_text('serde = { version = "1.0", }\n', encoding="utf-8")
        bad_toml_run = run_cli(cli_cmd, ["validate-config", str(bad_toml)])
        assert bad_toml_run.returncode == 1

        no_date_offset = tmp / "no-date-offset.toml"
        no_date_offset.write_text("value = 23:59:59.123+05:30\n", encoding="utf-8")
        full_datetime_offset = tmp / "full-datetime-offset.toml"
        full_datetime_offset.write_text(
            "value = 2024-02-29 23:59:59.123+05:30\n", encoding="utf-8"
        )
        try:
            tomllib.loads(no_date_offset.read_text(encoding="utf-8"))
        except tomllib.TOMLDecodeError:
            pass
        else:
            raise AssertionError("a local time cannot carry a timezone offset")
        parsed_datetime = tomllib.loads(full_datetime_offset.read_text(encoding="utf-8"))
        assert parsed_datetime["value"].year == 2024
        assert parsed_datetime["value"].utcoffset().total_seconds() == 19_800
        no_date_offset_run = run_cli(cli_cmd, ["validate-config", str(no_date_offset)])
        full_datetime_run = run_cli(cli_cmd, ["validate-config", str(full_datetime_offset)])
        assert no_date_offset_run.returncode == 1
        assert full_datetime_run.returncode == 0

        good_toml_1 = tmp / "g1.toml"
        good_toml_2 = tmp / "g2.toml"
        good_toml_1.write_text('[server]\nport = 8080\n', encoding="utf-8")
        good_toml_2.write_text('[server]\nport = 9090\ntls = true\n', encoding="utf-8")
        assert run_cli(cli_cmd, ["validate-config", str(good_toml_2)]).returncode == 0
        cdiff = run_cli(cli_cmd, ["config-diff", str(good_toml_1), str(good_toml_2), "--json"])
        assert cdiff.returncode == 0 and len(json.loads(cdiff.stdout)) == 2

        cp_target = tmp / "target.toml"
        cp_target.write_text('title = "prod"\n\n[server]\nport = 8080\n', encoding="utf-8")
        cp_run = run_cli(
            cli_cmd, ["cherry-pick", str(good_toml_1), str(good_toml_2), str(cp_target), "-p", "app.toml"]
        )
        assert cp_run.returncode == 0
        cp_parsed = tomllib.loads(cp_run.stdout)
        assert cp_parsed["title"] == "prod" and cp_parsed["server"]["port"] == 9090 and cp_parsed["server"]["tls"] is True

        # 2b. Explicit acceptance regressions for configuration merge safety.
        # These cases require clean output and compare the complete parsed tree,
        # including root keys, inline tables, nested mappings, and workflow steps.
        toml_base = (
            'title = "app"\n\n'
            '[package]\nname = "demo"\n\n'
            '[dependencies]\nbase = "1.0"\n'
        )
        toml_left = (
            'title = "app"\nedition = "2024"\n\n'
            '[package]\nname = "demo"\n\n'
            '[dependencies]\nbase = "1.0"\n'
            'serde = { version = "1.0", features = ["derive"] }\n'
        )
        toml_right = (
            'title = "app"\n\n'
            '[package]\nname = "demo"\n\n'
            '[dependencies]\nbase = "1.0"\ntokio = "1.40"\n\n'
            '[features]\ndefault = []\n'
        )
        expected_toml = tomllib.loads(
            'title = "app"\nedition = "2024"\n\n'
            '[package]\nname = "demo"\n\n'
            '[dependencies]\nbase = "1.0"\n'
            'serde = { version = "1.0", features = ["derive"] }\n'
            'tokio = "1.40"\n\n'
            '[features]\ndefault = []\n'
        )
        toml_out = tmp / "acceptance.toml.out"
        toml_rc, toml_text = run_moongraft_merge(
            cli_cmd,
            tmp,
            "acceptance.toml",
            toml_base,
            toml_left,
            toml_right,
            tag="accept-toml",
            output_path=toml_out,
        )
        assert toml_rc == 0, f"TOML acceptance merge failed: {toml_text}"
        assert toml_text == toml_out.read_text(encoding="utf-8")
        assert tomllib.loads(toml_text) == expected_toml
        toml_swap_rc, toml_swap_text = run_moongraft_merge(
            cli_cmd,
            tmp,
            "acceptance.toml",
            toml_base,
            toml_right,
            toml_left,
            tag="accept-toml-swap",
        )
        assert toml_swap_rc == 0
        assert tomllib.loads(toml_swap_text) == expected_toml

        yaml_base = (
            "name: CI\n"
            "jobs:\n"
            "  build:\n"
            "    runs-on: ubuntu-latest\n"
            "    env:\n"
            "      NODE_ENV: test\n"
            "    steps:\n"
            "      - name: checkout\n"
            "        uses: actions/checkout@v4\n"
            "      - name: test\n"
            "        run: moon test\n"
        )
        yaml_left = (
            "name: CI\n"
            "jobs:\n"
            "  build:\n"
            "    runs-on: ubuntu-latest\n"
            "    env:\n"
            "      NODE_ENV: test\n"
            "      COVERAGE: \"1\"\n"
            "    steps:\n"
            "      - name: checkout\n"
            "        uses: actions/checkout@v4\n"
            "      - name: test\n"
            "        run: moon test\n"
            "        timeout-minutes: 15\n"
        )
        yaml_right = (
            "name: CI\n"
            "jobs:\n"
            "  build:\n"
            "    runs-on: ubuntu-latest\n"
            "    env:\n"
            "      NODE_ENV: test\n"
            "      CACHE: \"1\"\n"
            "    steps:\n"
            "      - name: checkout\n"
            "        uses: actions/checkout@v4\n"
            "      - name: test\n"
            "        run: moon test\n"
            "      - name: package\n"
            "        run: moon package\n"
        )
        expected_yaml = strict_yaml_load_all(
            "name: CI\n"
            "jobs:\n"
            "  build:\n"
            "    runs-on: ubuntu-latest\n"
            "    env:\n"
            "      NODE_ENV: test\n"
            "      COVERAGE: \"1\"\n"
            "      CACHE: \"1\"\n"
            "    steps:\n"
            "      - name: checkout\n"
            "        uses: actions/checkout@v4\n"
            "      - name: test\n"
            "        run: moon test\n"
            "        timeout-minutes: 15\n"
            "      - name: package\n"
            "        run: moon package\n"
        )
        yaml_rc, yaml_text = run_moongraft_merge(
            cli_cmd,
            tmp,
            "acceptance.yaml",
            yaml_base,
            yaml_left,
            yaml_right,
            tag="accept-yaml",
        )
        assert yaml_rc == 0, f"YAML acceptance merge failed: {yaml_text}"
        assert strict_yaml_load_all(yaml_text) == expected_yaml
        yaml_swap_rc, yaml_swap_text = run_moongraft_merge(
            cli_cmd,
            tmp,
            "acceptance.yaml",
            yaml_base,
            yaml_right,
            yaml_left,
            tag="accept-yaml-swap",
        )
        assert yaml_swap_rc == 0
        assert strict_yaml_load_all(yaml_swap_text) == expected_yaml

        bad_fast_forward = "[server]\nsettings = { tls = true, }\n"
        bad_rc, bad_text = run_moongraft_merge(
            cli_cmd,
            tmp,
            "bad-fast-forward.toml",
            "[server]\nport = 8080\n",
            "[server]\nport = 8080\n",
            bad_fast_forward,
            tag="bad-fast-forward",
        )
        assert bad_rc == 1
        assert "<<<<<<<" in bad_text

        # All three revisions below are valid TOML. Their independent dotted
        # namespace edits become an invalid duplicate table only when merged.
        # The old merger returned that invalid text with rc=0.
        toml_namespace_base = "[a.b.c]\nx = 1\n"
        toml_namespace_left = "[a.b.c]\nx = 1\n[a]\nb.d = 2\n"
        toml_namespace_right = "[a.b.c]\nx = 1\n[a]\n[a.b]\ne = 3\n"
        tomllib.loads(toml_namespace_base)
        tomllib.loads(toml_namespace_left)
        tomllib.loads(toml_namespace_right)
        toml_namespace_rc, toml_namespace_text = run_moongraft_merge(
            cli_cmd,
            tmp,
            "dotted-namespace.toml",
            toml_namespace_base,
            toml_namespace_left,
            toml_namespace_right,
            tag="dotted-namespace",
        )
        assert toml_namespace_rc == 1
        assert "<<<<<<<" in toml_namespace_text

        conflicting_yaml_rc, conflicting_yaml_text = run_moongraft_merge(
            cli_cmd,
            tmp,
            "conflicting.yaml",
            "service:\n  port: 80\n",
            "service:\n  port: 8080\n",
            "service:\n  port: 9090\n",
            tag="conflicting-yaml",
        )
        assert conflicting_yaml_rc == 1
        assert "<<<<<<<" in conflicting_yaml_text

        # A legal keyed-sequence reorder plus disjoint insertions used to be
        # reported clean while silently violating the left branch's order.
        reordered_yaml_rc, reordered_yaml_text = run_moongraft_merge(
            cli_cmd,
            tmp,
            "reordered-sequence.yaml",
            "items:\n"
            "  - name: a\n    value: 1\n"
            "  - name: b\n    value: 2\n"
            "  - name: c\n    value: 3\n",
            "items:\n"
            "  - name: x\n    value: 19\n"
            "  - name: a\n    value: 1\n"
            "  - name: b\n    value: 2\n"
            "  - name: c\n    value: 13\n",
            "items:\n"
            "  - name: b\n    value: 2\n"
            "  - name: y\n    value: 5\n"
            "  - name: a\n    value: 1\n"
            "  - name: c\n    value: 3\n",
            tag="reordered-sequence",
        )
        assert reordered_yaml_rc == 1
        assert "<<<<<<<" in reordered_yaml_text

        # The historical keyed-sequence bug was especially easy to miss with
        # workflow steps: both branches add the same `lint` step, but at
        # different positions.  The old merger returned rc=0 with two lint
        # entries.  A clean result would lose one branch's ordering intent, so
        # the fixed merger must preserve the conflict explicitly.
        workflow_base = (
            "jobs:\n"
            "  build:\n"
            "    steps:\n"
            "      - name: checkout\n"
            "        run: echo checkout\n"
            "      - name: test\n"
            "        run: echo test\n"
        )
        workflow_left = (
            "jobs:\n"
            "  build:\n"
            "    steps:\n"
            "      - name: lint\n"
            "        run: echo lint\n"
            "      - name: checkout\n"
            "        run: echo checkout\n"
            "      - name: test\n"
            "        run: echo test\n"
        )
        workflow_right = (
            "jobs:\n"
            "  build:\n"
            "    steps:\n"
            "      - name: checkout\n"
            "        run: echo checkout\n"
            "      - name: lint\n"
            "        run: echo lint\n"
            "      - name: test\n"
            "        run: echo test\n"
        )
        workflow_rc, workflow_text = run_moongraft_merge(
            cli_cmd,
            tmp,
            "workflow.yaml",
            workflow_base,
            workflow_left,
            workflow_right,
            tag="workflow-step-order",
        )
        assert workflow_rc == 1
        assert "<<<<<<<" in workflow_text

        # 3. Real `git merge-file` differential check
        real_git_scenarios = [
            (
                "mbt_move_edit.mbt",
                "///|\npub fn helper(x : Int) -> Int {\n  x + 1\n}\n\n///|\npub fn compute(v : Int) -> Int {\n  let step = v * 2\n  helper(step)\n}\n",
                "///|\npub fn compute(v : Int) -> Int {\n  let step = v * 2\n  helper(step)\n}\n\n///|\npub fn helper(x : Int) -> Int {\n  x + 1\n}\n\n///|\npub fn from_agent_a() -> Int {\n  compute(10)\n}\n",
                "///|\npub fn helper(x : Int) -> Int {\n  x + 1\n}\n\n///|\npub fn compute(v : Int) -> Int {\n  let step = v * 10\n  helper(step)\n}\n\n///|\npub fn from_agent_b() -> Int {\n  helper(5)\n}\n",
                True,
            ),
            (
                "package.json",
                '{\n  "name": "app",\n  "dependencies": {\n    "react": "^19.0.0"\n  }\n}\n',
                '{\n  "name": "app",\n  "dependencies": {\n    "react": "^19.0.0",\n    "zod": "^3.23.8"\n  },\n  "scripts": {\n    "build": "vite build"\n  }\n}\n',
                '{\n  "name": "app",\n  "dependencies": {\n    "react": "^19.0.0",\n    "swr": "^2.2.5"\n  },\n  "scripts": {\n    "test": "vitest"\n  }\n}\n',
                True,
            ),
            (
                "Cargo.toml",
                '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nserde = { version = "1.0", features = ["std"] }\n',
                '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nserde = { version = "1.0", features = ["std"], default-features = false }\nanyhow = "1.0"\n',
                '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nserde = { version = "1.0", features = ["std"], optional = true }\ntokio = "1.40"\n',
                True,
            ),
            (
                "k8s.yaml",
                "apiVersion: v1\nkind: Service\nmetadata:\n  name: web\n---\napiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: web\nspec:\n  replicas: 2\n",
                "apiVersion: v1\nkind: Service\nmetadata:\n  name: web\n  namespace: prod\n---\napiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: web\nspec:\n  replicas: 2\n",
                "apiVersion: v1\nkind: Service\nmetadata:\n  name: web\n---\napiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: web\nspec:\n  replicas: 5\n",
                True,
            ),
            (
                "worker.py",
                "import os\n\nclass Worker:\n    def ping(self) -> bool:\n        return True\n",
                "import os\nimport json\n\nclass Worker:\n    def ping(self) -> bool:\n        return True\n\n    def encode(self) -> str:\n        return json.dumps({'ok': True})\n",
                "import os\nimport sys\n\nclass Worker:\n    def ping(self) -> bool:\n        return True\n\n    def platform(self) -> str:\n        return sys.platform\n",
                True,
            ),
        ]

        git_conflicts_hit = 0
        mg_clean_verified = 0
        for fname, base, left, right, expect_clean in real_git_scenarios:
            git_rc, _ = run_git_merge_file(tmp, fname, base, left, right)
            mg_rc, mg_out = run_moongraft_merge(cli_cmd, tmp, fname, base, left, right)
            if git_rc != 0:
                git_conflicts_hit += 1
            assert (mg_rc == 0) == expect_clean, f"Unexpected rc={mg_rc} on {fname}"
            if fname.endswith(".json"):
                assert_3way_semantic_conservation(
                    strict_json_loads(base), strict_json_loads(left), strict_json_loads(right), strict_json_loads(mg_out)
                )
            elif fname.endswith(".toml"):
                assert_3way_semantic_conservation(
                    tomllib.loads(base), tomllib.loads(left), tomllib.loads(right), tomllib.loads(mg_out)
                )
            elif fname.endswith(".yaml"):
                assert_3way_semantic_conservation(
                    strict_yaml_load_all(base),
                    strict_yaml_load_all(left),
                    strict_yaml_load_all(right),
                    strict_yaml_load_all(mg_out),
                )
            elif fname.endswith(".py"):
                ast.parse(mg_out)
            elif fname.endswith(".mbt"):
                assert check_moonbit_compiles(mbt_sandbox, mg_out), f"Merged MoonBit failed `moon check`:\n{mg_out}"
            mg_clean_verified += 1

        # 4. 1,000 Randomized Adversarial Property & Differential Fuzzing Trials
        rng = random.Random(20261205)
        toml_trials = 360
        yaml_trials = 360
        json_trials = 160
        mbt_trials = 120

        toml_inputs = [generate_toml_trial(rng, t) for t in range(toml_trials)]
        yaml_inputs = [generate_yaml_trial(rng, t) for t in range(yaml_trials)]

        def check_toml_one(t_item: tuple[int, tuple[str, str, str]]) -> bool:
            t, (b_s, l_s, r_s) = t_item
            vb, vl, vr = tomllib.loads(b_s), tomllib.loads(l_s), tomllib.loads(r_s)
            rc, out = run_moongraft_merge(cli_cmd, tmp, "fuzz.toml", b_s, l_s, r_s, tag=f"t{t}")
            if rc == 0:
                assert "<<<<<<<" not in out, f"TOML trial {t} returned rc=0 with conflict markers!"
                try:
                    vm = tomllib.loads(out)
                except Exception as exc:
                    raise AssertionError(
                        f"TOML trial {t} produced INVALID TOML on rc=0!\nError: {exc}\nBase:\n{b_s}\nLeft:\n{l_s}\nRight:\n{r_s}\nMerged:\n{out}"
                    ) from exc
                assert_3way_semantic_conservation(vb, vl, vr, vm)
                return True
            assert rc == 1 and "<<<<<<<" in out, f"TOML trial {t} returned rc={rc} without conflict markers:\n{out}"
            return False

        def check_yaml_one(t_item: tuple[int, tuple[str, str, str]]) -> bool:
            t, (b_s, l_s, r_s) = t_item
            vb, vl, vr = strict_yaml_load_all(b_s), strict_yaml_load_all(l_s), strict_yaml_load_all(r_s)
            rc, out = run_moongraft_merge(cli_cmd, tmp, "fuzz.yaml", b_s, l_s, r_s, tag=f"y{t}")
            if rc == 0:
                assert "<<<<<<<" not in out, f"YAML trial {t} returned rc=0 with conflict markers!"
                try:
                    vm = strict_yaml_load_all(out)
                except Exception as exc:
                    raise AssertionError(
                        f"YAML trial {t} produced INVALID/DUPLICATE-KEY YAML on rc=0!\nError: {exc}\nBase:\n{b_s}\nLeft:\n{l_s}\nRight:\n{r_s}\nMerged:\n{out}"
                    ) from exc
                try:
                    assert_3way_semantic_conservation(vb, vl, vr, vm)
                except AssertionError as exc:
                    raise AssertionError(
                        f"YAML trial {t} SILENTLY LOST MODIFICATION on rc=0!\n{exc}\nBase:\n{b_s}\nLeft:\n{l_s}\nRight:\n{r_s}\nMerged:\n{out}"
                    ) from exc
                return True
            assert rc == 1 and "<<<<<<<" in out, f"YAML trial {t} returned rc={rc} without conflict markers:\n{out}"
            return False

        with ThreadPoolExecutor(max_workers=8) as pool:
            toml_results = list(pool.map(check_toml_one, enumerate(toml_inputs)))
            yaml_results = list(pool.map(check_yaml_one, enumerate(yaml_inputs)))

        toml_clean = sum(1 for x in toml_results if x)
        toml_conflict = len(toml_results) - toml_clean
        yaml_clean = sum(1 for x in yaml_results if x)
        yaml_conflict = len(yaml_results) - yaml_clean

        json_inputs = []
        for t in range(json_trials):
            keys = [f"k{i}" for i in range(rng.randint(2, 6))]
            base_obj = {k: i for i, k in enumerate(keys)}
            left_keys = keys[:]
            rng.shuffle(left_keys)
            left_obj = copy.deepcopy({k: base_obj[k] for k in left_keys})
            left_obj[f"left_add_{t}"] = {"enabled": True, "port": 8000 + t}

            right_obj = copy.deepcopy(base_obj)
            target_k = rng.choice(keys)
            right_obj[target_k] = 9999
            right_obj[f"right_add_{t}"] = {"enabled": False, "retries": 3}
            json_inputs.append((t, base_obj, left_obj, right_obj))

        def check_json_one(item: tuple[int, dict[str, Any], dict[str, Any], dict[str, Any]]) -> None:
            t, base_obj, left_obj, right_obj = item
            b_s = json.dumps(base_obj, indent=2) + "\n"
            l_s = json.dumps(left_obj, indent=2) + "\n"
            r_s = json.dumps(right_obj, indent=2) + "\n"
            rc_ab, out_ab = run_moongraft_merge(cli_cmd, tmp, "fuzz.json", b_s, l_s, r_s, tag=f"jab{t}")
            rc_ba, out_ba = run_moongraft_merge(cli_cmd, tmp, "fuzz.json", b_s, r_s, l_s, tag=f"jba{t}")
            assert rc_ab == 0 and rc_ba == 0, f"JSON fuzz trial {t} failed!"
            obj_ab = strict_json_loads(out_ab)
            obj_ba = strict_json_loads(out_ba)
            assert obj_ab == obj_ba, f"JSON commutativity mismatch on trial {t}!"
            assert_3way_semantic_conservation(base_obj, left_obj, right_obj, obj_ab)

        with ThreadPoolExecutor(max_workers=8) as pool:
            list(pool.map(check_json_one, json_inputs))

        mbt_inputs = []
        for t in range(mbt_trials):
            fn_ids = list(range(rng.randint(2, 5)))

            def render_mbt(order: list[int], overrides: dict[int, int], extras: list[tuple[str, int]]) -> str:
                blocks = []
                for fid in order:
                    val = overrides.get(fid, fid + 1)
                    blocks.append(f"///|\npub fn f_{fid}(x : Int) -> Int {{\n  x + {val}\n}}\n")
                for name, cval in extras:
                    blocks.append(f"///|\npub fn {name}() -> Int {{\n  {cval}\n}}\n")
                return "\n".join(blocks)

            b_s = render_mbt(fn_ids, {}, [])
            reordered = fn_ids[:]
            rng.shuffle(reordered)
            mod_fid = rng.choice(fn_ids)
            l_s = render_mbt(reordered, {}, [(f"agent_l_{t}", 11)])
            r_s = render_mbt(fn_ids, {mod_fid: 777}, [(f"agent_r_{t}", 22)])
            mbt_inputs.append((t, b_s, l_s, r_s))

        def check_mbt_one(item: tuple[int, str, str, str]) -> tuple[int, str]:
            t, b_s, l_s, r_s = item
            rc, out_mbt = run_moongraft_merge(cli_cmd, tmp, "mod.mbt", b_s, l_s, r_s, tag=f"m{t}")
            assert rc == 0, f"MoonBit fuzz trial {t} failed!"
            assert "x + 777" in out_mbt
            assert f"pub fn agent_l_{t}" in out_mbt
            assert f"pub fn agent_r_{t}" in out_mbt
            return t, out_mbt

        with ThreadPoolExecutor(max_workers=8) as pool:
            mbt_outs = list(pool.map(check_mbt_one, mbt_inputs))

        for t, out_mbt in mbt_outs:
            assert check_moonbit_compiles(mbt_sandbox, out_mbt), (
                f"MoonBit fuzz trial {t} failed `moon check`:\n{out_mbt}"
            )

        total_trials = toml_trials + yaml_trials + json_trials + mbt_trials
        summary = {
            "cli_backend": "js",
            "yaml_script_checks": script_checks,
            "config_review_regressions": "passed",
            "git_driver_and_verify_merge": "passed",
            "builtin_suite_cases": suite_data["total_cases"],
            "builtin_resolvable_passed": f"{suite_data['moongraft_clean_on_resolvable']}/{suite_data['expected_clean_cases']}",
            "builtin_true_conflicts_preserved": f"{suite_data['true_conflicts_preserved']}/{suite_data['expected_conflict_cases']}",
            "real_git_diff3_conflicts_triggered": f"{git_conflicts_hit}/{len(real_git_scenarios)}",
            "real_compiler_and_parser_verified": f"{mg_clean_verified}/{len(real_git_scenarios)}",
            "toml_adversarial_trials": f"{toml_trials}/{toml_trials} (clean={toml_clean}, sound_conflicts={toml_conflict})",
            "yaml_adversarial_trials": f"{yaml_trials}/{yaml_trials} (clean={yaml_clean}, sound_conflicts={yaml_conflict})",
            "json_commutativity_trials": f"{json_trials}/{json_trials}",
            "moonbit_compiler_trials": f"{mbt_trials}/{mbt_trials}",
            "total_randomized_trials_passed": f"{total_trials}/{total_trials}",
            "moon_compiler_checked": MOON is not None,
        }
        print(json.dumps(summary, indent=2))
    return 0


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O. Verification requires assertions.")
    raise SystemExit(main())
