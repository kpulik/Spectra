#!/usr/bin/env python3
"""Produce a next-version channel file, refusing stale or mismatched inputs."""
import base64
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

NS = {"s": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
FEED = "https://raw.githubusercontent.com/kpulik/Spectra/refs/heads/updates/appcast.xml"
VERSION = re.compile(r"(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})")
BUILD = re.compile(r"[1-9][0-9]{0,8}")


def next_channel(channel_text: str, feed_xml: str, reserved_assets=()) -> str:
    lines = channel_text.splitlines()
    if len(lines) != 4 or lines[0] != FEED:
        raise ValueError("Unexpected channel configuration")
    url, key, version, build = lines
    decoded = base64.b64decode(key, validate=True)
    if len(decoded) != 32 or base64.b64encode(decoded).decode() != key:
        raise ValueError("Invalid Sparkle public key")
    if not VERSION.fullmatch(version) or not BUILD.fullmatch(build):
        raise ValueError("Invalid current channel version")
    entries = ET.fromstring(feed_xml).findall("./channel/item")
    if len(entries) != 1:
        raise ValueError("Expected one live appcast item")
    item = entries[0]
    if item.findtext("s:shortVersionString", namespaces=NS) != version or item.findtext("s:version", namespaces=NS) != build:
        raise ValueError("Source and live feed versions disagree; inspect before publishing")
    major, minor, patch = map(int, version.split("."))
    next_version = f"{major}.{minor}.{patch + 1}"
    reserved = [int(item[1]) for asset in reserved_assets
                if (item := re.fullmatch(r"Spectra-[0-9]+\.[0-9]+\.[0-9]+-([1-9][0-9]{0,8})\.zip", asset))]
    next_build = str(max([int(build), *reserved]) + 1)
    if not VERSION.fullmatch(next_version) or not BUILD.fullmatch(next_build):
        raise ValueError("Version limit reached")
    return "\n".join((url, key, next_version, next_build)) + "\n"


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        sys.exit("Usage: prepare-automatic-update.py SOURCE_CHANNEL LIVE_APPCAST [RESERVED_ASSETS]")
    try:
        reserved = pathlib.Path(sys.argv[3]).read_text().splitlines() if len(sys.argv) == 4 else ()
        print(next_channel(pathlib.Path(sys.argv[1]).read_text(),
                           pathlib.Path(sys.argv[2]).read_text(), reserved), end="")
    except (ValueError, ET.ParseError, OSError) as exc:
        sys.exit(f"Cannot prepare a release: {exc}")
