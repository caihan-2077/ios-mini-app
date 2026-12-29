#!/usr/bin/env python3
"""Expand V3's last C leaf into a contained six-store exact-write carrier.

The input is the pinned, contained max-write template.  A and B are left
byte-for-byte in place.  C is the final runtime leaf, so six Map/Load pairs
can be inserted before its value and terminal-kick objects without moving any
other procedure.

The new C ordering is:

    a00 a01 a02 a03 t0 z00 z01 z02 zz9

``zz9`` has six type-8 members at planes 97, 98, 103, 104, 165, and 166.  It
is common record 8, whose append grows the derived-record vector from capacity
8 to 16.  All six companion stores therefore remain inside the live
allocation.  The a03/z02 symbols already exist globally and are reused by the
two benign singleton groups, keeping the enlarged symbol table inside its
original file range.
"""

from __future__ import annotations

import argparse
import hashlib
from pathlib import Path
import struct


PINNED_SHA256 = "e42142a4703dc6f575eda8ce3b3044a77a4b35b51b22a731455c3585d188e280"
FILE_SIZE = 81920
RUNTIME_FILE = 0x4000
RUNTIME_VM = 0x30000000

SYMBOL_FILE = 0xBD8
RELOCATION_FILE = 0x13B8
SOURCE_STRING_FILE = 0x2000
# The first runtime object starts at file offset 0x4000.  Move the Mach-O
# string table into the unused final 0x1000 of that metadata page so the
# runtime section's relocation table can grow without overlap.
STRING_FILE = 0x3000
OLD_SYMBOL_COUNT = 113
OLD_RELOCATION_COUNT = 346
OLD_STRING_SIZE = 0x628

C_LEAF = 0x1E68
PREFIX_SIZE = 0x398
MAP_SIZE = 0xDC
LOAD_SIZE = 0x58
PAIR_SIZE = MAP_SIZE + LOAD_SIZE
OLD_MAP_COUNT = 7
NEW_MAP_COUNT = 13
OLD_VALUE = C_LEAF + PREFIX_SIZE + OLD_MAP_COUNT * PAIR_SIZE
OLD_KICK = OLD_VALUE + 0x58
OLD_KICK_DEPENDENCIES = OLD_MAP_COUNT + 1
OLD_KICK_TAIL = OLD_KICK + 0x50 + OLD_KICK_DEPENDENCIES * 0x10
OLD_RUNTIME_END = 0x2C28

PAIR_GROWTH = (NEW_MAP_COUNT - OLD_MAP_COUNT) * PAIR_SIZE
DEPENDENCY_GROWTH = (NEW_MAP_COUNT - OLD_MAP_COUNT) * 0x10
TOTAL_GROWTH = PAIR_GROWTH + DEPENDENCY_GROWTH
NEW_VALUE = OLD_VALUE + PAIR_GROWTH
NEW_KICK = OLD_KICK + PAIR_GROWTH
NEW_KICK_TAIL = NEW_KICK + 0x50 + (NEW_MAP_COUNT + 1) * 0x10
NEW_RUNTIME_END = OLD_RUNTIME_END + TOTAL_GROWTH

Y00_SYMBOL = 52
A03_SYMBOL = 51
Z02_SYMBOL = 55


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def u32(data: bytes | bytearray, offset: int) -> int:
    return struct.unpack_from("<I", data, offset)[0]


def u64(data: bytes | bytearray, offset: int) -> int:
    return struct.unpack_from("<Q", data, offset)[0]


def w32(data: bytearray, offset: int, value: int) -> None:
    struct.pack_into("<I", data, offset, value & 0xFFFFFFFF)


def w64(data: bytearray, offset: int, value: int) -> None:
    struct.pack_into("<Q", data, offset, value & 0xFFFFFFFFFFFFFFFF)


def map_base(index: int) -> int:
    return C_LEAF + PREFIX_SIZE + index * PAIR_SIZE


