#!/usr/bin/env python3
"""Verify the public build and compare a mounted Free app without running it."""
import argparse
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import struct
import subprocess
import tempfile
from zipfile import ZipFile

URL = "https://github.com/Fuzzy-and-Fluffy/windsify-free"
REPO = URL.split("github.com/")[1]
WORKFLOW = f"{REPO}/.github/workflows/free-release.yml"
APP = "Windsify Mac.app"
BINARY = Path("Contents/MacOS/WindsifyMac")
SIGNATURE = Path("Contents/_CodeSignature")
SEAL = SIGNATURE / "CodeResources"
TICKET = Path("Contents/CodeResources")
TEAM = "2KRCQ234QD"
IDENTIFIER = "app.windsify.mac"
# Apple Developer ID intermediate and Application leaf certificate markers.
REQUIREMENT = (
    '=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists '
    'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists '
    f'and certificate leaf[subject.OU] = "{TEAM}" and identifier "{IDENTIFIER}"'
)
MACH_HEADERS = {bytes.fromhex(value) for value in (
    "feedface", "feedfacf", "cafebabe", "cafebabf",
    "cefaedfe", "cffaedfe", "bebafeca", "bfbafeca",
)}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def version_for(tag, commit):
    require(re.fullmatch(r"free-v[0-9]+\.[0-9]+\.[0-9]+", tag), "Expected free-vX.Y.Z")
    require(re.fullmatch("[0-9a-f]{40}", commit), "Expected the reviewed full commit SHA")
    return tag[len("free-v"):]


def inventory(app):
    require(app.name == APP and app.is_dir() and not app.is_symlink(), f"Expected {APP}")
    items = {}

    def visit(item):
        mode = item.lstat().st_mode
        require(stat.S_ISREG(mode) or stat.S_ISDIR(mode), f"Unexpected link or file: {item}")
        # macOS adds per-machine provenance even to freshly extracted files.
        attrs = subprocess.check_output(["/usr/bin/xattr", "-s", item])
        require(attrs in (b"", b"com.apple.provenance\n"), f"Unexpected extended attribute: {item}")
        relative = item.relative_to(app)
        items[relative] = (stat.S_IFMT(mode), stat.S_IMODE(mode))
        if stat.S_ISDIR(mode):
            for child in item.iterdir():
                visit(child)
        elif relative != BINARY:
            # Free has a single executable. Do not allow nested code even
            # when it occurs in both the attested bundle and the signed copy.
            with item.open("rb") as stream:
                require(not mode & 0o111 and stream.read(4) not in MACH_HEADERS,
                        f"Nested code in Free app: {relative}")

    visit(app)
    require(BINARY in items and os.access(app / BINARY, os.X_OK), "Missing executable")
    archs = subprocess.check_output(["lipo", "-archs", app / BINARY], text=True).split()
    require(sorted(archs) == ["arm64", "x86_64"], f"Wrong architectures: {archs}")
    return items


def verified_app(archive, tag, commit, destination):
    version = version_for(tag, commit)
    subprocess.run([
        "gh", "attestation", "verify", archive, "--repo", REPO,
        "--signer-workflow", WORKFLOW, "--signer-digest", commit,
        "--source-ref", f"refs/tags/{tag}", "--source-digest", commit,
        "--deny-self-hosted-runners",
    ], check=True)
    # The unsigned archive has one bundle, no symlinks or AppleDouble entries.
    destination.mkdir()
    with ZipFile(archive) as source:
        for entry in source.infolist():
            parts = entry.filename.rstrip("/").split("/")
            require(parts[0] == APP and not {"", ".", ".."}.intersection(parts),
                    f"Unexpected archive path: {entry.filename}")
            path = destination.joinpath(*parts)
            mode = entry.external_attr >> 16
            if entry.is_dir():
                require(stat.S_ISDIR(mode) and not mode & 0o7000, f"Invalid directory: {path}")
                path.mkdir()
                path.chmod(mode & 0o777)
            else:
                require(stat.S_ISREG(mode) and not mode & 0o7000, f"Invalid file: {path}")
                with source.open(entry) as data, path.open("xb") as output:
                    shutil.copyfileobj(data, output)
                path.chmod(mode & 0o777)
    app = destination / APP
    files = inventory(app)
    require(not {SIGNATURE, TICKET, Path("Contents/Frameworks")}.intersection(files),
            "Unexpected signature, ticket or framework in Free build")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == IDENTIFIER and
            info["CFBundleExecutable"] == BINARY.name and
            info["CFBundleShortVersionString"] == version and "SUFeedURL" not in info,
            "Unexpected app identity, version or updater")
    commands = subprocess.check_output(["otool", "-arch", "all", "-l", app / BINARY])
    require(b"LC_CODE_SIGNATURE" not in commands, "Expected an unsigned executable")
    check_universal_layout(app / BINARY)
    return app


