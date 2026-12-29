#!/usr/bin/env python3

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "app"
KRW = ROOT.parent / "sources" / "krw"


def read(path: Path) -> str:
    return path.read_text(errors="strict")


def main() -> None:
    project = read(ROOT / "Demo.xcodeproj" / "project.pbxproj")
    assert "PRODUCT_BUNDLE_IDENTIFIER = com.forcequit.demo;" in project
    assert "name = Demo;" in project
    assert "DEVELOPMENT_TEAM" not in project
    assert "/Users/" not in project
    assert "../sources/krw" in project
    assert "../sources/kaslr" in project
    assert "kaslr_slide.c in Sources" in project
    assert "kernel_layout.c in Sources" in project
    assert "target.m in Sources" in project
    assert "target_profile" not in project
    assert "device_profiles" not in project
    assert "grabkernel.m in Sources" in project
    assert "libkrw_conformance" not in project
    assert "krw_private.h" in project
    assert "krw_private.m in Sources" in project
    assert "krw_ane_read.m in Sources" in project
    assert "krw_ane_write.m in Sources" in project
    assert "krw_socket.m in Sources" in project
    assert "krw_bulk.m in Sources" in project
    assert "krw_util.m in Sources" in project
    assert (KRW / "krw.m").is_file()

    runner = read(APP / "demo_run.m")
    targets = read(APP / "demo_target.m")
    lease = read(APP / "bulk_session_lease.m")
    private = read(KRW / "krw_private.m")
    bulk = read(KRW / "krw_bulk.m")
    for value in ("hw.machine", "kern.osversion", "iPhone", "24A", "24B"):
        assert value not in targets
    for value in (
        "RCDemoResolveTarget",
        "RCDemoResolveProcByPID",
        "RCDemoResolveTaskForProc",
        "stack.threadMutexOffset",
        "stack.threadCtidOffset",
    ):
        assert value in targets
    assert "RCDemoResolveTarget" in runner
    assert "krw_duo_remote_call" in runner
    assert "krw_duo_getpid" in runner
    assert "RCGetPIDSelfTestRun" in runner
    assert "--rc-getpid-only" in read(APP / "content_view.swift")
    assert "krw_deinit" in runner
    assert "bulk_session.open" in lease
    assert "bulk ANE session is unavailable" not in private
    assert "selectRuntimePrimitives" in bulk

    duo = read(APP / "remotecall" / "duo_milestone.m")
    legacy = read(APP / "remotecall.m")
    layout = read(APP / "remotecall" / "layout.h")
    for invariant in (
        "RCPrepareCrossProcessExceptionReply",
        "RCThreadInMachException",
        "no-ptrauth",
        "handler=cleared",
        "selected_ports=0",
        "post-handler-clear",
        "krw_duo_remote_call",
        "restore=outer-run-loop",
        "RCFindTROStackSignature",
    ):
        assert invariant in duo
    assert "RCDemoCurrentLayout" in layout
    assert "0xffff" not in layout
    assert "allproc" not in legacy
    assert "RC_LR_AFTER_MTX_LOCK" not in legacy
    assert "rc_find_cpu_ast" in legacy
    assert "arm_thread_state64_set_pc_fptr(callState, callFn)" in legacy
    assert "arm_thread_state64_set_lr_fptr(callState, exitFn)" in legacy
    assert "ptrauth_strip" in legacy
    assert "callMon" not in legacy
    assert "rc_tro_belongs_to_thread" not in legacy
    assert "stack.taskExcGuardOffset" in read(APP / "demo_target.m")
    assert "stack.exceptionActionSize" in read(APP / "demo_target.m")
    assert "threadChain == 0x3f8" not in read(APP / "demo_target.m")
    assert "RCPointerForAccess(\n        descriptor" in targets
    assert "descriptor | UINT64_C(0x00ff000000000000)" not in targets
    assert "krw_uses_socket_carrier" in duo
    assert "krw_kwrite64_exact_noreadback" in read(
        APP / "remotecall" / "duo_worker_io.m")

    print("PASS")


if __name__ == "__main__":
    main()
