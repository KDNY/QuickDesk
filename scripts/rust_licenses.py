"""Collects the licenses of the Rust libraries that are linked into our programs.

    python rust_licenses.py <output file> <Cargo.toml> [<Cargo.toml> ...]
"""
import json
import subprocess
import sys
from pathlib import Path

LINE = "=" * 80
NAMES = ("license", "licence", "copying", "notice", "copyright", "unlicense")


def packages(manifest):
    data = json.loads(subprocess.run(
        ["cargo", "metadata", "--format-version", "1", "--locked", "--manifest-path", manifest],
        check=True, stdout=subprocess.PIPE, encoding="utf-8").stdout)
    return [package for package in data["packages"] if package["source"]]  # the others are ours


def main(output, manifests):
    found = {(package["name"], package["version"]): package for manifest in manifests for package in packages(manifest)}
    texts, missing = {}, []
    for (name, version), package in sorted(found.items()):
        folder = Path(package["manifest_path"]).parent
        files = sorted(file for file in folder.iterdir() if file.is_file() and file.name.lower().startswith(NAMES))
        title = f"{name} {version} ({package['license'] or 'see text'}) {package['repository'] or ''}".strip()
        if not files:
            missing.append(title + "\n    Authors: " + (", ".join(package["authors"]) or "see the repository"))
        for file in files:
            text = file.read_text(encoding="utf-8", errors="replace").replace("\r\n", "\n").strip()
            texts.setdefault(text, []).append(title)
    if not found:
        sys.exit("no Rust libraries found")
    parts = ["Licenses of the Rust libraries in DialPOS Support.\n"]
    for text, titles in sorted(texts.items(), key=lambda item: item[1]):
        parts.append(f"{LINE}\n" + "\n".join(dict.fromkeys(titles)) + f"\n{LINE}\n\n{text}\n")
    if missing:
        parts.append(f"{LINE}\nLibraries that ship without a license file, under the license they name\n{LINE}\n\n"
                     + "\n".join(missing) + "\n")
    Path(output).parent.mkdir(parents=True, exist_ok=True)
    Path(output).write_text("\n".join(parts), encoding="utf-8", newline="\n")
    print(f"[*] {output}: {len(found)} libraries, {len(missing)} without a license file")


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2:])
