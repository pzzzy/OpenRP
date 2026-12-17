"""Build the portable Windows x64 tester kit and the public source archive."""
import hashlib
import os
from pathlib import Path
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[1]
DIST = ROOT / "dist"
VERSION = "0.1.0"
KIT = """
docs/START-HERE.txt docs/GO-LICENSE.txt LICENSE
windows/README.md windows/queues.example.json windows/Set-RongtaQueues.ps1
windows/Start-RongtaTest.ps1 windows/Test-RongtaQueues.ps1
""".split()
SOURCE = KIT + """
.gitignore .github/workflows/test.yml .github/ISSUE_TEMPLATE/printer-test.md README.md go.mod
docs/A.png docs/B.png windows/.gitignore
driver/.gitattributes driver/.gitignore driver/README.md driver/Capture-Probe.ps1
driver/Test-Minidriver.ps1 driver/package/OpenRP.gpd driver/package/OpenRP.inf
tests/Test-SpoolerLoopback.ps1 scripts/package.py
research/extract.py research/check_write_status.py research/check_monitor.py
research/check_selector.py research/fix_printertool.py research/README.md
research/REPLAY.md research/evidence.csv
""".split()


def archive(flavor, members):
    name = f"OpenRP-{VERSION}-{flavor}"
    path = DIST / (name + ".zip")
    with zipfile.ZipFile(path, "w") as z:
        for dest, src in sorted(members.items()):
            if src.is_symlink() or not src.resolve().is_relative_to(ROOT):
                raise ValueError(src)
            data = src.read_bytes()
            if src.suffix in (".inf", ".gpd", ".ps1", ".txt"):
                data = data.replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")
            info = zipfile.ZipInfo(name + "/" + dest)
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            z.writestr(info, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    with zipfile.ZipFile(path) as z:
        if z.testzip() is not None:
            raise RuntimeError("archive verification failed")
    return path


def main():
    DIST.mkdir(exist_ok=True)
    exe = DIST / "rongta.exe"
    subprocess.run(["go", "build", "-trimpath", "-buildvcs=false", "-ldflags=-s -w",
                    "-o", str(exe), "./cmd/rongta"], cwd=ROOT, check=True,
                   env=dict(os.environ, GOOS="windows", GOARCH="amd64", CGO_ENABLED="0"))
    kit = {Path(s).name if s.startswith("docs/") else s: ROOT / s for s in KIT}
    kit["rongta.exe"] = exe
    source = {s: ROOT / s for s in SOURCE}
    for sub in ("cmd/rongta", "escpos", "internal/proof", "internal/settings", "internal/spool", "driver"):
        for src in (ROOT / sub).glob("*.go"):
            source[src.relative_to(ROOT).as_posix()] = src
    releases = [archive("windows-x64", kit), archive("source", source)]
    lines = [hashlib.sha256(p.read_bytes()).hexdigest() + "  " + p.name for p in releases]
    (DIST / "SHA256SUMS").write_bytes(("\n".join(lines) + "\n").encode())
    print(*lines, sep="\n")


if __name__ == "__main__":
    main()
