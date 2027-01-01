"""Finds the addresses of the pool in a new build of the game and prints its row for src/builds.c.

usage: python3 -I scripts/find_build.py <the game's executable>

It searches the code for the patterns in build_patterns.json. docs/how-it-works.md, "After a game update", says how to write
them, and what to check by hand before the row goes in.
"""
import hashlib
import json
import re
import struct
import sys
from pathlib import Path

PATTERNS = Path(__file__).with_name("build_patterns.json")


def code_section(exe: bytes) -> tuple[int, int, int, list[range]]:
    """Where the code starts and ends in the file, its address from the start of the executable in memory, and all addresses
    there that can be read."""
    magic, cpu, _, _, commands = struct.unpack_from("<5I", exe)
    if (magic, cpu) != (0xFEEDFACF, 0x0100000C):
        raise ValueError
    at, code, readable = 32, None, []
    for _ in range(commands):
        command, size = struct.unpack_from("<2I", exe, at)
        if command == 0x19:
            segment, length, _, _, _, protection, sections = struct.unpack_from("<4Q3I", exe, at + 24)
            if protection & 1:
                readable.append(range(segment, segment + length))
            if exe[at + 8 : at + 24].rstrip(b"\0") == b"__TEXT":
                base = segment
                for section in range(at + 72, at + 72 + 80 * sections, 80):
                    if exe[section : section + 16].rstrip(b"\0") == b"__text":
                        code = struct.unpack_from("<2QI", exe, section + 32)
        at += size
    if not code:
        raise ValueError
    address, length, offset = code
    return offset, offset + length, address - base, [range(r.start - base, r.stop - base) for r in readable]


def expression(code: str) -> re.Pattern[bytes]:
    """A search for words of the form value or value/mask, where only the bits of the mask count."""
    out = b""
    for word in code.split():
        value, _, mask = word.partition("/")
        for v, m in zip(int(value, 16).to_bytes(4, "little"), int(mask or "ffffffff", 16).to_bytes(4, "little")):
            out += b"[" + b"".join(b"\\x%02x" % byte for byte in range(256) if byte & m == v) + b"]"
    return re.compile(b"(?=" + out + b")")


def page_address(adrp: int, second: int, at: int) -> int:
    """The address that an adrp at the address at and the add or ldr after it lead to."""
    pages = (adrp >> 29 & 3) | (adrp >> 3 & 0x1FFFFC)
    if pages >> 20:
        pages -= 1 << 21
    low = second >> 10 & 0xFFF
    if second >> 24 != 0x91:  # a load: counted in units of its size
        low <<= second >> 30
    return (at & ~0xFFF) + (pages << 12) + low


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    exe = Path(sys.argv[1]).read_bytes()
    try:
        start, end, address, readable = code_section(exe)
    except (ValueError, struct.error):
        print("not a program for Apple silicon alone", file=sys.stderr)
        return 1
    found: dict[str, int] = {}
    for pattern in json.loads(PATTERNS.read_text()):
        hits = [m.start() for m in expression(pattern["code"]).finditer(exe, start, end) if (m.start() - start) % 4 == 0]
        sites = [hit + 4 * pattern["at"] for hit in hits]
        if len(sites) != 1:
            where = ", at " + ", ".join(hex(site - start + address) for site in sites[:8]) if sites else ""
            print(f"{pattern['name']}: found {len(sites)} times{where}", file=sys.stderr)
            continue
        found[pattern["name"]] = sites[0] - start + address
        if pattern.get("read") == "adrp":
            to = page_address(*struct.unpack_from("<2I", exe, sites[0]), found[pattern["name"]])
            found[pattern["name"]] = to
            if to % 8 or not any(to in part for part in readable):
                print(f"{pattern['name']}: leads to {to:#x}, where no pointer or number can be", file=sys.stderr)
                del found[pattern["name"]]
    names = ["renderer", "page_vtable", "allocated", "page_made", *(f"commits[{i}]" for i in range(7)), "cpu_texture_made"]
    if any(name not in found for name in names):
        print("no row: read the code around each of these in the new build first", file=sys.stderr)
        return 1
    at = [hex(found[name]) for name in names]
    print(f'''    {{.sha256 = "{hashlib.sha256(exe).hexdigest()}",
     .pool = {{.renderer = {at[0]}, .page_vtable = {at[1]}, .allocated = {at[2]}, .page_made = {at[3]},
              .commits = {{{", ".join(at[4:11])}}},
              .cpu_texture_made = {at[11]}}}}},''')
    return 0


if __name__ == "__main__":
    sys.exit(main())