def load_base(index: int) -> int:
    return map_base(index) + MAP_SIZE


def move_runtime_offset(offset: int) -> int:
    if not C_LEAF <= offset < OLD_RUNTIME_END:
        return offset
    if offset < OLD_VALUE:
        return offset
    if offset < OLD_KICK_TAIL:
        # The old value, kick header, and dependencies for maps 0..6 retain
        # their relative positions after the four new Map/Load pairs.
        if offset < OLD_KICK + 0x50 + OLD_MAP_COUNT * 0x10:
            return offset + PAIR_GROWTH
        # The old final dependency belongs to the value object; it moves past
        # the four newly inserted map dependencies.
        return offset + TOTAL_GROWTH
    return offset + TOTAL_GROWTH


def move_runtime_pointer(value: int) -> int:
    if RUNTIME_VM + C_LEAF <= value < RUNTIME_VM + OLD_RUNTIME_END:
        return RUNTIME_VM + move_runtime_offset(value - RUNTIME_VM)
    return value


def append_symbol(output: bytearray, source: bytes, symbol: int,
                  clone: int, name: str, value: int,
                  string_cursor: int) -> int:
    assert symbol < (RELOCATION_FILE - SYMBOL_FILE) // 16
    encoded = name.encode("ascii") + b"\0"
    source_entry = SYMBOL_FILE + clone * 16
    destination = SYMBOL_FILE + symbol * 16
    output[destination:destination + 16] = source[source_entry:source_entry + 16]
    w32(output, destination, string_cursor)
    w64(output, destination + 8, value)
    output[STRING_FILE + string_cursor:
           STRING_FILE + string_cursor + len(encoded)] = encoded
    return string_cursor + len(encoded)


