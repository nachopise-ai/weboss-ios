"""Prepare an unsigned, extension-free WeBoss package for personal signing."""
import argparse
from copy import copy
import hashlib
import plistlib
import os
import re
import struct
import tempfile
from pathlib import Path
from zipfile import ZipFile

ROOT = "Payload/Metrolist.app/"
INFO = ROOT + "Info.plist"
APP_ID = "com.nachopise.weboss"


def prepare(source, target):
    if target.exists():
        raise FileExistsError(target)
    with ZipFile(source) as original, tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        info = plistlib.loads(original.read(INFO))
        if (info["CFBundleIdentifier"] not in ("com.metrolist.MetrolistApp", APP_ID)
                or info["CFBundleDisplayName"] != "WeBoss" or info["DTPlatformName"] != "iphoneos"):
            raise ValueError("Expected a WeBoss iPhone build")
        if any("_CodeSignature/" in n or n.endswith(".mobileprovision") for n in original.namelist()):
            raise ValueError("Use an unsigned IPA")
        binary = ROOT + info["CFBundleExecutable"]
        with original.open(binary) as exe:
            if struct.unpack("<II", exe.read(8)) != (0xfeedfacf, 0x0100000c):
                raise ValueError("Expected a thin ARM64 Mach-O executable")
        info["CFBundleIdentifier"] = APP_ID
        info.pop("MetrolistWidgetAppGroupIdentifier", None)
        url = os.environ.get("WEBOSS_FRIENDS_SUPABASE_URL", "").rstrip("/")
        key = os.environ.get("WEBOSS_FRIENDS_SUPABASE_KEY", "")
        if url or key:
            if not (re.fullmatch(r"https://[a-z0-9]{20}[.]supabase[.]co", url)
                    and re.fullmatch(r"sb_publishable_[a-zA-Z0-9_-]{20,}", key)):
                raise ValueError("Expected a Supabase project and publishable client key")
            info.update(WeBossFriendsURL=url, WeBossFriendsPublishableKey=key)
        staged = Path(tmp) / "personal.ipa"
        with ZipFile(staged, "w") as output:
            for entry in original.infolist():
                if entry.filename.startswith(ROOT + "PlugIns/"):
                    continue
                data = plistlib.dumps(info, fmt=plistlib.FMT_BINARY) if entry.filename == INFO else original.read(entry)
                output.writestr(copy(entry), data)
        with ZipFile(staged) as check:
            if (check.testzip() or plistlib.loads(check.read(INFO)) != info
                    or check.read(binary) != original.read(binary)
                    or any(n.startswith(ROOT + "PlugIns/") for n in check.namelist())):
                raise ValueError("Package verification failed")
        staged.rename(target)
    print(hashlib.sha256(target.read_bytes()).hexdigest(), target.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("target", type=Path)
    args = parser.parse_args()
    prepare(args.source, args.target)
