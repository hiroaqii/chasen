#!/usr/bin/env python3
"""Build source archives with external, content-addressed Zig dependencies."""

import argparse
from dataclasses import dataclass
import gzip
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
from urllib.error import HTTPError
from urllib.request import urlopen

from release_snapshot import export_snapshot

ROOT = Path(__file__).resolve().parents[1]
REPOSITORY_URL = "https://github.com/hiroaqii/chasen"
DEFAULT_URL = REPOSITORY_URL + "/releases/download/{name}-v{version}/{name}-{version}.tar.gz"
# Repository docs use inline Markdown links with unescaped relative paths.
MARKDOWN_PATH = re.compile(r"(?<=\]\()(?!/)[\w./-]+(?=[#)])")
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


def archive_markdown(file, included, repo, tag, pins):
    def link(match):
        target = (file.parent / match[0]).resolve()
        if any(target.is_relative_to(path) for path in included):
            return match[0]
        if not target.is_relative_to(repo) or not target.exists():
            raise ValueError(f"{file.relative_to(repo)}: missing documentation target {match[0]}")
        ref = tag
        for dep, version in pins.items():
            if target.is_relative_to(repo / "packages" / dep):
                ref = f"{dep}-v{version}"
                break
        view = "tree" if target.is_dir() else "blob"
        return f"{REPOSITORY_URL}/{view}/{ref}/{target.relative_to(repo).as_posix()}"

    return MARKDOWN_PATH.sub(link, file.read_bytes().decode()).encode()


def make_archive(output, package, manifest, repo, tag):
    files = set()
    included = []
    for item in package.paths:
        path = package.source / item
        if not item or ".." in Path(item).parts or Path(item).is_absolute():
            raise ValueError(f"unexpected package path: {item!r}")
        if not path.exists():
            raise FileNotFoundError(path)
        included.append(path)
        if path.is_dir():
            files.update(p for p in path.rglob("*") if p.is_file())
        else:
            files.add(path)

    with output.open("wb") as stream, gzip.GzipFile(
        filename="", mode="wb", fileobj=stream, mtime=0
    ) as compressed, tarfile.open(fileobj=compressed, mode="w") as archive:
        for file in sorted(files):
            name = file.relative_to(package.source).as_posix()
            if file.is_symlink():
                raise ValueError(f"unexpected symlink in package: {file}")
            if name == "build.zig.zon":
                data = manifest.encode()
            elif file.suffix == ".md":
                data = archive_markdown(file, included, repo, tag, package.pins)
            else:
                data = file.read_bytes()
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = 0o755 if file.stat().st_mode & 0o111 else 0o644
            archive.addfile(info, io.BytesIO(data))


@dataclass
class Package:
    source: Path
    manifest: str
    paths: list
    version: str
    refs: dict  # relative path in build.zig.zon -> package name
    pins: dict  # package name -> selected release version


def read_packages(root):
    pins = json.loads((root / "release-pins.json").read_text())
    sources = {root: "chasen"}
    sources.update({p.parent: p.parent.name for p in (root / "packages").glob("*/build.zig.zon")})
    if set(pins) != set(sources.values()):
        raise ValueError("release-pins.json must have one entry per package")
    packages = {}
    for source, name in sources.items():
        manifest, paths = included_paths((source / "build.zig.zon").read_text(), source == root)
        refs = {}
        for path in DEPENDENCY_PATH.findall(manifest):
            dep = (source / path).resolve()
            if dep not in sources:
                raise ValueError(f"{name}: unknown local package {path}")
            refs[path] = sources[dep]
        if set(pins[name]) != set(refs.values()):
            raise ValueError(f"{name}: release-pins.json must pin exactly {sorted(refs.values())}")
        version = VERSION.search(manifest)[1]
        for v in [version, *pins[name].values()]:
            if not isinstance(v, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.+-]+)?", v):
                raise ValueError(f"{name}: invalid release version {v!r}")
        packages[name] = Package(source, manifest, paths, version, refs, pins[name])
    return packages


@dataclass
class Asset:
    url: str
    digest: str
    manifest: str
    file: Path


