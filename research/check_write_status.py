"""Exercise only 2.59.0's send function in a bounded x86 emulator.

No Windows APIs, device calls, firmware commands or full PE loader. Device
creation, destruction, and all I/O are replaced with counters and test values.
Usage: python check_write_status.py path/to/original/PrinterTool.exe
"""
from pathlib import Path
from struct import pack, unpack
import sys

from unicorn import Uc, UC_ARCH_X86, UC_HOOK_CODE, UC_MODE_32
from unicorn.x86_const import UC_X86_REG_EAX, UC_X86_REG_EIP, UC_X86_REG_ESP

from fix_printertool import corrected

ENTRY, END = 0x40e6b0, 0x40e772
CREATE, DESTROY, WRITE, SERIAL = 0x500100, 0x500200, 0x500300, 0x40e620
CONFIG, DEVICE, TABLE = 0x501000, 0x501100, 0x501200
STACK, STOP, PAYLOAD = 0x502800, 0x500400, 0x503000


def exercise(image, kind, size, statuses):
    cpu = Uc(UC_ARCH_X86, UC_MODE_32)
    for addr, length in [(0x40e000, 4096), (0x433000, 4096), (0x449000, 4096), (0x500000, 0x6000)]:
        cpu.mem_map(addr, length)
    cpu.mem_write(ENTRY, image[0xdab0:0xdab0 + END - ENTRY])
    for addr, value in [(0x44906c, CONFIG), (CONFIG, kind), (0x43320c, CREATE),
                        (0x433208, DESTROY), (DEVICE, TABLE), (TABLE + 4, WRITE)]:
        cpu.mem_write(addr, pack("<I", value))
    cpu.mem_write(STACK, pack("<III", STOP, PAYLOAD, size))
    cpu.reg_write(UC_X86_REG_ESP, STACK)
    writes, releases = [], []

    def trace(uc, addr, _length, _ctx):
        if ENTRY <= addr < END:
            return
        esp = uc.reg_read(UC_X86_REG_ESP)
        ret, arg1, arg2 = unpack("<III", uc.mem_read(esp, 12))
        if addr == CREATE and arg1 == CONFIG:
            result = DEVICE
        elif addr == DESTROY and arg1 == DEVICE:
            releases.append(arg1)
            result = 0xcccccccc  # a void callee need not preserve EAX
        elif addr in (WRITE, SERIAL):
            if addr == SERIAL:
                arg1, arg2 = unpack("<II", uc.mem_read(esp + 8, 8))
            result = statuses[len(writes)]
            writes.append((arg1 - PAYLOAD, arg2))
        else:
            raise RuntimeError(f"unexpected call {addr:#x}")
        uc.reg_write(UC_X86_REG_EAX, result)
        uc.reg_write(UC_X86_REG_ESP, esp + (12 if addr == WRITE else 4))
        uc.reg_write(UC_X86_REG_EIP, ret)

    cpu.hook_add(UC_HOOK_CODE, trace)
    cpu.emu_start(ENTRY, STOP, timeout=200000, count=500)
    if cpu.reg_read(UC_X86_REG_EIP) != STOP or cpu.reg_read(UC_X86_REG_ESP) != STACK + 4:
        raise RuntimeError("send function did not return cleanly")
    return cpu.reg_read(UC_X86_REG_EAX), writes, len(releases)


def main():
    original = Path(sys.argv[1]).read_bytes()
    fixed = corrected(original)
    count = 0
    for kind in (1, 2, 3, 4, 5):
        for length in (2, 17, 4095, 4096, 4097, 8192, 8209):
            chunks = [(0, length)] if kind <= 2 else [
                (i, min(4096, length - i)) for i in range(0, length, 4096)
            ]
            for fail in range(-1, len(chunks)):
                codes = [0x604 if i == fail else 0 for i in range(len(chunks))]
                sent = chunks if fail < 0 else chunks[:fail + 1]
                full_error = kind > 2 and fail >= 0 and sent[-1][1] == 4096
                swallowed = kind > 2 and fail >= 0 and not full_error
                expected = codes[fail]
                for build, status in [(original, 0 if swallowed else expected), (fixed, expected)]:
                    got = exercise(build, kind, length, codes)
                    want = status, sent, int(not full_error)
                    if got != want:
                        raise RuntimeError(f"{kind=} {length=} {fail=}: {got} != {want}")
                    count += 1
    print(f"Passed {count} isolated executions. A simulated 17-byte USB, LAN or queue")
    print("write error 0x604 returns 0 in stock 2.59.0 and 0x604 in the corrected copy.")


if __name__ == "__main__":
    main()
