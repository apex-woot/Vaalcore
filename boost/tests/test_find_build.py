"""scripts/find_build.py with the patterns of the repo, on small made-up executables that hold little else. No game."""
import hashlib
import json
import random
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent.parent / "scripts"
PATTERNS = json.loads((SCRIPTS / "build_patterns.json").read_text())
NOP = 0xD503201F
CODE_AT = 0x1000
DATA = {"renderer": 0x4F18170, "page_vtable": 0x4D60928, "allocated": 0x12340}  # the last is before the code that leads to it


def words(pattern):
    """Its words as pairs of value and mask."""
    return [(int(v, 16), int(m or "ffffffff", 16)) for v, _, m in (word.partition("/") for word in pattern["code"].split())]


def build(before=0, seed=1, change=None, twice=None, data=DATA):
    """An executable with every pattern once, and where each is. before: words of other code at the start. seed: what the bits
    outside the masks are. change: a pattern, a word of it and the bits to flip there. twice: a pattern to put in again.
    data: the addresses that the code leads to."""
    bits, code, at = random.Random(seed), [NOP] * (0x20000 + before), {}
    for pattern in [*PATTERNS, *(p for p in PATTERNS if p["name"] == twice)]:
        name, site = pattern["name"], len(code) + pattern["at"]
        at[name] = CODE_AT + 4 * site
        code += [value | bits.getrandbits(32) & ~mask for value, mask in words(pattern)]
        if pattern.get("read") == "adrp":
            pages, low = (data[name] >> 12) - (at[name] >> 12), data[name] & 0xFFF
            load = code[site + 1] >> 24 == 0xF9
            code[site] = code[site] & 0x9F00001F | (pages & 3) << 29 | (pages >> 2 & 0x7FFFF) << 5
            code[site + 1] = code[site + 1] & 0xFFC003FF | (low >> 3 if load else low) << 10
            at[name] = data[name]
        if change and change[0] == name:
            code[site - pattern["at"] + change[1]] ^= change[2]
        code += [NOP] * 3
    header = struct.pack("<8I", 0xFEEDFACF, 0x0100000C, 0, 2, 1, 152, 0, 0)
    header += struct.pack("<2I16s4Q4I", 0x19, 152, b"__TEXT", 1 << 32, 1 << 30, 0, 1 << 30, 5, 5, 1, 0)
    header += struct.pack("<16s16s2Q8I", b"__text", b"__TEXT", (1 << 32) + CODE_AT, 4 * len(code), CODE_AT, 2, 0, 0, 0, 0, 0, 0)
    return header.ljust(CODE_AT, b"\0") + struct.pack(f"<{len(code)}I", *code), at


def find(exe):
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder, "made up")
        path.write_bytes(exe)
        return subprocess.run([sys.executable, "-I", SCRIPTS / "find_build.py", path], capture_output=True, text=True, check=False)


class FindBuild(unittest.TestCase):
    def finds_all(self, exe, at):
        got = find(exe)
        commits = ", ".join(hex(at[f"commits[{i}]"]) for i in range(7))
        self.assertEqual((got.returncode, got.stderr), (0, ""))
        self.assertEqual(got.stdout, f'''    {{.sha256 = "{hashlib.sha256(exe).hexdigest()}",
     .pool = {{.renderer = {at["renderer"]:#x}, .page_vtable = {at["page_vtable"]:#x}, .allocated = {at["allocated"]:#x}, .page_made = {at["page_made"]:#x},
              .commits = {{{commits}}},
              .cpu_texture_made = {at["cpu_texture_made"]:#x}}}}},
''')

    def no_row(self, exe, problem):
        got = find(exe)
        self.assertEqual((got.returncode, got.stdout), (1, ""))
        self.assertEqual(got.stderr.splitlines()[:-1], [problem])

    def test_finds_every_address(self):
        self.finds_all(*build())

    def test_finds_moved_code(self):
        exe, at = build(before=1237, seed=2)
        self.assertNotEqual(at["page_made"], build()[1]["page_made"])
        self.finds_all(exe, at)

    def test_names_the_address_whose_code_changed(self):
        for pattern in PATTERNS:
            for i in (0, pattern["at"], len(words(pattern)) - 1):
                mask = words(pattern)[i][1]
                with self.subTest(pattern["name"], word=i):
                    self.no_row(build(change=(pattern["name"], i, mask & -mask))[0], f"{pattern['name']}: found 0 times")

    def test_names_the_address_found_twice(self):
        exe, at = build(twice="page_made")
        first = build()[1]["page_made"]
        self.no_row(exe, f"page_made: found 2 times, at {first:#x}, {at['page_made']:#x}")

    def test_names_an_address_that_cannot_be_read(self):
        for to in (0x7FFFE000, 0x12344):  # after the last segment, and not a multiple of 8
            exe, _ = build(data=DATA | {"allocated": to})
            self.no_row(exe, f"allocated: leads to {to:#x}, where no pointer or number can be")

    def test_patterns_name_the_right_instruction(self):
        """An address read from the code comes from an adrp, and one that a call returns to is right after a bl."""
        for pattern in PATTERNS:
            back, want = (0, (0x90000000, 0x9F000000)) if pattern.get("read") == "adrp" else (1, (0x94000000, 0xFC000000))
            value, mask = words(pattern)[pattern["at"] - back]
            with self.subTest(pattern["name"]):
                self.assertEqual((value & want[1], mask & want[1]), want)

    def test_other_files_give_no_row(self):
        for exe in (b"", b"#!/bin/sh\n" * 9, build()[0][:100], b"\xca\xfe\xba\xbe" + build()[0][4:]):
            got = find(exe)
            self.assertEqual((got.returncode, got.stdout, got.stderr), (1, "", "not a program for Apple silicon alone\n"))


if __name__ == "__main__":
    unittest.main()