def describe_archive(path, url, name, version, work, env):
    with tarfile.open(path, "r:gz") as archive:
        try:
            info = archive.getmember("build.zig.zon")
        except KeyError:
            raise ValueError(f"missing build.zig.zon in {url}") from None
        if not info.isfile():
            raise ValueError(f"expected a manifest file in {url}")
        manifest = archive.extractfile(info).read().decode()
    digest = subprocess.check_output(
        ["zig", "fetch", str(path)], cwd=work, env=env, text=True
    ).strip()
    actual_version = VERSION.search(manifest)
    if (not digest.startswith(name.replace("-", "_") + "-") or not actual_version
            or actual_version[1] != version):
        raise ValueError(f"{path.name} does not contain the expected {name} {version}")
    return Asset(url, digest, manifest, path)


def fetch_published(path, url, name, version, work, env):
    try:
        response = urlopen(url, timeout=60)
    except HTTPError as err:
        if err.code == 404:
            return None
        raise
    with response, path.open("wb") as stream:
        shutil.copyfileobj(response, stream)
    return describe_archive(path, url, name, version, work, env)


def check_shared_modules(deps):
    # The umbrella enables both adapters. Each of these edges exposes a module
    # also imported directly by the umbrella. UI's example-only anim pin does not.
    for owner, shared in [("chasen-ui", "chasen-core"), ("chasen-ui", "chasen-graphics"),
                          ("chasen-graphics", "chasen-core")]:
        key = shared.replace("-", "_")
        entry = re.search(rf'\.{key}\s*=\s*\.\{{([^}}]*)\}}', deps[owner].manifest)
        digest = re.search(r'\.hash\s*=\s*"([^"]+)"', entry[1]) if entry else None
        if not digest or digest[1] != deps[shared].digest:
            raise ValueError(f"chasen: {owner} must use the same {shared} as the umbrella; "
                             f"select compatible releases in release-pins.json")


def build_archives(output, url_template, ref, names):
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".chasen-release-", dir=output) as tmp:
        work = Path(tmp)
        root = work / "source"
        root.mkdir()
        export_snapshot(ROOT, ref, root)
        packages = read_packages(root)
        selected = set(names or packages)
        if unknown := selected - packages.keys():
            raise ValueError(f"unknown packages: {sorted(unknown)}")
        downloads = work / "published"
        downloads.mkdir()
        env = {**os.environ, "ZIG_LOCAL_PKG_DIR": str(work / "pkg")}
        env.setdefault("ZIG_GLOBAL_CACHE_DIR", str(work / "cache"))
        resolved = {}
        visiting = set()

        def resolve(name, version):
            key = (name, version)
            if key in resolved:
                return resolved[key]
            if key in visiting:
                raise ValueError(f"cyclic release dependency at {name} {version}")
            visiting.add(key)
            filename = f"{name}-{version}.tar.gz"
            url = url_template.format(name=name, version=version)
            existing = fetch_published(downloads / filename, url, name, version, work, env)
            package = packages[name]
            if name in selected and version == package.version:
                deps = {dep: resolve(dep, pin) for dep, pin in package.pins.items()}
                if name == "chasen":
                    check_shared_modules(deps)

                def publish_path(match):
                    asset = deps[package.refs[match[1]]]
                    return f".url = {json.dumps(asset.url)}, .hash = {json.dumps(asset.digest)}"

                manifest = DEPENDENCY_PATH.sub(publish_path, package.manifest)
                candidate = work / filename
                make_archive(candidate, package, manifest, root, f"{name}-v{version}")
                asset = describe_archive(candidate, url, name, version, work, env)
                if existing:
                    if asset.digest != existing.digest:
                        raise ValueError(f"{name} {version} is already published with different "
                                         f"contents; bump its version before publishing changes")
                    asset = existing
            else:
                if not existing:
                    raise ValueError(f"missing published dependency {name} {version} at {url}; "
                                     f"publish that version or select it in the same build")
                asset = existing
            resolved[key] = asset
            visiting.remove(key)
            return asset

        assets = [resolve(name, packages[name].version) for name in sorted(selected)]
        for asset in assets:
            asset.file.replace(output / asset.file.name)
            print(f"{asset.file.name}  {asset.digest}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--url-template", default=DEFAULT_URL,
                        help="release URL containing {name} and {version}")
    parser.add_argument("--ref", default="HEAD", help="Git commit or tag to package (default: HEAD)")
    parser.add_argument("--package", action="append", help="package to build (repeatable; default: all)")
    args = parser.parse_args()
    try:
        build_archives(args.output.resolve(), args.url_template, args.ref, args.package)
    except (OSError, ValueError, tarfile.TarError, subprocess.CalledProcessError) as err:
        parser.exit(1, f"release failed: {err}\n")
