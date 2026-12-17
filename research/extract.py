"""Verify and extract the inputs used for the published notes. No target execution."""
import argparse
import hashlib
import subprocess
import zipfile
from pathlib import Path

DRIVER = "804e34179a9918ba0d335ee70b5fe812f8826e28c3095825e395034b07332d27"
TOOL = "bc1493dc684977c1e80c36f08ab73154897d49cb8b34d632d628804f5a8d9f8e"
INSTALLER = "9df42b11011e43c2a02df9d6374d7d20d9cc064b1a02fc7c6bc68518fed80598"
SETUP = "tmp/RongTaDriverInstall/"
BUNDLED = {
    "PrinterTool.exe": "e48368c6237ec603da2179aca4b313024786f72a19755f8d6a4a39e44ba84834",
    "ToolUseDll.dll": "e9797a4ea2288d6f3f71d16f738502e2f93092f2b166b458118fc7306801b945",
}
FILES = {
    "SETUP/RongtaUSBMon.dll": "a7a6406331e0eaa6fccfd551c525446a7c9465380b2567be189a2a5fa67c0c75",
    "RongTaDriverInstall.exe": "db97901e78ddf03c93f796403f034dc18c335a3b12824aaf3d929b4095c3fee2",
    "SETUP64/RongtaUSBMon.dll": "1c6ee9e29bfa66da5f11ab38f6597d6386c30d4add16eb6cf6a4bbf19884e191",
    "SETUP64/RP80/ENG/80rtrender.dll": "61a2ea07686d7aa0c417c0f69fb0156555242171e91cd7737c957b735ff19616",
    "SETUP64/RP80/ENG/RP80ENG.GPD": "5512a618060c0fd66e81c55f49d0ee6b63ea71e7fcd778a1696a176d624ed17a",
}
UTIL = {
    "RongtaPrinterTool.exe": "81f1dbfd8fa4d5f3a11266535403365dbddc9188b33441eefb69754adb2d20d6",
    "ToolUseDll.dll": "c820f53261afaa8fac8b4d31523ab8bf1871c6904318e09e3bc9d98b4d843b0c",
}


def check(path, expected):
    actual = hashlib.sha256(path.read_bytes()).hexdigest()
    if actual != expected:
        raise SystemExit(f"{path}: different build ({actual}). Do not reuse these offsets.")
    print(actual, path)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("driver_zip", type=Path)
    p.add_argument("tool_zip", type=Path)
    p.add_argument("new_folder", type=Path)
    args = p.parse_args()
    check(args.driver_zip, DRIVER)
    check(args.tool_zip, TOOL)
    dest = args.new_folder.resolve()
    dest.mkdir(mode=0o700)
    installer = dest / "setup.exe"
    with zipfile.ZipFile(args.driver_zip) as z:
        installer.write_bytes(z.read("Thermal Printer Driver（Windows）/RongTaDriverInstall V2.66.exe"))
        folder = dest / "2.59.0"
        folder.mkdir()
        for name, digest in BUNDLED.items():
            target = folder / name
            target.write_bytes(z.read("Thermal Printer Driver（Windows）/PrinterTool_V2.59.0/" + name))
            check(target, digest)
    check(installer, INSTALLER)
    with zipfile.ZipFile(args.tool_zip) as z:
        for name, digest in UTIL.items():
            target = dest / name
            target.write_bytes(z.read("RongtaPrinterTool_V2.63.0/" + name))
            check(target, digest)
    include = [arg for name in FILES for arg in ("-I", SETUP + name)]
    subprocess.run(["innoextract", "-s", "-d", str(dest), *include, str(installer)], check=True)
    for name, digest in FILES.items():
        check(dest / SETUP / name, digest)


if __name__ == "__main__":
    main()
