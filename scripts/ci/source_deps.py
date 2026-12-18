"""Hash-locked dependencies for source builds and tests on every platform."""

from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
GROUPS = ("source", "dev", "local-stt", "voice")
LOCKS = {group: ROOT / "scripts" / "ci" / f"requirements-{group}.txt" for group in GROUPS}


def requirements() -> dict[str, list[str]]:
    data = tomllib.loads((ROOT / "pyproject.toml").read_text(encoding="utf-8"))
    project = data["project"]
    return {
        "source": project["dependencies"] + data["build-system"]["requires"],
        **{group: project["optional-dependencies"][group] for group in GROUPS[1:]},
    }


def canonical(requirement: str) -> str:
    name, version = requirement.split("==", 1)
    name = re.sub(r"[-_.]+", "-", name.strip().lower())
    # uv expands major/minor bounds to python_full_version. These particular
    # lower-inclusive and upper-exclusive bounds have identical meaning.
    version = re.sub(r"python_full_version(?=\s*(?:>=|<)\s*['\"]\d+\.\d+['\"])", "python_version", version)
    return name + "==" + re.sub(r"\s+", "", version.replace('"', "'"))


def check_lock(group: str, pins: list[str]) -> None:
    expected = {canonical(pin) for pin in pins}
    actual: dict[str, int] = {}
    current = None
    for raw in LOCKS[group].read_text(encoding="utf-8").splitlines():
        line = raw.split("#", 1)[0].strip().rstrip("\\").strip()
        if not line:
            continue
        if line.startswith("--hash="):
            if current is None or not re.fullmatch(r"--hash=sha256:[0-9a-f]{64}", line):
                raise ValueError(f"invalid hash in {LOCKS[group].name}")
            actual[current] += 1
            continue
        current = canonical(line)
        if current in actual:
            raise ValueError(f"duplicate requirement in {LOCKS[group].name}: {line}")
        actual[current] = 0
    if expected != actual.keys() or not all(actual.values()):
        raise ValueError(
            f"{LOCKS[group].name} does not match pyproject.toml or lacks hashes; regenerate the source locks"
        )


def check() -> None:
    for group, pins in requirements().items():
        check_lock(group, pins)


def lock() -> None:
    uv = shutil.which("uv")
    if uv is None:
        raise ValueError("uv is required to regenerate source locks")
    env = dict(os.environ, UV_CONFIG_FILE=os.devnull, UV_NO_CONFIG="1")
    with tempfile.TemporaryDirectory() as directory:
        for group, pins in requirements().items():
            source = Path(directory) / f"{group}.in"
            source.write_text("\n".join(pins) + "\n", encoding="utf-8")
            subprocess.run(
                [
                    uv,
                    "pip",
                    "compile",
                    str(source),
                    "--generate-hashes",
                    "--no-deps",
                    "--universal",
                    "--python-version",
                    "3.11",
                    "--index-url",
                    "https://pypi.org/simple",
                    "--no-header",
                    "--no-annotate",
                    "--quiet",
                    "-o",
                    str(LOCKS[group]),
                ],
                check=True,
                env=env,
            )
    check()


def install(args: argparse.Namespace) -> None:
    check()
    uv = shutil.which("uv") if not args.non_editable else None
    command = (
        [uv, "pip", "install", "--python", sys.executable]
        if uv
        else [sys.executable, "-m", "pip", "install", "--disable-pip-version-check"]
    )
    groups = ["source"] + [group for group in GROUPS[1:] if getattr(args, group.replace("-", "_"))]
    locks = [item for group in groups for item in ("-r", str(LOCKS[group]))]
    # Only the repository itself is installed without a hash. Its build backend
    # is already pinned and installed, and the local build cannot fetch packages.
    packaging = ["--no-cache-dir", "--no-compile"] if args.non_editable else []
    subprocess.run(
        [*command, *packaging, "--require-hashes", "--no-deps", "--only-binary", ":all:", *locks], check=True
    )
    project = [str(ROOT)] if args.non_editable else ["-e", str(ROOT)]
    subprocess.run([*command, *packaging, "--no-index", "--no-deps", "--no-build-isolation", *project], check=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("lock")
    sub.add_parser("check")
    installer = sub.add_parser("install")
    for group in GROUPS[1:]:
        installer.add_argument("--" + group, action="store_true")
    installer.add_argument("--non-editable", action="store_true")
    args = parser.parse_args()
    if args.command == "lock":
        lock()
    elif args.command == "check":
        check()
    else:
        install(args)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
