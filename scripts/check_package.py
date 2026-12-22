"""Build the local archive and run a consumer without publishing or fetching a release."""

from pathlib import Path
import re
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def run(*args: str, cwd: Path = ROOT) -> None:
    subprocess.run(args, cwd=cwd, check=True)


def main() -> None:
    manifest = (ROOT / "moon.mod").read_text(encoding="utf-8")
    version = re.search(r'^version\s*=\s*"([^"]+)"', manifest, re.MULTILINE)
    if version is None:
        raise ValueError("Missing module version")
    release = version[1]
    run("moon", "package")
    archive = ROOT / "_build" / "publish" / f"snozzz-moongraft-{release}.zip"
    with tempfile.TemporaryDirectory(prefix="moongraft-package-") as tmp:
        workspace = Path(tmp)
        lib = workspace / "lib"
        app = workspace / "app"
        app.mkdir()
        with zipfile.ZipFile(archive) as bundle:
            for name in ("moon.mod", "moon.pkg", "LICENSE", "README.mbt.md", "pkg.generated.mbti"):
                if bundle.read(name) != (ROOT / name).read_bytes():
                    raise ValueError(f"Unexpected content in package file {name}")
            bundle.extractall(lib)
        (workspace / "moon.work").write_text('members = ["./lib", "./app"]\n', encoding="utf-8")
        (app / "moon.mod").write_text(
            'name = "local/consumer"\nversion = "0.1.0"\n'
            f'import {{ "snozzz/moongraft@{release}", }}\n', encoding="utf-8"
        )
        (app / "moon.pkg").write_text('import { "snozzz/moongraft", } for "test"\n', encoding="utf-8")
        (app / "consumer_test.mbt").write_text(
            r'''///|
test "use the packaged merge, audit and solve APIs" {
  let base = "port: 80\nmode: dev\n"
  let left = "port: 443\nmode: dev\n"
  let right = "port: 80\nmode: prod\n"
  let merged = @moongraft.merge(base, left, right, path="app.yml")
  assert_true(merged.is_clean())
  assert_true(@moongraft.verify_config_merge(base, left, right, merged.merged_text, path="app.yml").passed)
  assert_false(@moongraft.verify_config_merge(base, left, right, right, path="app.yml").passed)
  let conflict = @moongraft.merge("x = 1\n", "x = 2\n", "x = 3\n", path="app.toml")
  assert_false(conflict.is_clean())
  assert_false(@moongraft.solve_conflicts(conflict.merged_text, path="app.toml").is_clean())
}
''', encoding="utf-8"
        )
        run("moon", "test", "app", "--deny-warn", cwd=workspace)
        run("moon", "build", "--target", "js", "--release", cwd=lib)
        # A workspace shares one build directory across member modules.
        entries = list(workspace.glob("**/js/release/build/**/cmd/main/main.js"))
        if len(entries) != 1:
            raise RuntimeError(f"Expected one packaged CLI, found {entries}")
        cli_version = subprocess.check_output(["node", entries[0], "--version"], text=True).strip()
        if cli_version != release:
            raise ValueError(f"CLI version {cli_version} differs from module {release}")
    print(f"{archive.name}: checked package contents, public APIs and CLI version")


if __name__ == "__main__":
    main()