def build(source: bytes) -> bytes:
    assert len(source) == FILE_SIZE
    assert sha256(source) == PINNED_SHA256
    assert u64(source, 0xD8) == OLD_RUNTIME_END
    assert u32(source, 0xEC) == OLD_RELOCATION_COUNT
    assert u32(source, 0xBCC) == OLD_SYMBOL_COUNT
    assert u32(source, 0xBD0) == SOURCE_STRING_FILE
    assert u32(source, 0xBD4) == OLD_STRING_SIZE
    assert OLD_VALUE == 0x2A6C and OLD_KICK == 0x2AC4
    assert NEW_VALUE == 0x31A4 and NEW_KICK == 0x31FC
    assert NEW_RUNTIME_END == 0x33C0 and NEW_RUNTIME_END < 0x4000

    output = bytearray(source)
    output[STRING_FILE:STRING_FILE + OLD_STRING_SIZE] = (
        source[SOURCE_STRING_FILE:SOURCE_STRING_FILE + OLD_STRING_SIZE])
    output[RUNTIME_FILE + C_LEAF:RUNTIME_FILE + NEW_RUNTIME_END] = (
        b"\0" * (NEW_RUNTIME_END - C_LEAF))

    # The C prefix and its first seven pairs stay at their original offsets.
    output[RUNTIME_FILE + C_LEAF:RUNTIME_FILE + OLD_VALUE] = (
        source[RUNTIME_FILE + C_LEAF:RUNTIME_FILE + OLD_VALUE])

    # Move the native value object and rebuild the terminal kick around a
    # fourteen-entry dependency list (thirteen loads plus the value object).
    output[RUNTIME_FILE + NEW_VALUE:RUNTIME_FILE + NEW_KICK] = (
        source[RUNTIME_FILE + OLD_VALUE:RUNTIME_FILE + OLD_KICK])
    output[RUNTIME_FILE + NEW_KICK:RUNTIME_FILE + NEW_KICK + 0x50] = (
        source[RUNTIME_FILE + OLD_KICK:RUNTIME_FILE + OLD_KICK + 0x50])
    old_map_dependencies = OLD_MAP_COUNT * 0x10
    output[RUNTIME_FILE + NEW_KICK + 0x50:
           RUNTIME_FILE + NEW_KICK + 0x50 + old_map_dependencies] = (
        source[RUNTIME_FILE + OLD_KICK + 0x50:
               RUNTIME_FILE + OLD_KICK + 0x50 + old_map_dependencies])
    old_value_dependency = OLD_KICK + 0x50 + old_map_dependencies
    new_value_dependency = NEW_KICK + 0x50 + NEW_MAP_COUNT * 0x10
    output[RUNTIME_FILE + new_value_dependency:
           RUNTIME_FILE + new_value_dependency + 0x10] = (
        source[RUNTIME_FILE + old_value_dependency:
               RUNTIME_FILE + old_value_dependency + 0x10])
    output[RUNTIME_FILE + NEW_KICK_TAIL:RUNTIME_FILE + NEW_RUNTIME_END] = (
        source[RUNTIME_FILE + OLD_KICK_TAIL:RUNTIME_FILE + OLD_RUNTIME_END])

    # Reuse the existing a03/z02 name symbols for the two singleton groups.
    # Allocate only the late six-member group and its six maps/six loads.  The
    # resulting 126 entries exactly fill, but never cross, the original
    # symbol-table range ending at RELOCATION_FILE.
    next_symbol = OLD_SYMBOL_COUNT
    group_symbols: dict[str, int] = {
        "a03": A03_SYMBOL,
        "z02": Z02_SYMBOL,
    }
    map_symbols: dict[int, int] = {}
    load_symbols: dict[int, int] = {}
    string_cursor = OLD_STRING_SIZE
    for name in ("zz9",):
        group_symbols[name] = next_symbol
        string_cursor = append_symbol(output, source, next_symbol,
                                      Y00_SYMBOL, name, 0, string_cursor)
        next_symbol += 1
    map_clone_symbol = u32(source, RUNTIME_FILE + map_base(0) + 0x1C)
    load_clone_symbol = u32(source, RUNTIME_FILE + load_base(0) + 0x1C)
    for index in range(OLD_MAP_COUNT, NEW_MAP_COUNT):
        map_symbols[index] = next_symbol
        string_cursor = append_symbol(
            output, source, next_symbol, map_clone_symbol,
            f"c{index:02d}", RUNTIME_VM + map_base(index), string_cursor)
        next_symbol += 1
    for index in range(OLD_MAP_COUNT, NEW_MAP_COUNT):
        load_symbols[index] = next_symbol
        string_cursor = append_symbol(
            output, source, next_symbol, load_clone_symbol,
            f"d{index:02d}", RUNTIME_VM + load_base(index), string_cursor)
        next_symbol += 1
    assert next_symbol == 126
    assert next_symbol <= (RELOCATION_FILE - SYMBOL_FILE) // 16
    assert STRING_FILE + string_cursor < RUNTIME_FILE

    # Move all existing pointer-valued symbols that refer into the relocated
    # C value/kick tail.  A/B and C's original maps remain unchanged.
    for symbol in range(OLD_SYMBOL_COUNT):
        entry = SYMBOL_FILE + symbol * 16
        if output[entry + 5] == 1:
            w64(output, entry + 8,
                move_runtime_pointer(u64(output, entry + 8)))

    zz9 = group_symbols["zz9"]

    # Re-key C's original two type-8 maps to the late group and assign the
    # low-plane pair that replaces cbf150's saved x22.
    for index, plane in ((3, 97), (4, 98)):
        base = map_base(index)
        assert u32(output, RUNTIME_FILE + base + 0x34) >> 16 == 8
        w32(output, RUNTIME_FILE + base + 0x58, zz9)
        w32(output, RUNTIME_FILE + base + 0xD8, zz9)
        w32(output, RUNTIME_FILE + base + 0x64, plane)
        w32(output, RUNTIME_FILE + base + 0x9C, 0)
        w32(output, RUNTIME_FILE + base + 0xB8, 0)

    # Create two benign singleton pairs, the saved-x19 pair, and the high
    # stack pair.  Together with original maps 3/4, zz9 carries all three
    # values required by the cbf150 return path.
    pair_sources = {
        7: (0, "a03", 0, 0x80, 0x80),
        8: (0, "z02", 0, 0x80, 0x80),
        9: (3, "zz9", 103, 0, 0),
        10: (4, "zz9", 104, 0, 0),
        11: (3, "zz9", 165, 0, 0),
        12: (4, "zz9", 166, 0, 0),
    }
    for index, (clone_index, group, plane, assignment, additive) in (
            pair_sources.items()):
        destination = map_base(index)
        clone = map_base(clone_index)
        output[RUNTIME_FILE + destination:
               RUNTIME_FILE + destination + PAIR_SIZE] = (
            source[RUNTIME_FILE + clone:
                   RUNTIME_FILE + clone + PAIR_SIZE])
        map_symbol = map_symbols[index]
        load_symbol = load_symbols[index]
        group_symbol = group_symbols[group]
        w64(output, RUNTIME_FILE + destination + 0x10,
            RUNTIME_VM + destination)
        w32(output, RUNTIME_FILE + destination + 0x1C, map_symbol)
        w32(output, RUNTIME_FILE + destination + 0x58, group_symbol)
        w32(output, RUNTIME_FILE + destination + 0x64, plane)
        w32(output, RUNTIME_FILE + destination + 0x9C, assignment)
        w32(output, RUNTIME_FILE + destination + 0xB8, additive)
        w32(output, RUNTIME_FILE + destination + 0xD8, group_symbol)

        load = load_base(index)
        w64(output, RUNTIME_FILE + load + 0x10, RUNTIME_VM + load)
        w32(output, RUNTIME_FILE + load + 0x1C, load_symbol)
        w64(output, RUNTIME_FILE + load + 0x28,
            RUNTIME_VM + destination)
        w32(output, RUNTIME_FILE + load + 0x3C,
            0x40000000 | (8 + index))
        w64(output, RUNTIME_FILE + load + 0x50,
            RUNTIME_VM + destination)

        dependency = NEW_KICK + 0x50 + index * 0x10
        w32(output, RUNTIME_FILE + dependency, 0x00010403)
        w32(output, RUNTIME_FILE + dependency + 4, 2)
        w64(output, RUNTIME_FILE + dependency + 8, RUNTIME_VM + load)

    # Patch the moved value dependency and object self pointers.
    w64(output, RUNTIME_FILE + NEW_VALUE + 0x10, RUNTIME_VM + NEW_VALUE)
    w64(output, RUNTIME_FILE + new_value_dependency + 8,
        RUNTIME_VM + NEW_VALUE)
    w64(output, RUNTIME_FILE + NEW_KICK + 0x10, RUNTIME_VM + NEW_KICK)

    # Expand the C leaf and terminal kick metadata.
    w32(output, RUNTIME_FILE + C_LEAF,
        (NEW_RUNTIME_END - C_LEAF) // 4)
    w32(output, RUNTIME_FILE + C_LEAF + 8, 8 + 2 * NEW_MAP_COUNT)
    w32(output, RUNTIME_FILE + NEW_KICK + 4,
        0x39 + (NEW_MAP_COUNT + 1) * 4)

    # Relocate the old C value/kick entries, retarget any internal pointer
    # values, and re-key the four existing zz9 group-name relocations.
    relocations: list[tuple[int, int]] = []
    old_group_fields = {
        map_base(3) + 0x58, map_base(3) + 0xD8,
        map_base(4) + 0x58, map_base(4) + 0xD8,
    }
    for index in range(OLD_RELOCATION_COUNT):
        entry = RELOCATION_FILE + index * 8
        old_offset = u32(source, entry)
        info = u32(source, entry + 4)
        new_offset = move_runtime_offset(old_offset)
        if old_offset in old_group_fields:
            info = 0x0D000000 | zz9
            w32(output, RUNTIME_FILE + new_offset, zz9)
        elif (info & 0x08000000) == 0:
            pointer = u64(output, RUNTIME_FILE + new_offset)
            w64(output, RUNTIME_FILE + new_offset,
                move_runtime_pointer(pointer))
        relocations.append((new_offset, info))

    for index in range(OLD_MAP_COUNT, NEW_MAP_COUNT):
        base = map_base(index)
        group = "a03" if index == 7 else "z02" if index == 8 else "zz9"
        group_symbol = group_symbols[group]
        relocations.extend((
            (base + 0x10, 0x07000001),
            (base + 0x1C, 0x0D000000 | map_symbols[index]),
            (base + 0x4C, 0x07000000),
            (base + 0x58, 0x0D000000 | group_symbol),
            (base + 0xD8, 0x0D000000 | group_symbol),
        ))
        load = load_base(index)
        relocations.extend((
            (load + 0x10, 0x07000001),
            (load + 0x1C, 0x0D000000 | load_symbols[index]),
            (load + 0x28, 0x07000001),
            (load + 0x50, 0x07000001),
            (NEW_KICK + 0x50 + index * 0x10 + 8, 0x07000001),
        ))

    relocations.sort()
    assert len(relocations) == 406
    assert len({offset for offset, _ in relocations}) == len(relocations)
    assert len(relocations) <= (STRING_FILE - RELOCATION_FILE) // 8
    output[RELOCATION_FILE:STRING_FILE] = b"\0" * (
        STRING_FILE - RELOCATION_FILE)
    for index, (offset, info) in enumerate(relocations):
        w32(output, RELOCATION_FILE + index * 8, offset)
        w32(output, RELOCATION_FILE + index * 8 + 4, info)

    w64(output, 0xD8, NEW_RUNTIME_END)
    w32(output, 0xEC, len(relocations))
    w32(output, 0xBCC, next_symbol)
    w32(output, 0xBD0, STRING_FILE)
    w32(output, 0xBD4, string_cursor)

    # Byte-level invariants needed by the runtime patcher.
    assert u32(output, RUNTIME_FILE + map_base(3) + 0x64) == 97
    assert u32(output, RUNTIME_FILE + map_base(4) + 0x64) == 98
    assert u32(output, RUNTIME_FILE + map_base(9) + 0x64) == 103
    assert u32(output, RUNTIME_FILE + map_base(10) + 0x64) == 104
    assert u32(output, RUNTIME_FILE + map_base(11) + 0x64) == 165
    assert u32(output, RUNTIME_FILE + map_base(12) + 0x64) == 166
    for index in (3, 4, 9, 10, 11, 12):
        base = map_base(index)
        assert u32(output, RUNTIME_FILE + base + 0x58) == zz9
        assert u32(output, RUNTIME_FILE + base + 0xD8) == zz9
        assert u32(output, RUNTIME_FILE + base + 0x9C) == 0
        assert u32(output, RUNTIME_FILE + base + 0xB8) == 0
    assert u32(output, RUNTIME_FILE + NEW_VALUE + 0x3C) == 0
    assert u32(output, RUNTIME_FILE + NEW_VALUE + 0x44) == 0
    assert u32(output, RUNTIME_FILE + NEW_VALUE + 0x50) == 0x66C
    assert len(output) == FILE_SIZE
    return bytes(output)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    result = build(args.input.read_bytes())
    if args.verify:
        assert args.output.read_bytes() == result
    else:
        if args.output.exists():
            raise FileExistsError(f"refusing to overwrite {args.output}")
        args.output.write_bytes(result)
    print(f"output={args.output}")
    print(f"size={len(result)}")
    print(f"sha256={sha256(result)}")
    print("C_common_group=zz9 record=8 capacity=16 members=6")
    print("C_planes=97,98,103,104,165,166")
    print(f"runtime_end=0x{NEW_RUNTIME_END:x}")
    print(f"relocations={406} symbols={126}")


if __name__ == "__main__":
    main()
