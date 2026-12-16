"""Check the signed release APK for reflective ML Kit and Firebase constructors.

Run with Python 3 and the Android SDK build-tools folder as the second argument.
Example: python scripts/check_android_registrars.py app-release.apk "$ANDROID_HOME/build-tools/36.0.0"
"""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile


def dump(binary, *args):
    return subprocess.check_output([str(binary), *map(str, args)]).decode(
        "utf-8", errors="replace"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("build_tools", type=Path)
    args = parser.parse_args()
    manifest = dump(args.build_tools / "aapt", "dump", "xmltree",
                    args.apk, "AndroidManifest.xml")
    declared = set(re.findall(r'"com\.google\.firebase\.components:([\w.$]+)"', manifest))
    if not any(name.startswith("com.google.mlkit.vision.text.") for name in declared):
        parser.error("No text recognition registrar in the release manifest")

    # Read each dex separately. Some Windows versions of dexdump cannot mmap an APK.
    usable = set()
    with zipfile.ZipFile(args.apk) as apk, tempfile.TemporaryDirectory() as work:
        for entry in apk.namelist():
            if not re.fullmatch(r"classes\d*\.dex", entry):
                continue
            path = Path(work) / entry
            with apk.open(entry) as source, path.open("wb") as target:
                shutil.copyfileobj(source, target)
            api = dump(args.build_tools / "dexdump", "-l", "xml", path)
            for match in re.finditer(r"<constructor\b([^>]*)>(.*?)</constructor>", api, re.S):
                attributes, body = match.groups()
                if 'visibility="public"' in attributes and "<parameter" not in body:
                    name = re.search(r'\btype="([^"]+)"', attributes)
                    if name:
                        usable.add(name[1])

    missing = sorted(declared - usable)
    for name in missing:
        print(f"Missing public no-argument constructor: {name}")
    print(f"{len(declared & usable)}/{len(declared)} registrars have a public no-argument constructor")
    return int(bool(missing))


if __name__ == "__main__":
    raise SystemExit(main())
