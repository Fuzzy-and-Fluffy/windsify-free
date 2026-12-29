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


def uuid_offset(data, start, size):
    count, commands = struct.unpack_from("<II", data, start + 16)
    cursor = start + 32
    end = cursor + commands
    require(end <= start + size, "Invalid load command area")
    offsets = []
    for _ in range(count):
        require(cursor + 8 <= end, "Truncated load command")
        command, width = struct.unpack_from("<II", data, cursor)
        require(width >= 8 and cursor + width <= end, "Invalid load command")
        if command == 0x1B:  # LC_UUID
            require(width == 24, "Invalid LC_UUID size")
            offsets.append(cursor + 8)
        cursor += width
    require(cursor == end and len(offsets) == 1, "Expected exactly one LC_UUID per slice")
    return offsets[0]


def check_universal_layout(binary):
    # codesign_allocate rewrites the universal container, including padding
    # between slices. Reject hidden data there before normalizing signatures.
    data = binary.read_bytes()
    magic, count = struct.unpack_from(">II", data)
    require((magic, count) == (0xCAFEBABE, 2), "Unexpected universal header")
    end = 8 + count * 20
    for index in range(count):
        cpu, subtype, start, size, alignment = struct.unpack_from(">IIIII", data, 8 + index * 20)
        require(size >= 32 and start + size <= len(data) and
                (cpu, subtype) == struct.unpack_from("<II", data, start + 4) and
                (cpu, alignment) in ((0x1000007, 12), (0x1000007, 14), (0x100000C, 14)),
                "Invalid universal slice")
        uuid_offset(data, start, size)
        boundary = 1 << alignment
        require(start == (end + boundary - 1) // boundary * boundary and not any(data[end:start]),
                "Changed executable padding")
        end = start + size
    require(end == len(data), "Changed executable length")
    return data


def check_signature_space(reference, candidate):
    # codesign adds one load command in previously empty header padding and
    # appends a 16-byte-aligned signature. Check bytes the tools may overwrite.
    for index in range(2):
        offset = 8 + index * 20
        cpu, subtype, start, size, _ = struct.unpack_from(">IIIII", reference, offset)
        other, sub, pos, length, _ = struct.unpack_from(">IIIII", candidate, offset)
        require((cpu, subtype) == (other, sub), "Changed executable architecture")
        count, commands = struct.unpack_from("<II", reference, start + 16)
        end = 32 + commands
        require(end + 16 <= size and length >= size, "Changed executable length")
        if size == length:
            require(reference[start:start+size] == candidate[pos:pos+length], "Changed executable")
            continue
        # Compare the full original payload, including trailing zeros that
        # removing a signature might otherwise trim.
        require(reference[start+end+16:start+size] == candidate[pos+end+16:pos+size],
                "Changed executable content")
        require(not any(reference[start+end:start+end+16]) and
                struct.unpack_from("<II", candidate, pos + 16) == (count + 1, commands + 16),
                "Changed executable header")
        code, width, sig, span = struct.unpack_from("<IIII", candidate, pos + end)
        require((code, width) == (0x1D, 16) and sig == ((size + 15) & ~15) and
                sig + span == length and span > 0 and not any(candidate[pos+size:pos+sig]),
                "Changed executable signature space")

        # The signature extends the last segment. Its file size must cover
        # the slice exactly and its VM size must be a normal page rounding.
        cursor = start + 32
        for _ in range(count):
            command, width = struct.unpack_from("<II", reference, cursor)
            require(width >= 8 and cursor + width <= start + end, "Invalid load command")
            if command == 0x19 and reference[cursor+8:cursor+24].rstrip(b"\0") == b"__LINKEDIT":
                vm, fileoff, filesize = struct.unpack_from("<QQQ", candidate, pos + cursor - start + 32)
                pages = (4096, 16384) if cpu == 0x1000007 else (16384,)
                require(fileoff + filesize == length and
                        any(vm == (filesize + page - 1) // page * page for page in pages),
                        "Changed executable link edit size")
                break
            cursor += width
        else:
            raise ValueError("Missing link edit segment")


def normalized(binary, folder):
    # Signing may repack the universal file with 16 KiB alignment on both
    # architectures. Validate the original padding first, then repack copies.
    aligned, padded, stripped = folder / "aligned", folder / "padded", folder / "stripped"
    subprocess.run(["lipo", binary, "-create", "-segalign", "x86_64", "4000",
                    "-segalign", "arm64", "4000", "-output", aligned], check=True)
    # Grow past the signed __LINKEDIT allocation. Removing a signature does
    # not shrink an existing larger vmsize on every toolchain.
    subprocess.run(["xcrun", "codesign_allocate", "-i", aligned, "-a", "arm64", "65536",
                    "-a", "x86_64", "65536", "-o", padded], check=True)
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
    check_signature_space(check_universal_layout(reference / BINARY),
                          check_universal_layout(candidate / BINARY))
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
