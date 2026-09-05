#!/usr/bin/env python3
import argparse
import ctypes
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile

RENAME_SWAP = 0x00000002
RENAME_EXCL = 0x00000004


def validate_app(bundle):
    if bundle.is_symlink() or not bundle.is_dir() or bundle.suffix != ".app":
        raise ValueError(f"Expected an app bundle: {bundle}")
    with (bundle / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    executable = info.get("CFBundleExecutable")
    if (
        info.get("CFBundlePackageType") != "APPL"
        or not isinstance(executable, str)
        or not executable
        or executable in (".", "..")
        or Path(executable).name != executable
    ):
        raise ValueError(f"Invalid app bundle metadata: {bundle}")
    binary = bundle / "Contents/MacOS" / executable
    if not binary.is_file() or not os.access(binary, os.X_OK):
        raise ValueError(f"Missing executable app binary: {binary}")


def rename_bundle(staged, destination):
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    flags = RENAME_SWAP if destination.exists() else RENAME_EXCL
    if rename(os.fsencode(staged), os.fsencode(destination), flags) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), str(destination))


def install_app(source, destination):
    source = Path(source).absolute()
    destination = Path(destination).absolute()
    validate_app(source)
    if source.name != destination.name:
        raise ValueError("Source and destination app names must match")
    with tempfile.TemporaryDirectory(
        prefix=f".{destination.name}.stage-", dir=destination.parent
    ) as staging:
        staged = Path(staging) / destination.name
        subprocess.run(["/usr/bin/ditto", str(source), str(staged)], check=True)
        validate_app(staged)
        if destination.is_symlink() or (destination.exists() and not destination.is_dir()):
            raise ValueError(f"Refusing to replace unexpected destination: {destination}")
        rename_bundle(staged, destination)


def main():
    parser = argparse.ArgumentParser(description="Atomically install a validated app bundle")
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    try:
        install_app(args.source, args.destination)
    except (OSError, ValueError, plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        parser.exit(1, f"App installation failed: {error}\n")


if __name__ == "__main__":
    main()
