"""Releases on GitHub: find, download, check and lay them out for a host.

Every file is checked twice here before a host sees it: against the SHA-256
that GitHub publishes for it, and, for the repositories of these dotfiles,
against the signed statement of the workflow that built it. Builds that these
dotfiles pin must have the pinned checksum instead. The host checks the sums
again. A program whose file lacks a check is not sent.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import tarfile
import tempfile
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .declared import Pinned
from .run import CommandError, capture, text

# Repositories whose releases must carry a signed statement of their build, and
# the repository with the workflows that may sign it.
OWN = "cgraf78/"
SIGNER = "cgraf78/actions"

# How release files name a system. shdeps picks the best of them on the host,
# so all that can run there are sent; these rules follow its own.
LINUX = ("linux", "manylinux", "musllinux", "alpine", "arch", "centos", "debian", "fedora")
LINUX += ("rhel", "ubuntu", "linux64")
MACHINES = {
    "x86_64": ("x86_64", "amd64", "x64", "x86-64", "linux64"),
    "aarch64": ("aarch64", "arm64"),
}
OTHER_SYSTEMS = ("android", "darwin", "macos", "apple", "windows", "freebsd", "netbsd", "openbsd")
# Packages, signatures and reports, which shdeps does not install.
NOT_PROGRAMS = re.compile(
    r"\.(?:sha\d*(?:sums?)?|md5(?:sum)?|sign?|asc|minisig|txt|jsonl?|xml|zsync|sigstore|proof|sbom"
    r"|spdx|attestation|cosign|in-?toto|dsse|b3|pem|cert?|crt|key|pub|manifest|bsdiff|diff|patch|dmg"
    r"|pkg(?:\.tar\.\w+)?|apk|deb|rpm|msi|appimage|flatpak|mcpb|nupkg|whl|snap|vsix"
    r"|artifactbundle|7z|rar|exe)$"
)
CHECKSUMS = re.compile(
    r"(?:.*[._-])?(?:sha(?:256|512)[._-]?sums?|shasums(?:256|512)|checksums?)(?:\.txt)?"
)


class Unusable(Exception):
    """A release that cannot be sent, with the reason for the user."""


class NoRelease(Unusable):
    """The repository has never had one."""


@dataclass(frozen=True)
class Asset:
    """A file of a release."""

    name: str
    url: str
    size: int
    sha256: str


@dataclass(frozen=True)
class Release:
    """A release, and GitHub's own description of it."""

    repo: str
    tag: str
    assets: tuple[Asset, ...]
    raw: dict[str, Any]


def _has(name: str, words: Iterable[str]) -> bool:
    """Return whether one of the words stands in a file name on its own."""
    return any(re.search(rf"(?<![a-z0-9]){re.escape(w)}(?![a-z0-9])", name) for w in words) or (
        "manylinux" in words and re.search(r"(?:many|musl)linux\d*", name) is not None
    )


def is_checksum(name: str) -> bool:
    """Return whether a file lists checksums, for one file or for a release."""
    return bool(CHECKSUMS.fullmatch(name.lower()) or re.search(r"\.sha(?:256|512)(?:sum)?$", name))


def for_machine(assets: Iterable[Asset], machine: str) -> list[Asset]:
    """Return the files that can run on Linux with this processor."""
    words = MACHINES.get(machine, ())
    found = []
    for asset in assets:
        name = asset.name.lower()
        if NOT_PROGRAMS.search(name) or CHECKSUMS.fullmatch(name) or _has(name, OTHER_SYSTEMS):
            continue
        if _has(name, LINUX) and _has(name, words):
            found.append(asset)
    return found


def checksums_for(assets: Iterable[Asset], chosen: Iterable[Asset]) -> list[Asset]:
    """Return the release's own checksum files that cover the chosen files."""
    siblings = {
        f"{asset.name.lower()}{end}"
        for asset in chosen
        for end in (".sha256", ".sha256sum", ".sha512", ".sha512sum")
    }
    return [
        asset
        for asset in assets
        if asset.name.lower() in siblings or CHECKSUMS.fullmatch(asset.name.lower())
    ]


def _release(repo: str, raw: Any) -> Release:
    """Check the parts of GitHub's answer that are used, and nothing else."""
    try:
        tag = raw["tag_name"]
        assets = []
        for entry in raw["assets"]:
            digest = entry.get("digest") or ""
            sha256 = digest[len("sha256:") :] if digest.startswith("sha256:") else ""
            assets.append(Asset(entry["name"], entry["url"], int(entry["size"]), sha256))
    except (KeyError, TypeError, ValueError) as error:
        raise Unusable("GitHub's answer about its release is not readable") from error
    # Both become parts of paths, here and on the host.
    for name in (tag, *(asset.name for asset in assets)):
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._+@~-]*", name):
            raise Unusable(f"its release has an unusual name: {name!r}")
    return Release(repo, tag, tuple(assets), raw)


