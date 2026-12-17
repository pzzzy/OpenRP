"""Replay only the x64 USB WritePort callback with simulated I/O."""
import sys
from hashlib import sha256
from pathlib import Path
from struct import pack, unpack

from unicorn import Uc, UC_ARCH_X86, UC_HOOK_CODE, UC_MODE_64
from unicorn.x86_const import (
    UC_X86_REG_R8, UC_X86_REG_R9, UC_X86_REG_RAX, UC_X86_REG_RCX,
    UC_X86_REG_RDX, UC_X86_REG_RIP, UC_X86_REG_RSP,
)

from extract import FILES

BASE = 0x180000000
ENTRY, END = BASE + 0x2acc, BASE + 0x2bac
WRITE, COMPARE, CLOCK, LOG = 0x100100, 0x100200, 0x100300, BASE + 0x1e38
PORT, BUF, COUNT, STACK, STOP = 0x101000, 0x102000, 0x103000, 0x104808, 0x100400


def replay(image, success, written):
    cpu = Uc(UC_ARCH_X86, UC_MODE_64)
    cpu.mem_map(BASE + 0x1000, 8192)
    cpu.mem_map(0x100000, 0x5000)
    cpu.mem_write(ENTRY, image[0x1ecc:0x1fac])
    for ptr, value in [(BASE+0x1000, WRITE), (BASE+0x1228, CLOCK),
                       (BASE+0x1230, COMPARE), (STACK, STOP), (PORT+32, 42)]:
        cpu.mem_write(ptr, pack("<Q", value))
    for reg, value in [(UC_X86_REG_RCX, PORT), (UC_X86_REG_RDX, BUF),
                       (UC_X86_REG_R8, 256), (UC_X86_REG_R9, COUNT), (UC_X86_REG_RSP, STACK)]:
        cpu.reg_write(reg, value)
    calls = []

    def trace(uc, addr, _length, _ctx):
        if ENTRY <= addr < END:
            return
        sp = uc.reg_read(UC_X86_REG_RSP)
        result = 0
        if addr == WRITE:
            calls.append(tuple(uc.reg_read(r) for r in (UC_X86_REG_RCX, UC_X86_REG_RDX, UC_X86_REG_R8)))
            uc.mem_write(uc.reg_read(UC_X86_REG_R9), pack("<I", written))
            result = success
        elif addr == COMPARE:
            result = 1  # port name differs from IR
        elif addr not in (CLOCK, LOG):
            raise RuntimeError(f"unexpected call {addr:#x}")
        uc.reg_write(UC_X86_REG_RAX, result)
        uc.reg_write(UC_X86_REG_RSP, sp + 8)
        uc.reg_write(UC_X86_REG_RIP, unpack("<Q", uc.mem_read(sp, 8))[0])

    cpu.hook_add(UC_HOOK_CODE, trace)
    cpu.emu_start(ENTRY, STOP, timeout=200000, count=200)
    if cpu.reg_read(UC_X86_REG_RIP) != STOP or calls != [(42, BUF, 256)]:
        raise RuntimeError("unexpected write or incomplete callback")
    return cpu.reg_read(UC_X86_REG_RAX), unpack("<I", cpu.mem_read(COUNT, 4))[0]


if __name__ == "__main__":
    image = Path(sys.argv[1]).read_bytes()
    if sha256(image).hexdigest() != FILES["SETUP64/RongtaUSBMon.dll"]:
        raise SystemExit("Different monitor build")
    for case in [(1, 256), (1, 3), (0, 0)]:
        result = replay(image, *case)
        print(f"Mock WriteFile {case} -> WritePort {result}")
        if result != (1, 256):
            raise SystemExit("unexpected result")