def check_universal_layout(binary):
    # codesign_allocate rewrites the universal container, including padding
    # between slices. Reject hidden data there before normalizing signatures.
    data = binary.read_bytes()
    magic, count = struct.unpack_from(">II", data)
    require((magic, count) == (0xCAFEBABE, 2), "Unexpected universal header")
    end = 8 + count * 20
    for index in range(count):
        _, _, start, size, alignment = struct.unpack_from(">IIIII", data, 8 + index * 20)
        require(alignment <= 30 and size > 0 and start + size <= len(data),
                "Invalid universal slice")
        boundary = 1 << alignment
        require(start == (end + boundary - 1) // boundary * boundary and not any(data[end:start]),
                "Changed executable padding")
        end = start + size
    require(end == len(data), "Changed executable length")


def normalized(binary, folder):
    check_universal_layout(binary)
    # Give both Mach-O files the same signature space and then remove it.
    # This accounts for load-command and __LINKEDIT padding on unsigned slices.
    # No signing key is needed. Neither input is modified.
    padded, stripped = folder / "padded", folder / "stripped"
    subprocess.run(["xcrun", "codesign_allocate", "-i", binary, "-a", "arm64", "32768",
                    "-a", "x86_64", "32768", "-o", padded], check=True)
    subprocess.run(["xcrun", "codesign_allocate", "-i", padded, "-r", "-o", stripped],
                   check=True)
    return stripped.read_bytes()


def compare(reference, candidate):
    expected = inventory(reference)
    actual = inventory(candidate)
    for item in (SIGNATURE, SEAL, TICKET):
        actual.pop(item, None)
    require(expected == actual, "Different bundle paths, file types or permissions")
    for item, (kind, _) in expected.items():
        if kind == stat.S_IFREG and item != BINARY:
            require((reference / item).read_bytes() == (candidate / item).read_bytes(),
                    f"Changed resource: {item}")
    with tempfile.TemporaryDirectory() as left, tempfile.TemporaryDirectory() as right:
        require(normalized(reference / BINARY, Path(left)) ==
                normalized(candidate / BINARY, Path(right)), "Changed executable")
    print("Free app matches the attested build apart from signing and notarization.")


def verify_signature(candidate):
    subprocess.run(["codesign", "--verify", "--all-architectures", "--deep", "--strict",
                    "-R", REQUIREMENT, candidate], check=True)
    # Display defaults to the host slice, unlike signature verification.
    for arch in ("arm64", "x86_64"):
        display = ["codesign", "--display", "--architecture", arch]
        details = subprocess.run([*display, "--verbose=4", candidate], check=True,
                                 capture_output=True, text=True).stderr.splitlines()
        require("Signature=adhoc" not in details and
                any(re.fullmatch(r"Signature size=[1-9][0-9]*", s) for s in details),
                f"Expected a certificate signature on {arch}")
        require(f"TeamIdentifier={TEAM}" in details, f"Unexpected signing team on {arch}")
        require(f"Identifier={IDENTIFIER}" in details, f"Unexpected signing identifier on {arch}")
        require(any(s.startswith("CodeDirectory ") and "flags=0x10000(runtime)" in s.split()
                    for s in details), f"Expected hardened runtime on {arch}")
        # The unsigned Free build has no entitlement payload. Neither encoding
        # may add permissions when the release is signed.
        for encoding in ("--xml", "--der"):
            result = subprocess.run([*display, encoding, "--entitlements", "-", candidate],
                                    capture_output=True, check=True)
            require(result.stdout == b"", f"Unexpected {encoding} entitlements on {arch}")


def verify_signed(reference, candidate):
    verify_signature(candidate)
    subprocess.run(["xcrun", "stapler", "validate", candidate], check=True)
    subprocess.run(["spctl", "--assess", "--type", "execute", candidate], check=True)
    compare(reference, candidate)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tag")
    parser.add_argument("commit")
    parser.add_argument("archive", type=Path)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        original = verified_app(args.archive, args.tag, args.commit, Path(temp) / "original")
        verify_signed(original, args.app)