class GitHub:
    """Release files, with a cache that holds only what passed its checks."""

    def __init__(self, cache: Path) -> None:
        self.cache = cache
        # Another default host in the user's settings must not answer for GitHub.
        self.env = {**os.environ, "GH_HOST": "github.com", "GH_PROMPT_DISABLED": "1"}

    def _api(self, path: str) -> Any:
        try:
            return json.loads(capture(["gh", "api", path], self.env, 60))
        except CommandError as error:
            raise Unusable(f"GitHub did not answer: {error}") from error
        except ValueError as error:
            raise Unusable("GitHub's answer is not readable") from error

    def latest(self, repo: str) -> Release:
        """Return the newest finished release, the one that shdeps would take."""
        for raw in self._api(f"repos/{repo}/releases?per_page=100"):
            if isinstance(raw, dict) and not raw.get("draft") and not raw.get("prerelease"):
                return _release(repo, raw)
        raise NoRelease("it has no release")

    def tagged(self, repo: str, tag: str) -> Release:
        """Return the release with this tag."""
        return _release(repo, self._api(f"repos/{repo}/releases/tags/{tag}"))

    def fetch(self, release: Release, asset: Asset, expected: str = "") -> Path:
        """Return a checked copy of a file. `expected` is a checksum that must hold too."""
        if not re.fullmatch(r"[0-9a-f]{64}", asset.sha256):
            raise Unusable(f"GitHub has no checksum for {asset.name}")
        if expected and asset.sha256 != expected:
            raise Unusable(f"{asset.name} is not the pinned file")
        target = self.cache / asset.sha256 / asset.name
        if not target.exists() or digest(target) != asset.sha256:
            self._download(asset, target)
        # Files that no run uses are removed after a while (see cli.py).
        os.utime(target.parent)
        # A checksum that is pinned in these dotfiles says more than a statement.
        if release.repo.startswith(OWN) and not expected and not is_checksum(asset.name):
            self._verify(release, target)
        return target

    def _download(self, asset: Asset, target: Path) -> None:
        target.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        path = asset.url.removeprefix("https://api.github.com/")
        if path == asset.url:
            raise Unusable(f"GitHub names an unexpected address for {asset.name}")
        try:
            data = capture(
                ["gh", "api", "-H", "Accept: application/octet-stream", path], self.env, 900
            )
        except CommandError as error:
            raise Unusable(f"{asset.name} could not be downloaded: {error}") from error
        if hashlib.sha256(data).hexdigest() != asset.sha256:
            raise Unusable(f"{asset.name} does not match GitHub's checksum")
        with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as part:
            part.write(data)
        os.replace(part.name, target)

    def _verify(self, release: Release, path: Path) -> None:
        # Apart from the files, whose names somebody else chooses.
        proofs = self.cache.parent / "verified"
        proof = proofs / f"{path.parent.name}.{release.repo.replace('/', '+')}"
        if proof.exists():
            os.utime(proof)
            return
        try:
            text(
                [
                    *("gh", "attestation", "verify", str(path)),
                    *("--repo", release.repo, "--signer-repo", SIGNER),
                ],
                self.env,
                120,
            )
        except CommandError as error:
            raise Unusable(f"{path.name} has no valid build statement: {error}") from error
        # The file's checksum is in the name, so this cannot vouch for another.
        proofs.mkdir(parents=True, exist_ok=True, mode=0o700)
        proof.touch()


def digest(path: Path) -> str:
    """Return the SHA-256 of a file."""
    with path.open("rb") as stream:
        value = hashlib.sha256()
        while block := stream.read(1 << 20):
            value.update(block)
    return value.hexdigest()


@dataclass(frozen=True)
class Files:
    """The checked files of one release."""

    release: Release
    paths: tuple[Path, ...]

    @property
    def size(self) -> int:
        """Return the bytes that travel."""
        return sum(path.stat().st_size for path in self.paths)


def collect(github: GitHub, release: Release, machine: str) -> Files:
    """Download and check everything of a release that a host can need."""
    chosen = for_machine(release.assets, machine)
    if not chosen:
        raise Unusable("its release has no build for this system")
    wanted = [*chosen, *checksums_for(release.assets, chosen)]
    return Files(release, tuple(github.fetch(release, asset) for asset in wanted))


def collect_pinned(github: GitHub, pinned: Pinned) -> Files:
    """Download and check a build that a hook installs by its exact checksum."""
    release = github.tagged(pinned.repo, pinned.tag)
    for asset in release.assets:
        if asset.name == pinned.asset:
            return Files(release, (github.fetch(release, asset, pinned.sha256),))
    raise Unusable(f"its release {pinned.tag} has no {pinned.asset}")


def member(files: Files, name: str) -> bytes | None:
    """Return a file from the first archive of a release that has it."""
    for path in files.paths:
        if path.name.endswith(".tar.gz"):
            with tarfile.open(path) as archive:
                for entry in archive:
                    if entry.isfile() and entry.name.removeprefix("./") == name:
                        stream = archive.extractfile(entry)
                        return stream.read() if stream else None
    return None


def lay_out(files: Iterable[Files], root: Path) -> None:
    """Write the folder that shdeps reads instead of GitHub (SHDEPS_RELEASE_DIR)."""
    root.mkdir(mode=0o700)
    sums = []
    for entry in files:
        base = root / entry.release.repo
        target = base / entry.release.tag
        target.mkdir(parents=True)
        listing = base / "releases.json"
        listing.write_text(json.dumps([entry.release.raw]), encoding="utf-8")
        for path in entry.paths:
            shutil.copyfile(path, target / path.name)
            # The folder in the cache has the checksum as its name. The copy is
            # what the host gets, so the copy is what has to have it.
            if digest(target / path.name) != path.parent.name:
                raise Unusable(f"{path.name} changed in the cache; run the command again")
        for path in [listing, *(target / path.name for path in entry.paths)]:
            sums.append(f"{digest(path)}  {path.relative_to(root).as_posix()}\n")
    (root / "SHA256SUMS").write_text("".join(sorted(sums, key=lambda s: s[66:])), encoding="utf-8")
