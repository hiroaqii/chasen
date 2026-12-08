#!/usr/bin/env python3
"""Publish independent package upgrades over HTTP and run a fresh Zig consumer."""

import hashlib
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tarfile
import tempfile
from urllib.request import urlopen

from release_fixture import BASELINE, commit, create_fixture, serve_archives, set_version

SMOKE = runpy.run_path(str(Path(__file__).with_name("smoke-release.py")))


class Registry:
    def __init__(self, repo, published, base):
        self.repo = repo
        self.published = published
        self.base = base
        self.hashes = {}

    def package(self, output, packages, ref):
        command = [sys.executable, self.repo / "scripts/package-release.py",
                   "--output", output, "--url-template", self.base + "/{name}-{version}.tar.gz"]
        for package in packages:
            command.extend(["--package", package])
        if ref:
            command.extend(["--ref", ref])
        env = {**os.environ, "ZIG_GLOBAL_CACHE_DIR": str(self.repo.parent / "packager-cache")}
        return subprocess.run(command, cwd=self.repo, env=env, capture_output=True, text=True)

    def publish(self, archives, *, packages=(), ref=None):
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary)
            result = self.package(output, packages, ref)
            if result.returncode:
                raise RuntimeError(result.stderr or result.stdout)
            expected = set(archives)
            actual = {path.name for path in output.iterdir()}
            if actual != expected:
                raise AssertionError(f"expected to publish {expected}, produced {actual}")
            for filename in sorted(expected):
                digest = hashlib.sha256((output / filename).read_bytes()).digest()
                if filename in self.hashes:
                    if digest != self.hashes[filename]:
                        raise AssertionError(f"release retry changed {filename}")
                    print(f"Verified byte-identical retry of {filename}", flush=True)
                else:
                    self.hashes[filename] = digest
                    shutil.copyfile(output / filename, self.published / filename)
                    print(f"Published {filename}", flush=True)

    def expect_failure(self, package, diagnostic):
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary)
            result = self.package(output, [package], ref=None)
            if result.returncode == 0 or diagnostic not in result.stderr or any(output.iterdir()):
                raise AssertionError(f"expected rejection for {package}: {result}")
            print(f"Rejected {package}: {diagnostic}", flush=True)

    def check_published_bytes(self):
        for filename, digest in self.hashes.items():
            with urlopen(self.base + "/" + filename) as response:
                if hashlib.sha256(response.read()).digest() != digest:
                    raise AssertionError(f"changed bytes at the published URL for {filename}")


def update_pins(repo, updates):
    path = repo / "release-pins.json"
    pins = json.loads(path.read_text())
    for name, dependencies in updates.items():
        pins[name].update(dependencies)
    path.write_text(json.dumps(pins, indent=2) + "\n")


def publish_upgrades(registry):
    repo = registry.repo
    core = repo / "packages/chasen-core"
    ui = repo / "packages/chasen-ui"
    archives = {name: f"{name}-{BASELINE}.tar.gz" for name in SMOKE["CASES"]}
    registry.publish(archives.values())
    # A local note under a packaged directory must not change a retry from HEAD.
    with tempfile.NamedTemporaryFile(dir=core / "src") as note:
        note.write(b"untracked release notes")
        note.flush()
        registry.publish([archives["chasen-core"]], packages=["chasen-core"])

    # The edited core cannot replace its published version. UI must still be able
    # to ship against the original core while the checkout has different bytes.
    with (core / "src/root.zig").open("a") as source:
        source.write("\npub const release_fixture_new_core = true;\n")
    commit(repo, "Edit the core source without bumping its version")
    registry.expect_failure("chasen-core", "already published with different contents")

    set_version(ui, "0.2.1")
    with (ui / "src/root.zig").open("a") as source:
        source.write('\npub const release_fixture_text = "OK";\n')
    commit(repo, "Release the UI independently against core 0.2.0")
    archives["chasen-ui"] = "chasen-ui-0.2.1.tar.gz"
    registry.publish([archives["chasen-ui"]], packages=["chasen-ui"])

    set_version(core, "0.2.1")
    commit(repo, "Release the edited core independently")
    registry.publish(["chasen-core-0.2.1.tar.gz"], packages=["chasen-core"])

    set_version(repo, "0.2.1")
    update_pins(repo, {"chasen": {"chasen-ui": "0.2.1"}})
    commit(repo, "Upgrade just the umbrella UI dependency")
    subprocess.run(["git", "tag", "chasen-v0.2.1"], cwd=repo, check=True)

    set_version(repo, "0.2.2")
    update_pins(repo, {"chasen": {"chasen-core": "0.2.1"}})
    commit(repo, "Try to upgrade core before UI and graphics support it")
    archives["chasen"] = "chasen-0.2.1.tar.gz"
    registry.publish([archives["chasen"]], packages=["chasen"], ref="chasen-v0.2.1")
    with tarfile.open(registry.published / archives["chasen"]) as archive:
        readme = archive.extractfile("README.md").read().decode()
    guides = [("chasen-core", BASELINE, "RUNTIME"), ("chasen-ui", "0.2.1", "COMPONENTS")]
    for package, version, guide in guides:
        tag = f"{package}-v{version}"
        link = f"https://github.com/hiroaqii/chasen/blob/{tag}/packages/{package}/docs/{guide}.md"
        if f"]({link})" not in readme:
            raise AssertionError(f"missing pinned guide in {archives['chasen']}: {link}")
    registry.expect_failure("chasen", "must use the same chasen-core as the umbrella")
    registry.check_published_bytes()
    return archives


