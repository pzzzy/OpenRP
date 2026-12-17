"""Exercise only the x64 monitor's USB path chooser with synthetic interfaces.

Usage: python research/check_selector.py path/to/SETUP64/RongtaUSBMon.dll
Unicorn executes the pinned selector, never the PE loader or an external call.
"""
import hashlib
from pathlib import Path
import re
from struct import pack, unpack
import sys
from uuid import UUID

from unicorn import Uc, UC_ARCH_X86, UC_HOOK_CODE, UC_MODE_64
from unicorn.x86_const import (UC_X86_REG_RAX, UC_X86_REG_RCX, UC_X86_REG_RDX,
                               UC_X86_REG_R8, UC_X86_REG_R9, UC_X86_REG_RIP, UC_X86_REG_RSP)

from extract import FILES

BASE, ENTRY, END = 0x180000000, 0x1e50, 0x2309
NAME, OUT, DETAIL, STACK, STOP = 0x501000, 0x502000, 0x503000, 0x505008, 0x506000
USB = UUID("28d78fad-5a12-11d1-ae5b-0000f803a8c2")
REGS = (UC_X86_REG_RCX, UC_X86_REG_RDX, UC_X86_REG_R8, UC_X86_REG_R9)


def wide(text):
    return (text + "\0").encode("utf-16le")


def exercise(image, name, paths):
    cpu = Uc(UC_ARCH_X86, UC_MODE_64)
    cpu.mem_map(BASE + 0x1000, 0x2000)
    cpu.mem_map(BASE + 0x6000, 0x1000)  # synthetic cookie
    cpu.mem_map(0x500000, 0x7000)
    # Only the static strings and this routine, .text file offset 0x400, RVA 0x1000.
    for start, end in ((0x133c, 0x1504), (ENTRY, END)):
        cpu.mem_write(BASE + start, image[start - 0xc00:end - 0xc00])
    cpu.mem_write(NAME, wide(name))
    cpu.mem_write(STACK, pack("<Q", STOP))
    for reg, value in [(REGS[0], NAME), (REGS[1], OUT), (UC_X86_REG_RSP, STACK)]:
        cpu.reg_write(reg, value)

    def text(ptr):
        # The synthetic inputs and monitor constants are all ASCII in wide strings.
        return bytes(cpu.mem_read(ptr, 512))[::2].split(b"\0", 1)[0].decode("ascii")

    visited = []

    def trace(uc, addr, size, _ctx):
        pc = addr - BASE
        if not ENTRY <= pc < END:
            raise RuntimeError(f"unexpected code {addr:#x}")
        # Intercept direct and indirect CALLs *before* executing them.
        opcode = uc.mem_read(addr, 2)
        if opcode[0] != 0xe8 and opcode != b"\xff\x15":
            return
        a, b, c, d = (uc.reg_read(r) for r in REGS)
        result = 0
        if pc in (0x1f07, 0x1f58, 0x2127, 0x2273):  # memset
            uc.mem_write(a, bytes([b]) * c)
            result = a
        elif pc in (0x1f19, 0x1f35, 0x224b):  # wcsstr
            offset = text(a).find(text(b))
            result = 0 if offset < 0 else a + 2 * offset
        elif pc in (0x1f71, 0x213c, 0x228a):  # wcsncpy
            uc.mem_write(a, bytes(uc.mem_read(b, 2 * c)))
            result = a
        elif pc in (0x1f88, 0x22a3):  # wcstol for the test values
            decimal = re.match(r"[0-9]+", text(a))
            result = int(decimal[0], c) if decimal else 0
        elif pc in (0x2164, 0x2183, 0x21a2, 0x21bd, 0x21d8, 0x21f3, 0x220e):
            result = int(text(a).lower() != text(b).lower())  # _wcsicmp, equality only
        elif pc == 0x2055:  # SetupDiGetClassDevsW
            if uc.mem_read(a, 16) != USB.bytes_le or d != 0x12:
                raise RuntimeError("unexpected interface class or flags")
            result = 1
        elif pc == 0x208b:  # SetupDiEnumDeviceInterfaces
            visited.append(d)
            result = int(d < len(paths))
        elif pc in (0x20bc, 0x2100):  # SetupDiGetDeviceInterfaceDetailW
            path = wide(paths[visited[-1]])
            required, = unpack("<Q", uc.mem_read(uc.reg_read(UC_X86_REG_RSP) + 32, 8))
            uc.mem_write(required, pack("<I", 4 + len(path)))
            if c == DETAIL and d >= 4 + len(path):
                uc.mem_write(c + 4, path)
                result = 1
        elif pc == 0x20cf:  # one live allocation
            result = DETAIL
        elif pc == 0x22d3:  # SetupDiDestroyDeviceInfoList
            result = 1
        elif pc == 0x22e9:  # cookie check preserves RAX
            result = uc.reg_read(UC_X86_REG_RAX)
        elif pc not in (0x2028, 0x203d, 0x2150, 0x22b6, 0x22ca):  # log, free
            raise RuntimeError(f"unexpected call site {pc:#x}")
        uc.reg_write(UC_X86_REG_RAX, result)
        uc.reg_write(UC_X86_REG_RIP, addr + size)

    cpu.hook_add(UC_HOOK_CODE, trace)
    cpu.emu_start(BASE + ENTRY, STOP, timeout=500000, count=20000)
    if cpu.reg_read(UC_X86_REG_RIP) != STOP or cpu.reg_read(UC_X86_REG_RSP) != STACK + 8:
        raise RuntimeError("selector did not return cleanly")
    return cpu.reg_read(UC_X86_REG_RAX), text(OUT), visited


def main():
    image = Path(sys.argv[1]).read_bytes()
    if hashlib.sha256(image).hexdigest() != FILES["SETUP64/RongtaUSBMon.dll"]:
        raise SystemExit("Unexpected monitor. Only the pinned SETUP64 build is supported.")
    prefix = r"\\?\usb#VID_0FE6&PID_811E#unit"
    a, b = [prefix + n + "#{" + str(USB) + "}" for n in ("2", "5")]
    other = a.replace("VID_0FE6", "VID_FFFF")
    for suffix, paths, selected, visits in [
        ("", [a, b], a, [0]),
        (" (1)", [a, b], a, [0]),
        (" (4)", [a, b], b, [0, 1]),
        (" (4)", [b, a], b, [0]),
        (" (8)", [a, b], b, [0, 1, 2]),
        (" (8)", [b, a], a, [0, 1, 2]),
        ("", [other, b], b, [0, 1]),
        ("", [other], "", [0, 1]),
        ("", [], "", [0]),
    ]:
        name = "RP332" + suffix
        got = exercise(image, name, paths)
        if got != (1, selected, visits):
            raise RuntimeError(f"{name}: {got} != {(1, selected, visits)}")
        label = {a: "2", b: "5", other: "other", "": "empty"}
        print(name, [label[p] for p in paths], "->", label[selected], "indices", visits)


if __name__ == "__main__":
    main()
