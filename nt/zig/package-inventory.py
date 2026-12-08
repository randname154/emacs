#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Inventory an installed Windows Emacs tree or a ZIP without executing it."""
import argparse
import collections
import pathlib
import zipfile


def category(path):
    parts = path.lower().split("/")
    name = parts[-1]
    if name.endswith(".dll"):
        return "DLL"
    if name.endswith(".exe"):
        return "EXE"
    if name.endswith(".eln"):
        return "native Lisp (.eln)"
    if name.endswith(".pdmp"):
        return "portable dump"
    if "info" in parts or "man" in parts:
        return "manuals"
    if "lisp" in parts:
        if name.endswith((".elc", ".elc.gz")):
            return "bytecode (.elc)"
        return "Lisp sources and data"
    return "other data"


def inventory(source):
    if source.is_dir():
        for path in sorted(source.rglob("*")):
            if path.is_file() and not path.is_symlink():
                size = path.stat().st_size
                yield path.relative_to(source).as_posix(), size, size
    else:
        with zipfile.ZipFile(source) as archive:
            for item in sorted(archive.infolist(), key=lambda info: info.filename):
                if not item.is_dir():
                    yield item.filename, item.file_size, item.compress_size


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=pathlib.Path)
    parser.add_argument("--manifest", type=pathlib.Path)
    parser.add_argument("--require-deflate", action="store_true",
                        help="require real compression and verify the ZIP's CRCs")
    args = parser.parse_args()
    if args.require_deflate:
        if not args.source.is_file():
            parser.error("--require-deflate requires a ZIP file")
        with zipfile.ZipFile(args.source) as archive:
            if not any(info.compress_type == zipfile.ZIP_DEFLATED
                       and info.compress_size < info.file_size
                       for info in archive.infolist()):
                parser.error("portable ZIP has no compressed entries")
            if bad := archive.testzip():
                parser.error(f"invalid CRC for {bad}")
    totals = collections.defaultdict(lambda: [0, 0, 0])
    lines = ["category\tbytes\tstored_bytes\tpath"]
    for path, size, stored in inventory(args.source):
        group = category(path)
        totals[group][0] += 1
        totals[group][1] += size
        totals[group][2] += stored
        lines.append(f"{group}\t{size}\t{stored}\t{path}")
    if args.manifest:
        args.manifest.write_text("\n".join(lines) + "\n", encoding="utf-8")
    if args.source.is_file():
        print(f"Archive file: {args.source.stat().st_size:,} bytes")
    print(f"{'Category':<25} {'Files':>7} {'Bytes':>15} {'Stored bytes':>15}")
    for group, (count, size, stored) in sorted(totals.items()):
        print(f"{group:<25} {count:>7,} {size:>15,} {stored:>15,}")


if __name__ == "__main__":
    main()
