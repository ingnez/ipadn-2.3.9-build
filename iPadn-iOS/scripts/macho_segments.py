#!/usr/bin/env python3
"""Print the Mach-O segment sizes of the app executable inside an IPA (F3).

Usage: python3 scripts/macho_segments.py path/to/app.ipa [Payload/iPadn.app/iPadn]

Numbers are the on-disk segment sizes as the linker wrote them, so a build
before and after a compiler/linker flag change can be compared directly.
"""
import struct
import sys
import zipfile


def segments(data):
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic != 0xFEEDFACF:
        raise SystemExit(f"not a 64-bit little-endian Mach-O (magic {magic:#x})")
    ncmds = struct.unpack_from("<I", data, 16)[0]
    offset = 32
    out = []
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, offset)
        if cmd == 0x19:  # LC_SEGMENT_64
            name = data[offset + 8:offset + 24].split(b"\0")[0].decode()
            vmaddr, vmsize, fileoff, filesize = struct.unpack_from("<QQQQ", data, offset + 24)
            out.append((name, vmsize, fileoff, filesize))
        offset += size
    return out


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    ipa = sys.argv[1]
    member = sys.argv[2] if len(sys.argv) > 2 else "Payload/iPadn.app/iPadn"
    with zipfile.ZipFile(ipa) as archive:
        data = archive.read(member)
    print(f"{ipa}: {member} = {len(data):,} bytes")
    total = 0
    for name, vmsize, _, filesize in segments(data):
        total += filesize
        print(f"  {name:<16} vmsize={vmsize:>12,}  file={filesize:>12,}")
    print(f"  {'(segments)':<16} file={total:>12,}")


if __name__ == "__main__":
    main()
