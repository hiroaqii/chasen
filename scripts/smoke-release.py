#!/usr/bin/env python3
"""Fetch and compile each release archive from an isolated consumer project."""

import functools
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import threading

ROOT = Path(__file__).resolve().parents[1]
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


class ArchiveServer(SimpleHTTPRequestHandler):
    def do_GET(self):
        self.server.requested.add(self.path.lstrip("/"))
        super().do_GET()

    def log_message(self, fmt, *args):
        pass


def check_consumer(name, direct, archives, base, work, env, checks):
    consumer = work / name
    consumer.mkdir()
    subprocess.run(["zig", "init", "--minimal"], cwd=consumer, env=env, check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    imports = []
    for dep in direct:
        subprocess.run(["zig", "fetch", "--save", base + "/" + archives[dep]],
                       cwd=consumer, env=env, check=True, stdout=subprocess.DEVNULL)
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
        releases = work / "releases"
        handler = functools.partial(ArchiveServer, directory=str(releases))
        with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            base = f"http://127.0.0.1:{server.server_port}"
            subprocess.run([sys.executable, str(ROOT / "scripts/package-release.py"),
                            "--output", str(releases), "--url-template",
                            base + "/{name}-{version}.tar.gz"], check=True)
            archives = {}
            for path in releases.glob("*.tar.gz"):
                name = re.split(r"-(?=[0-9])", path.name, maxsplit=1)[0]
                archives[name] = path.name
            if archives.keys() != CASES.keys():
                raise RuntimeError(f"unexpected release assets: {archives}")

            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            cache = work / "cache"
            env = {**os.environ, "ZIG_GLOBAL_CACHE_DIR": str(cache)}
            env.pop("ZIG_LOCAL_CACHE_DIR", None)
            env.pop("ZIG_LOCAL_PKG_DIR", None)
            try:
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
                mixed = ["chasen", "chasen-core", "chasen-ui", "chasen-graphics"]
                checks = """const ui = @import("chasen_ui");
    const core = @import("chasen_core");
    const graphics = @import("chasen_graphics");
    if (pkg.Surface != core.Surface or pkg.ui.Label != ui.Label or
        pkg.graphics.pixel.Pixel != graphics.pixel.Pixel) @compileError("split module identity");
    var screen: pkg.testing.TestSurface = undefined;
    try screen.initWithAllocator(8, 1, @import("std").heap.page_allocator);
    defer screen.deinit();
    const label = ui.Label.init(.{ .text = "OK" });
    label.view(&screen.surface, .{});
    try screen.expectCellText(0, 0, "O");"""
                check_consumer("mixed", mixed, archives, base, work, env, checks)
                print("mixed: rendered a standalone UI label on the umbrella Surface", flush=True)
            finally:
                server.shutdown()
                thread.join()


if __name__ == "__main__":
    main()
