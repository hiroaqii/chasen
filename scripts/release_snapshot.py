"""Export the source tree used to build release archives."""

from pathlib import Path
import subprocess
import tarfile
import tempfile


def export_snapshot(repo: Path, ref: str, destination: Path) -> None:
    """Extract the commit at ref into an existing, empty temporary directory."""
    if not destination.is_dir() or any(destination.iterdir()):
        raise ValueError(f"snapshot destination must be an empty directory: {destination}")

    revision = subprocess.run(
        ["git", "rev-parse", "--verify", "--quiet", "--end-of-options", f"{ref}^{{commit}}"],
        cwd=repo, capture_output=True, text=True,
    )
    if revision.returncode:
        detail = revision.stderr.strip() or "expected a commit, tag, or branch in this repository"
        raise ValueError(f"cannot resolve Git ref {ref!r}: {detail}")

    with tempfile.TemporaryFile() as stream:
        subprocess.run(
            ["git", "-c", "tar.umask=0022", "archive", "--format=tar", revision.stdout.strip()],
            cwd=repo, stdout=stream, check=True,
        )
        stream.seek(0)
        with tarfile.open(fileobj=stream, mode="r:") as archive:
            archive.extractall(destination, filter="data")
