"""Create an experimental sibling of the exact unsigned PrinterTool 2.59.0.

This fixes the ignored return from the last write. It cannot determine which
USB device is selected, change the monitor, or verify hardware state.
"""
import argparse
from hashlib import sha256
from pathlib import Path

ORIGINAL = "e48368c6237ec603da2179aca4b313024786f72a19755f8d6a4a39e44ba84834"
FIXED = "5f5feb3b3e3b05a9f6b6bf9f11e67e919794e6fdcd22fc6f22cb4d76fcbbb473"


def corrected(original):
    if sha256(original).hexdigest() != ORIGINAL:
        raise ValueError("Expected the exact PrinterTool.exe bundled in the 2.59.0 folder")
    data = bytearray(original)
    # After the final write, reuse the existing save-result and cleanup path
    # at 0x40e75b. The old cleanup becomes unreachable on this path.
    data[0xdb36:0xdb38] = b"\xeb\x23"
    # PE32 checksum of this one build, independently checked with pefile.
    data[0x160:0x164] = (0x247530).to_bytes(4, "little")
    if sha256(data).hexdigest() != FIXED:
        raise ValueError("Unexpected output digest")
    return bytes(data)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("original", type=Path, help="Path to the original PrinterTool.exe")
    p.add_argument("--write-copy", action="store_true", help="Create a new sibling, never overwrite")
    args = p.parse_args()
    try:
        data = corrected(args.original.read_bytes())
        if not args.write_copy:
            print("Matched 2.59.0. Dry run only. Corrected SHA-256:", FIXED)
            return
        target = args.original.with_name("PrinterTool-WriteStatus.exe")
        with target.open("xb") as out:
            out.write(data)
        print("Created", target, FIXED)
    except (ValueError, OSError) as exc:
        p.error(str(exc))


if __name__ == "__main__":
    main()
