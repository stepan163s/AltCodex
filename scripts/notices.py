"""Bundle license texts from the locked macOS dependency graph."""
import json
import pathlib
import subprocess
import sys

metadata = json.loads(subprocess.check_output([
    "cargo", "metadata", "--locked", "--format-version", "1",
    "--manifest-path", "CockpitAuth/Cargo.toml",
    "--filter-platform", "aarch64-apple-darwin",
]))
parts = ["Third-party notices for AltCodex\nDependencies retain their original licenses."]
for package in sorted(metadata["packages"], key=lambda p: (p["name"], p["version"])):
    if package["id"] == metadata["resolve"]["root"]:
        continue
    name = package["name"]
    base = pathlib.Path(package["manifest_path"]).parent
    files = sorted(path for path in base.iterdir() if path.is_file() and
                   path.name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "COPYRIGHT",
                                                 "NOTICE", "UNLICENSE")))
    if not files:
        raise SystemExit("Missing license for " + name)
    parts.append(f"{'=' * 64}\n{name} {package['version']}  ({package['license']})\n"
                 f"https://crates.io/crates/{name}/{package['version']}")
    for path in files:
        parts.append(f"{path.name}\n{path.read_text(encoding='utf-8').strip()}")
pathlib.Path(sys.argv[1]).write_text("\n\n".join(parts) + "\n", encoding="utf-8")
