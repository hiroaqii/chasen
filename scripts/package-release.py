#!/usr/bin/env python3
"""Build source archives with external, content-addressed Zig dependencies."""

import argparse
import gzip
import io
import json
import os
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_URL = (
    "https://github.com/hiroaqii/chasen/releases/download/"
    "{name}-v{version}/{name}-{version}.tar.gz"
)
# The repository manifests use literal paths, never expressions.
PATH_LIST = re.compile(r'\.paths\s*=\s*\.\{(?P<paths>[^}]*)\}', re.DOTALL)
DEPENDENCY_PATH = re.compile(r'\.path\s*=\s*"([^"\\]+)"')
VERSION = re.compile(r'\.version\s*=\s*"([^"\\]+)"')


def included_paths(manifest, is_facade):
    match = PATH_LIST.search(manifest)
    if not match:
        raise ValueError("expected an explicit .paths allowlist")
    entries = match["paths"].strip().removesuffix(",").split(",")
    paths = [json.loads(entry) for entry in entries]
    if is_facade:
        paths.remove("packages")  # Local sibling dependencies become released URLs below.
        replacement = ", ".join(json.dumps(p) for p in paths)
        manifest = manifest[:match.start("paths")] + replacement + manifest[match.end("paths"):]
    return manifest, paths


def make_archive(output, source, paths, manifest):
    files = set()
    for item in paths:
        path = source / item
        if not item or ".." in Path(item).parts or Path(item).is_absolute():
            raise ValueError(f"unexpected package path: {item!r}")
        if not path.exists():
            raise FileNotFoundError(path)
        if path.is_dir():
            files.update(p for p in path.rglob("*") if p.is_file())
        else:
            files.add(path)

    with output.open("wb") as stream, gzip.GzipFile(
        filename="", mode="wb", fileobj=stream, mtime=0
    ) as compressed, tarfile.open(fileobj=compressed, mode="w") as archive:
        for file in sorted(files):
            name = file.relative_to(source).as_posix()
            if file.is_symlink():
                raise ValueError(f"unexpected symlink in package: {file}")
            data = manifest.encode() if name == "build.zig.zon" else file.read_bytes()
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = 0o755 if file.stat().st_mode & 0o111 else 0o644
            archive.addfile(info, io.BytesIO(data))


def build_archives(output, url_template):
    manifests = {
        path.parent: path.read_text()
        for path in [*(ROOT / "packages").glob("*/build.zig.zon"), ROOT / "build.zig.zon"]
    }
    built = {}
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".chasen-release-", dir=output) as tmp:
        # Hash exactly what users fetch. Keep cache population out of both the checkout and
        # the user's package cache, including when building an unpublished development version.
        work = Path(tmp)
        env = {**os.environ, "ZIG_GLOBAL_CACHE_DIR": str(work / "cache"),
               "ZIG_LOCAL_PKG_DIR": str(work / "pkg")}
        while manifests:
            previous = len(manifests)
            for source, original in list(manifests.items()):
                refs = {p: (source / p).resolve() for p in DEPENDENCY_PATH.findall(original)}
                if missing := set(refs.values()) - (manifests.keys() | built.keys()):
                    raise ValueError(f"unknown package dependencies for {source}: {missing}")
                if any(dep not in built for dep in refs.values()):
                    continue
                manifest, paths = included_paths(original, source == ROOT)

                def publish_path(match):
                    url, digest = built[refs[match[1]]]
                    return f".url = {json.dumps(url)}, .hash = {json.dumps(digest)}"

                manifest = DEPENDENCY_PATH.sub(publish_path, manifest)
                name = "chasen" if source == ROOT else source.name
                version = VERSION.search(manifest)[1]
                filename = f"{name}-{version}.tar.gz"
                archive = work / filename
                make_archive(archive, source, paths, manifest)
                digest = subprocess.check_output(
                    ["zig", "fetch", str(archive)], cwd=work, env=env, text=True
                ).strip()
                built[source] = (url_template.format(name=name, version=version), digest)
                del manifests[source]
                print(f"{filename}  {digest}", flush=True)
            if len(manifests) == previous:
                raise ValueError(f"cyclic local dependencies: {list(manifests)}")

        # Publish outputs only after every archive has been successfully hashed.
        for archive in sorted(work.glob("*.tar.gz")):
            archive.replace(output / archive.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--url-template", default=DEFAULT_URL,
                        help="release URL containing {name} and {version}")
    args = parser.parse_args()
    build_archives(args.output.resolve(), args.url_template)
