#!/usr/bin/env python3
"""Walk a Windows parent-process chain using Win32 Toolhelp32 + GetProcessTimes.

Usage: fm-win-ancestry.py <start-winpid>

Prints one "pid<TAB>executable" line per hop, innermost first (up to 16 hops).
Enforces parent creation_time <= child creation_time via GetProcessTimes so a
reissued Windows PID after an exited parent can never be adopted as an ancestor.
Uses only the Python standard library and kernel32.dll (no WMI or PowerShell).
"""

import ctypes
import ctypes.wintypes as wt
import sys

TH32CS_SNAPPROCESS = 0x00000002
PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
MAX_PATH = 260
INVALID_HANDLE_VALUE = ctypes.c_void_p(-1).value


class PROCESSENTRY32W(ctypes.Structure):
    _fields_ = [
        ("dwSize", wt.DWORD),
        ("cntUsage", wt.DWORD),
        ("th32ProcessID", wt.DWORD),
        ("th32DefaultHeapID", ctypes.c_void_p),
        ("th32ModuleID", wt.DWORD),
        ("cntThreads", wt.DWORD),
        ("th32ParentProcessID", wt.DWORD),
        ("pcPriClassBase", wt.LONG),
        ("dwFlags", wt.DWORD),
        ("szExeFile", wt.WCHAR * MAX_PATH),
    ]


def filetime_to_int(ft):
    return (ft.dwHighDateTime << 32) | ft.dwLowDateTime


def query_process_details(kernel32, pid):
    """Return (full_path_or_None, creation_time_or_None) for live pid."""
    handle = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid)
    if not handle:
        return None, None
    try:
        ct = wt.FILETIME()
        et = wt.FILETIME()
        kt = wt.FILETIME()
        ut = wt.FILETIME()
        ctime = None
        if kernel32.GetProcessTimes(
            handle,
            ctypes.byref(ct),
            ctypes.byref(et),
            ctypes.byref(kt),
            ctypes.byref(ut),
        ):
            ctime = filetime_to_int(ct)
        buf_len = wt.DWORD(32768)
        buf = ctypes.create_unicode_buffer(buf_len.value)
        path = None
        if kernel32.QueryFullProcessImageNameW(handle, 0, buf, ctypes.byref(buf_len)):
            path = buf.value
        return path, ctime
    finally:
        kernel32.CloseHandle(handle)


def main():
    if sys.platform != "win32" or len(sys.argv) != 2:
        return 1
    try:
        cur = int(sys.argv[1])
    except ValueError:
        return 1
    if cur <= 0:
        return 1

    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.CreateToolhelp32Snapshot.argtypes = [wt.DWORD, wt.DWORD]
    kernel32.CreateToolhelp32Snapshot.restype = wt.HANDLE
    kernel32.Process32FirstW.argtypes = [wt.HANDLE, ctypes.POINTER(PROCESSENTRY32W)]
    kernel32.Process32FirstW.restype = wt.BOOL
    kernel32.Process32NextW.argtypes = [wt.HANDLE, ctypes.POINTER(PROCESSENTRY32W)]
    kernel32.Process32NextW.restype = wt.BOOL
    kernel32.OpenProcess.argtypes = [wt.DWORD, wt.BOOL, wt.DWORD]
    kernel32.OpenProcess.restype = wt.HANDLE
    kernel32.CloseHandle.argtypes = [wt.HANDLE]
    kernel32.CloseHandle.restype = wt.BOOL
    kernel32.GetProcessTimes.argtypes = [
        wt.HANDLE,
        ctypes.POINTER(wt.FILETIME),
        ctypes.POINTER(wt.FILETIME),
        ctypes.POINTER(wt.FILETIME),
        ctypes.POINTER(wt.FILETIME),
    ]
    kernel32.GetProcessTimes.restype = wt.BOOL
    kernel32.QueryFullProcessImageNameW.argtypes = [
        wt.HANDLE,
        wt.DWORD,
        wt.LPWSTR,
        ctypes.POINTER(wt.DWORD),
    ]
    kernel32.QueryFullProcessImageNameW.restype = wt.BOOL

    snap = kernel32.CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0)
    if snap == INVALID_HANDLE_VALUE or not snap:
        return 1
    procs = {}
    try:
        entry = PROCESSENTRY32W()
        entry.dwSize = ctypes.sizeof(PROCESSENTRY32W)
        if kernel32.Process32FirstW(snap, ctypes.byref(entry)):
            while True:
                procs[entry.th32ProcessID] = (entry.th32ParentProcessID, entry.szExeFile)
                if not kernel32.Process32NextW(snap, ctypes.byref(entry)):
                    break
    finally:
        kernel32.CloseHandle(snap)

    seen = set()
    child_ctime = None
    printed = False
    for _ in range(16):
        if cur <= 0 or cur in seen or cur not in procs:
            break
        seen.add(cur)
        ppid, exe_name = procs[cur]
        full_path, ctime = query_process_details(kernel32, cur)
        if child_ctime is not None and ctime is not None and ctime > child_ctime:
            # Parent started after child: Windows reissued an exited parent's PID.
            break
        name = (full_path or exe_name or "").replace("\t", " ").replace("\r", "").replace("\n", "")
        if name:
            print(f"{cur}\t{name}")
            printed = True
        child_ctime = ctime if ctime is not None else child_ctime
        cur = ppid
    return 0 if printed else 1


if __name__ == "__main__":
    sys.exit(main())