def adopt_new_core(registry, previous):
    repo = registry.repo
    set_version(repo / "packages/chasen-graphics", "0.2.1")
    set_version(repo / "packages/chasen-ui", "0.2.2")
    update_pins(repo, {
        "chasen-graphics": {"chasen-core": "0.2.1"},
        "chasen-ui": {"chasen-core": "0.2.1", "chasen-graphics": "0.2.1"},
        "chasen": {"chasen-ui": "0.2.2", "chasen-graphics": "0.2.1"},
    })
    commit(repo, "Adopt core 0.2.1 across the umbrella and its active adapters")
    archives = {
        **previous,
        "chasen": "chasen-0.2.2.tar.gz",
        "chasen-ui": "chasen-ui-0.2.2.tar.gz",
        "chasen-core": "chasen-core-0.2.1.tar.gz",
        "chasen-graphics": "chasen-graphics-0.2.1.tar.gz",
    }
    packages = ["chasen", "chasen-ui", "chasen-graphics"]
    registry.publish([archives[name] for name in packages], packages=packages)
    registry.check_published_bytes()
    return archives


def check_upgrade_consumer(work, server, base, archives, *, name, new_core):
    cache = work / "consumer-cache"
    # Preserve Zig's compiler and third-party downloads between consumers.
    # Each fresh project must fetch its entire Chasen graph from the registry.
    for cached in (cache / "p").glob("chasen*.tar.gz"):
        cached.unlink()
    env = {**os.environ, "ZIG_GLOBAL_CACHE_DIR": str(cache)}
    env.pop("ZIG_LOCAL_PKG_DIR", None)
    env.pop("ZIG_LOCAL_CACHE_DIR", None)
    server.requested.clear()
    checks = f"const expect_new_core = {str(new_core).lower()};\n    " + """const ui = @import("chasen_ui");
    if (pkg.ui.Label != ui.Label) @compileError("umbrella and standalone UI differ");
    if (@hasDecl(pkg.core, "release_fixture_new_core") != expect_new_core)
        @compileError("unexpected core version");
    var screen: pkg.testing.TestSurface = undefined;
    try screen.initWithAllocator(8, 1, @import("std").heap.page_allocator);
    defer screen.deinit();
    const label = ui.Label.init(.{ .text = ui.release_fixture_text });
    label.view(&screen.surface, .{});
    try screen.expectCellText(.{ .col = 0, .row = 0 }, "O");
    try screen.expectCellText(.{ .col = 1, .row = 0 }, "K");"""
    SMOKE["check_consumer"](name, ["chasen", "chasen-ui"], archives, base, work, env, checks)
    expected = set(archives.values())
    if server.requested != expected:
        raise AssertionError(f"expected consumer to fetch {expected}, fetched {server.requested}")
    print(f"{name}: rendered a standalone UI label using {archives['chasen-core']}", flush=True)


def main():
    with tempfile.TemporaryDirectory(prefix="chasen-upgrades-") as temporary:
        work = Path(temporary)
        repo = work / "repo"
        create_fixture(repo)
        published = work / "published"
        with serve_archives(published) as (server, base):
            registry = Registry(repo, published, base)
            archives = publish_upgrades(registry)
            check_upgrade_consumer(work, server, base, archives, name="ui-upgrade", new_core=False)
            archives = adopt_new_core(registry, archives)
            check_upgrade_consumer(work, server, base, archives, name="core-upgrade", new_core=True)


if __name__ == "__main__":
    main()
