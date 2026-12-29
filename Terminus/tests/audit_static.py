#!/usr/bin/env python3

import hashlib
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
KRW = ROOT / "sources" / "krw"

TEMPLATES = {
    "read_template.hwx": "40105d616b233d7cc629b5ab58f213d419ae00c2840d3d5771ce337b08cb1e24",
    "read_h12_template.hwx": "d877368e572f5f2fb95f4a4597ad199b2cae84e4f7d574418e3272fc045bd20b",
    "read_h13_template.hwx": "729e2cea6e95b2676c1d5c30de811eebe6846a95b49421a5ca2e503ca7009802",
    "read_s6_template.hwx": "51f58675461f9581c129241d1a24dd031802d291e31c96b8470df7eb5407ba9a",
    "read_s9_template.hwx": "87ded250e2962d0ca0831c8c9eb0a189481e6522b9f509feba7fcc4625a0ad91",
    "write_max_template.hwx": "e42142a4703dc6f575eda8ce3b3044a77a4b35b51b22a731455c3585d188e280",
    "write_exact6_template.hwx": "8c176a4379c7c7ad30558ba5452c3f1f573f7b3bb430ddff48ae14a08cc8b636",
    "zero_template.hwx": "2b75edc7f48c90260ede274c2934d835d4e3f9b918fd11e82a9aca9c5af44d63",
    "zero_h12_template.hwx": "f2bd0dbb4838a10763c8ba381cbedc551528b7c7dc40f285e0e1fd6e2fad16dc",
    "zero_h18_template.hwx": "c12e9328a4a7a0c16a402ad9a9706ba77c3a480853ebaab8f4db116c8747b83d",
    "zero_s6_template.hwx": "033b23a9b4f4d9cca3fd2621b0ffca87e0aa706f16e91f66a9d2d991206ff931",
    "zero_s9_template.hwx": "9c04e4cff00cd8635cbf1cb25544193eb613a52d53461d7d3206fe166ff65cfe",
}


def read(path: Path) -> str:
    return path.read_text(errors="strict")


def main() -> None:
    for name, digest in TEMPLATES.items():
        data = (ROOT / "resources" / name).read_bytes()
        assert hashlib.sha256(data).hexdigest() == digest

    public = read(KRW / "krw.h")
    target = read(KRW / "target.m")
    transport = read(KRW / "transport.m")
    socket = read(KRW / "krw_socket.m")
    kernel_layout = read(ROOT / "sources" / "kaslr" / "kernel_layout.c")
    project = read(ROOT / "Terminus.xcodeproj" / "project.pbxproj")
    runtime = "".join(read(path) for path in KRW.glob("*.m"))

    assert public.count("FOUNDATION_EXPORT") == 7
    assert all(name in public for name in (
        "krw_init", "krw_kreadbuf", "krw_kwritebuf"))
    assert "target_profile" not in project
    assert "device_profiles" not in project
    assert "/Users/" not in project
    assert "DEVELOPMENT_TEAM" not in project
    assert not (KRW / "target_profile.m").exists()
    assert not (KRW / "libkrw_conformance.m").exists()

    for identity in (
        "iPad16,1", "iPhone12,1", "iPhone12,3", "iPhone12,5",
        "iPhone12,8", "iPhone19,2", "iPhone19,4",
        "24A446", "24B156", "24A94425", "24C65",
    ):
        assert identity not in target + transport

    for removed in (
        "KRWTargetProfileFind", "krw_run_probe", "runProofWithError",
        "KRW_SEED_SLIDE", "krw-load-journal.txt", "--krw-proof",
        "--zero-only", "--max-only", "--exact-only",
    ):
        assert removed not in runtime + target + transport

    assert "KRWFindTaskExcGuard" in kernel_layout
    assert "remoteCallTaskExcGuardOffset" in kernel_layout
    assert "remoteCallExceptionActionSize" in kernel_layout
    assert "SocketPreflightPointer(raw, vaBits)" in socket
    assert "SocketPreflightPointer(descriptor, vaBits)" in socket
    assert "SocketCanonicalPointer(\n                descriptor" not in socket
    assert "IsSocketAperturePointer" in socket
    assert "vaBits == 42 ? UINT64_C(0x3f)" in socket
    assert "raw & tagMask" in socket
    assert "addressPrefix == 0xfffffe" in target

    with tempfile.TemporaryDirectory(prefix="terminus-layout-tests-") as temp:
        binary = Path(temp) / "runtime-layout-tests"
        subprocess.run([
            "clang", "-std=gnu17", "-fobjc-arc",
            "-Wall", "-Wextra", "-Werror",
            "-framework", "Foundation",
            "-I", str(KRW),
            "-I", str(ROOT / "sources" / "kaslr"),
            str(ROOT / "tests" / "runtime_layout_tests.m"),
            str(KRW / "hwx_layout.m"),
            str(KRW / "target.m"),
            str(ROOT / "sources" / "kaslr" / "kernel_layout.c"),
            "-o", str(binary),
        ], check=True)
        subprocess.run([str(binary), str(ROOT / "resources")], check=True)
    print("PASS")


if __name__ == "__main__":
    main()
