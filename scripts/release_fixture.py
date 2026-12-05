"""Git and HTTP fixtures shared by the release integration checks."""

from contextlib import contextmanager
import functools
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import subprocess
import threading

ROOT = Path(__file__).resolve().parents[1]
BASELINE = "0.2.0"


def set_version(package, version):
    manifest = package / "build.zig.zon"
    source, count = re.subn(
        r'(?m)^(\s*\.version\s*=\s*)"[^"]+"', lambda m: m[1] + json.dumps(version),
        manifest.read_text(),
    )
    if count != 1:
        raise ValueError(f"expected one version in {manifest}, found {count}")
    manifest.write_text(source)


def commit(repo, message):
    subprocess.run(
        ["git", "-c", "user.name=Release fixture", "-c", "user.email=fixture@example.invalid",
         "commit", "--quiet", "--no-gpg-sign", "--allow-empty", "-am", message],
        cwd=repo, check=True,
    )


def create_fixture(destination: Path) -> None:
    """Clone committed HEAD and simulate a first release of all packages at 0.2.0."""
    subprocess.run(
        ["git", "-c", "advice.detachedHead=false", "clone", "--quiet", "--depth=1", "--no-tags",
         ROOT.as_uri(), destination], check=True,
    )
    set_version(destination, BASELINE)
    for manifest in (destination / "packages").glob("*/build.zig.zon"):
        set_version(manifest.parent, BASELINE)
    pin_file = destination / "release-pins.json"
    pins = json.loads(pin_file.read_text())
    for dependencies in pins.values():
        for name in dependencies:
            dependencies[name] = BASELINE
    pin_file.write_text(json.dumps(pins, indent=2) + "\n")
    commit(destination, "Start the fixture with a common baseline release")


class ArchiveServer(SimpleHTTPRequestHandler):
    def do_GET(self):
        self.server.requested.add(self.path.lstrip("/"))
        super().do_GET()

    def log_message(self, fmt, *args):
        pass


@contextmanager
def serve_archives(directory):
    directory.mkdir(exist_ok=True)
    handler = functools.partial(ArchiveServer, directory=str(directory))
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        server.requested = set()
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield server, f"http://127.0.0.1:{server.server_port}"
        finally:
            server.shutdown()
            thread.join()
