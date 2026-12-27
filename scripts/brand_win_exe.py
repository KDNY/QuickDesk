"""Writes the DialPOS Support name into the file properties of programs we don't compile ourselves.

Task Manager and Explorer show these texts. The host and client come prebuilt with one block per language,
and the Rust helpers come with none. All blocks are replaced by a single English one.

The host also loads its library under our name. Both names have the same length, so nothing in the file moves.

    python brand_win_exe.py <folder> <version>
"""
import ctypes
import struct
import sys
from ctypes import wintypes
from pathlib import Path

COPYRIGHT = "Copyright (c) 2026 KDNY and its licensors. See Third-Party Licenses."
OLD_LIBRARY = b"quickdesk_core.dll\0"
LIBRARY = b"dialpos_engine.dll\0"
FILES = {
    "DialPOS-Support-Host.exe": "DialPOS Support Host",
    "DialPOS-Support-Client.exe": "DialPOS Support Client",
    "dialpos_engine.dll": "DialPOS Support Host Library",
    "DialPOS-Support-MCP.exe": "DialPOS Support AI Connector",
    "DialPOS-Support-Skill-Host.exe": "DialPOS Support Skill Host",
}
RT_VERSION = 16
ENGLISH_US = 0x0409

kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
ENUM_PROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HMODULE, ctypes.c_void_p, ctypes.c_void_p,
                               wintypes.WORD, ctypes.c_void_p)
kernel32.LoadLibraryExW.restype = wintypes.HMODULE
kernel32.LoadLibraryExW.argtypes = [wintypes.LPCWSTR, wintypes.HANDLE, wintypes.DWORD]
kernel32.FreeLibrary.argtypes = [wintypes.HMODULE]
kernel32.EnumResourceLanguagesW.argtypes = [wintypes.HMODULE, ctypes.c_void_p, ctypes.c_void_p, ENUM_PROC,
                                            ctypes.c_void_p]
kernel32.BeginUpdateResourceW.restype = wintypes.HANDLE
kernel32.BeginUpdateResourceW.argtypes = [wintypes.LPCWSTR, wintypes.BOOL]
kernel32.UpdateResourceW.argtypes = [wintypes.HANDLE, ctypes.c_void_p, ctypes.c_void_p, wintypes.WORD,
                                     ctypes.c_char_p, wintypes.DWORD]
kernel32.EndUpdateResourceW.argtypes = [wintypes.HANDLE, wintypes.BOOL]


def check(ok):
    if not ok:
        raise ctypes.WinError(ctypes.get_last_error())


def block(key, value=b"", text=False, children=()):
    """One node of a VERSIONINFO resource: every part starts on a 4-byte boundary."""
    def pad(data):
        return data + b"\0" * (-len(data) % 4)

    body = pad(b"\0" * 6 + (key + "\0").encode("utf-16-le")) + value
    for child in children:
        body = pad(body) + child
    return struct.pack("<HHH", len(body), len(value) // 2 if text else len(value), int(text)) + body[6:]


def version_info(name, description, version):
    major, minor, patch, build = (int(part) for part in version.split("."))
    fixed = struct.pack("<13I", 0xFEEF04BD, 0x10000, major << 16 | minor, patch << 16 | build,
                        major << 16 | minor, patch << 16 | build, 0x3F, 0, 0x40004,
                        2 if name.endswith(".dll") else 1, 0, 0, 0)
    texts = {
        "CompanyName": "KDNY",
        "FileDescription": description,
        "FileVersion": version,
        "LegalCopyright": COPYRIGHT,
        "OriginalFilename": name,
        "ProductName": "DialPOS Support",
        "ProductVersion": version,
    }
    strings = [block(key, (value + "\0").encode("utf-16-le"), text=True) for key, value in texts.items()]
    return block("VS_VERSION_INFO", fixed, children=[
        block("StringFileInfo", text=True, children=[block("040904b0", text=True, children=strings)]),
        block("VarFileInfo", text=True, children=[block("Translation", struct.pack("<HH", ENGLISH_US, 1200))]),
    ])


def languages(path):
    found = []
    module = kernel32.LoadLibraryExW(str(path), None, 0x22)  # as data, nothing in it runs
    check(module)
    kernel32.EnumResourceLanguagesW(module, RT_VERSION, 1,
                                    ENUM_PROC(lambda _m, _t, _n, language, _p: found.append(language) or True), None)
    kernel32.FreeLibrary(module)
    return found


def brand(path, version):
    old = languages(path)
    update = kernel32.BeginUpdateResourceW(str(path), False)
    check(update)
    for language in old:
        check(kernel32.UpdateResourceW(update, RT_VERSION, 1, language, None, 0))
    data = version_info(path.name, FILES[path.name], version)
    check(kernel32.UpdateResourceW(update, RT_VERSION, 1, ENGLISH_US, data, len(data)))
    check(kernel32.EndUpdateResourceW(update, False))
    print(f"[*] {path.name}: {FILES[path.name]}")


def rename_library(path):
    """In the host this is the import, in the library its own export name. Each has it exactly once."""
    data = path.read_bytes()
    if data.count(OLD_LIBRARY) != 1:
        sys.exit(f"{path.name}: expected {OLD_LIBRARY[:-1].decode()} once, found it {data.count(OLD_LIBRARY)} times")
    path.write_bytes(data.replace(OLD_LIBRARY, LIBRARY))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    for file_name in ("DialPOS-Support-Host.exe", "dialpos_engine.dll"):
        rename_library(Path(sys.argv[1]) / file_name)
    for file_name in FILES:
        brand(Path(sys.argv[1]) / file_name, sys.argv[2])
