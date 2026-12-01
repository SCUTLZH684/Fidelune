"""Decrypt and validate the encrypted owner QA artifact before copying an IPA."""

import argparse
import hashlib
import json
import plistlib
import re
import shutil
import struct
import subprocess
import tempfile
import zipfile
from pathlib import Path


IPA = "fidelune-p1t2-unsigned.ipa"
DSYM = "fidelune-p1t2-dsyms.zip"
APP = "Payload/Runner.app/"
FRAMEWORK = "Frameworks/Mpv.framework/Mpv"
FIXTURES = "Frameworks/App.framework/flutter_assets/fixtures/"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def verify_arm64(data):
    require(len(data) >= 32, "Incomplete Mach-O")
    magic, cpu = struct.unpack_from("<II", data)
    require(magic == 0xFEEDFACF and cpu == 0x0100000C, "Expected a thin arm64 Mach-O file")


def verify_ipa(ipa, manifest, version, framework_hash):
    with zipfile.ZipFile(ipa) as bundle:
        require(bundle.testzip() is None, "IPA ZIP CRC mismatch")
        info = plistlib.loads(bundle.read(APP + "Info.plist"))
        require(info["CFBundleIdentifier"] == "io.github.scutlzh684.fideluneP1t2", "Unexpected bundle identifier")
        require(info["CFBundleVersion"] == version, "Build number mismatch")
        require(info["MinimumOSVersion"] == "15.0", "Unexpected minimum OS")
        require("audio" in info.get("UIBackgroundModes", []), "Background audio missing")
        scene = info["UIApplicationSceneManifest"]["UISceneConfigurations"]
        require(scene["UIWindowSceneSessionRoleApplication"][0]["UISceneDelegateClassName"] == "Runner.SceneDelegate",
                "Scene delegate mismatch")
        require(APP + "embedded.mobileprovision" not in bundle.namelist(), "Unexpected embedded profile")
        require(not any("bass" in p.casefold() for p in bundle.namelist() if p.startswith(APP + "Frameworks/")),
                "A BASS framework is packaged")
        verify_arm64(bundle.read(APP + "Runner"))
        native = bundle.read(APP + FRAMEWORK)
        verify_arm64(native)
        require(sha(native) == framework_hash, "libmpv hash mismatch")
        require(json.loads(bundle.read(APP + FIXTURES + "manifest.json")) == manifest, "IPA fixture manifest mismatch")
        for name, entry in manifest["sources"].items():
            require(Path(name).name == name, "Invalid fixture path")
            data = bundle.read(APP + FIXTURES + name)
            require(len(data) == entry["bytes"] and sha(data) == entry["sha256"], f"Fixture mismatch: {name}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--archive-sha", required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--openssl", required=True, type=Path)
    parser.add_argument("--private-key", required=True, type=Path)
    parser.add_argument("--dest", required=True, type=Path)
    args = parser.parse_args()

    require(sha(args.archive.read_bytes()) == args.archive_sha.removeprefix("sha256:").lower(), "Artifact ZIP SHA-256 mismatch")
    require(not args.dest.exists(), "Choose a new output filename")
    work_root = args.archive.resolve().parent
    with zipfile.ZipFile(args.archive) as artifact, tempfile.TemporaryDirectory(dir=work_root) as scratch:
        work = Path(scratch)
        require(artifact.testzip() is None, "Artifact ZIP CRC mismatch")
        info = artifact.read("build-info.txt").decode()
        require(f"commit={args.commit}\n" in info, "Commit SHA mismatch")
        version = re.search(r"^build=release (\d+)$", info, re.MULTILINE).group(1)
        checksums = dict((path, digest) for digest, path in re.findall(r"^([0-9a-f]{64})\s+(\S+)$", info, re.MULTILINE))
        manifest_data = artifact.read("fixtures-manifest.json")
        require(sha(manifest_data) == checksums["fixtures-manifest.json"], "Fixture manifest SHA-256 mismatch")
        for filename in (IPA, DSYM):
            cipher = work / (filename + ".cms")
            cipher.write_bytes(artifact.read(cipher.name))
            subprocess.run(
                [str(args.openssl), "cms", "-decrypt", "-binary", "-inform", "DER",
                 "-in", str(cipher), "-inkey", str(args.private_key), "-out", str(work / filename)],
                check=True,
            )
            require(sha((work / filename).read_bytes()) == checksums[filename], f"Checksum mismatch: {filename}")

        native_key = next(path for path in checksums if path.endswith(FRAMEWORK))
        manifest = json.loads(manifest_data)
        verify_ipa(work / IPA, manifest, version, checksums[native_key])
        with (work / IPA).open("rb") as original, args.dest.open("xb") as dest:
            shutil.copyfileobj(original, dest)
        require(sha(args.dest.read_bytes()) == checksums[IPA], "Copied IPA SHA-256 mismatch")
        print(json.dumps({"build": version, "commit": args.commit, "ipaSha256": checksums[IPA],
                          "dsymSha256": checksums[DSYM], "mpvSha256": checksums[native_key],
                          "ipaBytes": args.dest.stat().st_size, "fixturesVerified": len(manifest["sources"])}, indent=2))


if __name__ == "__main__":
    main()
