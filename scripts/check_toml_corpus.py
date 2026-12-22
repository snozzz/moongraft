"""Exercise the JS validator and merge fast path on a local toml-lang/toml-test checkout."""

from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "_build/js/release/build/cmd/main/main.js"


def check(path: Path) -> str | None:
    raw = path.read_bytes()
    valid = path.relative_to(TESTS).parts[0] == "valid"
    try:
        raw.decode("utf-8")
        expected = 0 if valid else 1
    except UnicodeDecodeError:
        if valid:
            return f"{path}: valid fixture has broken UTF-8"
        expected = 2

    for args in (["validate-config", path, "--json"], ["merge", path, path, path]):
        proc = subprocess.run(["node", CLI, *args], capture_output=True, timeout=15)
        error = f"{path} {args[0]}: expected rc={expected}, got {proc.returncode}, {proc.stderr[:160]!r}"
        if proc.returncode != expected:
            return error
        if expected == 2:
            if proc.stdout or b"Invalid UTF-8" not in proc.stderr:
                return error
        elif args[0] == "validate-config":
            report = json.loads(proc.stdout)
            if report["valid"] is not valid or bool(report["errors"]) == valid:
                return error
        elif valid and proc.stdout != raw:
            return f"{path}: changed bytes on identical inputs"
        elif not valid and not all(marker in proc.stdout for marker in (b"<<<<<<<", b"|||||||", b"=======", b">>>>>>>")):
            return f"{path}: missing conflict markers"
    return None


if __name__ == "__main__":
    TESTS = Path(sys.argv[1]) / "tests"
    manifest = (TESTS / "files-toml-1.0.0").read_text(encoding="utf-8").splitlines()
    files = [TESTS / name for name in manifest if name.endswith(".toml")]
    if len(files) != 717:
        sys.exit(f"Expected 717 TOML fixtures at the pinned revision, found {len(files)}")
    subprocess.run(["moon", "build", "--target", "js", "--release"], cwd=ROOT, check=True)
    with ThreadPoolExecutor(max_workers=6) as pool:
        failures = [error for error in pool.map(check, files) if error]
    print(f"TOML 1.0 validation and identical-input merges: {len(files) - len(failures)}/{len(files)}")
    if failures:
        sys.exit("\n".join(failures))
