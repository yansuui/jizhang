"""Verify both IPA files in a Jizhang-ios Actions ZIP or an extracted directory.

Use the commit, run ID and build number from GitHub, independently of the
download. This checks package consistency, not device signing or test results.
"""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import struct
import tempfile
from xml.parsers.expat import ExpatError
import zipfile
import zlib


APP = "Payload/Jizhang.app"
WIDGET = APP + "/PlugIns/JizhangWidgets.appex"
BUNDLE_ID = "com.yansuu1.jizhang.ios"
EXTENSION_POINT = "com.apple.widgetkit-extension"
ARM64_HEADER = struct.pack("<II", 0xFEEDFACF, 0x0100000C)  # MH_MAGIC_64, CPU_TYPE_ARM64
PACKAGES = (("Jizhang-unsigned.ipa", False), ("widgets/Jizhang-widgets.ipa", True))


def sha256(source):
    digest = hashlib.sha256()
    for chunk in iter(lambda: source.read(1024 * 1024), b""):
        digest.update(chunk)
    return digest.hexdigest()


def check_fields(data, expected, location):
    if not isinstance(data, dict):
        raise ValueError(f"{location}: expected a dictionary")
    for key, value in expected.items():
        if data.get(key) != value:
            raise ValueError(f"{location}: unexpected or missing {key}")


def verify_package(path, metadata, *, widgets):
    with path.open("rb") as source:
        checksum = sha256(source)
        manifest = path.with_name("SHA256SUMS.txt").read_text(encoding="utf-8-sig").strip()
        if not re.fullmatch(r"(?i:" + checksum + r")[ \t]+\*?" + re.escape(path.name), manifest):
            raise ValueError(f"{path.name}: SHA-256 or manifest filename mismatch")

        with zipfile.ZipFile(source) as archive:
            names = archive.namelist()
            if len(names) != len(set(names)) or archive.testzip() is not None:
                raise ValueError(f"{path.name}: duplicate or corrupt ZIP entry")
            for folder, executable, bundle, kind in [
                (APP, "Jizhang", BUNDLE_ID, "APPL"),
                (WIDGET, "JizhangWidgets", BUNDLE_ID + ".widgets", "XPC!"),
            ]:
                label = f"{path.name}/{executable}"
                info = plistlib.loads(archive.read(folder + "/Info.plist"))
                check_fields(info, {
                    "CFBundleExecutable": executable,
                    "CFBundleIdentifier": bundle,
                    "CFBundlePackageType": kind,
                    "CFBundleVersion": metadata["build"],
                    "CFBundleShortVersionString": metadata["version"],
                    "CFBundleSupportedPlatforms": ["iPhoneOS"],
                    "MinimumOSVersion": metadata["minimumOS"],
                }, label)
                if folder == WIDGET:
                    check_fields(info.get("NSExtension"), {"NSExtensionPointIdentifier": EXTENSION_POINT}, label)
                with archive.open(folder + "/" + executable) as binary:
                    if binary.read(len(ARM64_HEADER)) != ARM64_HEADER:
                        raise ValueError(f"{label}: expected an arm64 Mach-O executable")
                # CI adds ad-hoc signature resources only to the App Groups variant.
                if (folder + "/_CodeSignature/CodeResources" in names) != widgets:
                    raise ValueError(f"{label}: unexpected signing layout")
    return checksum


def verify_artifact(path, commit, run_id, build, *, archive_sha256=None):
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("Supply the full Git commit SHA")
    if path.is_dir():
        if archive_sha256 is not None:
            raise ValueError("Cannot verify the archive SHA-256 of an extracted directory")
        return verify_directory(path, commit, run_id, build)

    if not archive_sha256:
        raise ValueError("Supply GitHub's archive SHA-256 using --archive-sha256")
    with path.open("rb") as source:
        checksum = sha256(source)
        if archive_sha256.lower() not in (checksum, "sha256:" + checksum):
            raise ValueError("Actions archive SHA-256 mismatch")
        with zipfile.ZipFile(source) as archive, tempfile.TemporaryDirectory() as directory:
            names = archive.namelist()
            if len(names) != len(set(names)):
                raise ValueError("Actions archive contains duplicate ZIP entries")
            # Extract only these fixed paths. Full test runs also contain screenshots.
            archive.extract("build-metadata.json", directory)
            for name, _ in PACKAGES:
                archive.extract(name, directory)
                archive.extract(Path(name).with_name("SHA256SUMS.txt").as_posix(), directory)
            return verify_directory(Path(directory), commit, run_id, build)


def verify_directory(directory, commit, run_id, build):
    metadata = json.loads((directory / "build-metadata.json").read_text(encoding="utf-8-sig"))
    check_fields(metadata, {
        "commit": commit, "runId": str(run_id), "build": str(build), "bundleId": BUNDLE_ID,
    }, "build-metadata.json")
    check_fields(metadata.get("widget"), {
        "build": str(build), "bundleId": BUNDLE_ID + ".widgets", "extensionPoint": EXTENSION_POINT,
    }, "build-metadata.json/widget")
    for key in ("version", "minimumOS"):
        if not isinstance(metadata.get(key), str) or not metadata[key]:
            raise ValueError(f"build-metadata.json: missing {key}")
    return {
        name: verify_package(directory / name, metadata, widgets=widgets)
        for name, widgets in PACKAGES
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifact", type=Path, help="Actions ZIP or previously extracted directory")
    parser.add_argument("--archive-sha256", help="GitHub artifact digest, required for ZIP input")
    parser.add_argument("--commit", required=True)
    parser.add_argument("--run-id", type=int, required=True)
    parser.add_argument("--build", type=int, required=True)
    args = parser.parse_args()
    try:
        checksums = verify_artifact(args.artifact, args.commit, args.run_id, args.build,
                                    archive_sha256=args.archive_sha256)
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, zlib.error,
            plistlib.InvalidFileException, ExpatError) as error:
        parser.exit(1, f"IPA verification failed: {error}\n")
    for name, checksum in checksums.items():
        print(f"{checksum}  {name}")


if __name__ == "__main__":
    main()
