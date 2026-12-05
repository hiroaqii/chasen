#!/usr/bin/env python3
"""Fetch and compile each release archive from an isolated consumer project."""

import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile

from release_fixture import create_fixture, serve_archives

# Expected *Chasen* packages fetched for each normal consumer import.
CASES = {
    "chasen-anim": ({"chasen-anim"}, "_ = pkg.FrameCounter;"),
    "chasen-graphics": ({"chasen-graphics"}, "_ = pkg.image.Dimensions;"),
    "chasen-core": ({"chasen-core"}, "_ = pkg.Surface;"),
    "chasen-ui": ({"chasen-ui", "chasen-core"}, "_ = pkg.TextInput;"),
    "chasen": (
        {"chasen", "chasen-core", "chasen-ui", "chasen-graphics", "chasen-anim"},
        """_ = pkg.Surface;
    _ = pkg.ui.TextInput;
    _ = pkg.anim.FrameCounter;
    _ = pkg.graphics.image.Dimensions;
    _ = pkg.graphics_chasen.pngPathLoader;
    if (pkg.Surface != pkg.core.Surface) @compileError("mismatched core types");""",
    ),
}


def init_project(directory, env):
    directory.mkdir()
    subprocess.run(["zig", "init", "--minimal"], cwd=directory, env=env, check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)


def fetch_dependency(directory, url, env):
    subprocess.run(["zig", "fetch", "--save", url], cwd=directory, env=env, check=True,
                   stdout=subprocess.DEVNULL)


def publish_widget(work, releases, ui_url, env):
    widget = work / "status_widget"
    init_project(widget, env)
    fetch_dependency(widget, ui_url, env)
    (widget / "build.zig").write_text('''const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const ui = b.dependency("chasen_ui", .{ .target = target, .optimize = optimize });
    const widget = b.addModule("status_widget", .{
        .root_source_file = b.path("root.zig"),
        .target = target,
        .optimize = optimize,
    });
    widget.addImport("chasen_ui", ui.module("chasen_ui"));
}
''')
    (widget / "root.zig").write_text('''const ui = @import("chasen_ui");

pub fn statusLabel(text: []const u8) ui.Label {
    return ui.Label.init(.{ .text = text });
}
''')
    archive = releases / "status_widget.tar.gz"
    with tarfile.open(archive, "w:gz") as tar:
        for name in ("build.zig", "build.zig.zon", "root.zig"):
            tar.add(widget / name, arcname=name)
    return archive.name


def check_consumer(name, direct, archives, base, work, env, checks):
    consumer = work / name
    init_project(consumer, env)
    imports = []
    for dep in direct:
        fetch_dependency(consumer, base + "/" + archives[dep], env)
        module = dep.replace("-", "_")
        imports.append(f'    mod.addImport("{module}", b.dependency("{module}", opts).module("{module}"));')
    module = direct[0].replace("-", "_")
    imports_source = "\n".join(imports)
    (consumer / "build.zig").write_text(f'''const std = @import("std");

pub fn build(b: *std.Build) void {{
    const target = b.standardTargetOptions(.{{}});
    const optimize = b.standardOptimizeOption(.{{}});
    const opts = .{{ .target = target, .optimize = optimize }};
    const mod = b.createModule(.{{
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = optimize,
    }});
{imports_source}
    b.installArtifact(b.addExecutable(.{{ .name = "consumer", .root_module = mod, .use_llvm = true }}));
}}
''')
    (consumer / "main.zig").write_text(
        f'const pkg = @import("{module}");\npub fn main() !void {{\n    {checks}\n}}\n'
    )
    subprocess.run(["zig", "build"], cwd=consumer, env=env, check=True)
    binary = "consumer.exe" if os.name == "nt" else "consumer"
    subprocess.run([consumer / "zig-out" / "bin" / binary], check=True)


def main():
    with tempfile.TemporaryDirectory(prefix="chasen-consumer-") as temporary:
        work = Path(temporary)
        source = work / "repo"
        create_fixture(source)
        releases = work / "releases"
        with serve_archives(releases) as (server, base):
            cache = work / "cache"
            env = {**os.environ, "ZIG_GLOBAL_CACHE_DIR": str(cache)}
            env.pop("ZIG_LOCAL_CACHE_DIR", None)
            env.pop("ZIG_LOCAL_PKG_DIR", None)
            subprocess.run([sys.executable, str(source / "scripts/package-release.py"),
                            "--output", str(releases), "--url-template",
                            base + "/{name}-{version}.tar.gz"], check=True)
            archives = {}
            for path in releases.glob("*.tar.gz"):
                name = re.split(r"-(?=[0-9])", path.name, maxsplit=1)[0]
                archives[name] = path.name
            if archives.keys() != CASES.keys():
                raise RuntimeError(f"unexpected release assets: {archives}")

            for name, (dependencies, checks) in CASES.items():
                # Keep compiler and third-party downloads between runs, but verify every
                # Chasen dependency actually arrives from this run's published archives.
                for cached in (cache / "p").glob("chasen*.tar.gz"):
                    cached.unlink()
                server.requested = set()
                check_consumer(name, [name], archives, base, work, env, checks)
                expected = {archives[dep] for dep in dependencies}
                if expected != server.requested:
                    raise RuntimeError(f"{name}: expected {expected}, fetched {server.requested}")
                print(f"{name}: built from {', '.join(sorted(dependencies))}", flush=True)
            # A third-party library may expose the standalone types while its client uses
            # the umbrella. Those types must stay interchangeable in the same executable.
            widget = publish_widget(work, releases, base + "/" + archives["chasen-ui"], env)
            mixed = ["chasen", "chasen-core", "chasen-ui", "chasen-graphics", "status_widget"]
            checks = """const ui = @import("chasen_ui");
    const core = @import("chasen_core");
    const graphics = @import("chasen_graphics");
    if (pkg.Surface != core.Surface or pkg.ui.Label != ui.Label or
        pkg.graphics.pixel.Pixel != graphics.pixel.Pixel) @compileError("split module identity");
    var screen: pkg.testing.TestSurface = undefined;
    try screen.initWithAllocator(8, 1, @import("std").heap.page_allocator);
    defer screen.deinit();
    const label: pkg.ui.Label = @import("status_widget").statusLabel("OK");
    label.view(&screen.surface, .{});
    try screen.expectCellText(0, 0, "O");
    try screen.expectCellText(1, 0, "K");"""
            check_consumer("mixed", mixed, {**archives, "status_widget": widget},
                           base, work, env, checks)
            print("mixed: rendered a third-party widget's label on the umbrella Surface", flush=True)


if __name__ == "__main__":
    main()
