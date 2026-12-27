"""Writes THIRD_PARTY_LICENSES and the Android copy from the original license texts.

Run it again when a bundled component changes. The Chromium notices come from the "LICENSES.chromium.html"
that ships with any Electron app (VS Code, for example), because Chromium publishes no plain list.

    python third_party_licenses.py <LICENSES.chromium.html>

The licenses of the Rust programs are collected during the build, see rust_licenses.py.
"""
import html
import re
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LINE = "=" * 80
RAW = "https://raw.githubusercontent.com/"
SPDX = RAW + "spdx/license-list-data/main/text/"

# What the prebuilt host, client and library contain of Chromium. Rather one too many than one too few.
CHROMIUM = """Abseil|abseil|Alliance for Open Media Video Codec|Almost Native Graphics Layer Engine|ARM_NEON_2_x86_SSE
base64|bitflags|BoringSSL|Brotli|bytemuck|bytes|cfg-if|CityHash|Compact Encoding Detection|compiler-rt|cpu_features
cpuinfo|Crashpad|CRC32C|cxx|dav1d is an AV1 decoder :)|DFA UTF-8 Decoder|dragonbox|Expat XML Parser|FarmHash|fast_float
ffmpeg|fft|Fiat-Crypto: Synthesizing Correct-by-Construction Code for Cryptographic Primitives|flac|foldhash|FreeType
2-dim General Purpose FFT (Fast Fourier/Cosine/Sine Transform) Package
General Purpose FFT (Fast Fourier/Cosine/Sine Transform) Package|Google Double Conversion
google-glog's symbolization library|harfbuzz|hashbrown|Headers for DirectX APIs.
Highway: C++ library for SIMD|icu|In line A-law and u-law conversion routines|ipcz|itoa|JSON for Modern C++|jsoncpp|lazy_static
libc|libcxx|libcxxabi|libjingle XMPP and xmllite libraries|libjpeg-turbo|libm|libsrtp|libunwind|libvpx|libxml|libyuv|llvm-libc|log
LevelDB: A Fast Persistent Key-Value Store|memchr|miniz_oxide|modp base64 decoder|Mozilla Personal Security Manager
Mozilla Windows Cert code|murmur3|Netscape Portable Runtime (NSPR)|once_cell|OpenH264|opus|Paul Hsieh's SuperFastHash
Perfetto|PFFFT: a pretty fast FFT.|png|Protocol Buffers|Protocol Buffers [Lite]|QUICHE|qr_code|rapidhash
re2 - an efficient, principled regular expression library|Recurrent neural network for audio noise reduction|rustversion|ryu
scopeguard|serde|serde_core|serde_json|serde_json_lenient|SHA-2|simdutf unicode transcoder|Skia|smallvec
Snappy: A fast compressor/decompressor|spl sqrt floor|SQLite|sqlite|static_assertions
The Chromium Project|The ITU G.722 codec, encode and decode part.|Unicode Common Locale Data Repository|url_parse|WebRTC
Windows Template Library (WTL)|WebM container parser and writer.|zlib|Zstandard"""
CHROMIUM = set(re.split(r"[|\n]", CHROMIUM)) - {"SHA-2"}

INTRO = """DialPOS Support is published by KDNY.

It is based on QuickDesk and contains other software made by third parties. This file lists that software with
its copyright notices and licenses. The rights of these authors are not affected by the DialPOS Support name.
"""

QT = """DialPOS Support uses the Qt framework, version 6.8.3, under the GNU Lesser General Public License version 3.
Copyright (C) The Qt Company Ltd. and other contributors.

Qt is not modified. It is linked dynamically: the Qt6*.dll files and the plugins in the program folder can be
replaced by your own compatible build of Qt. You may modify them and reverse engineer the combination to debug
such changes.

Source code of Qt 6.8.3: https://download.qt.io/archive/qt/6.8/6.8.3/
Code of others inside Qt, with its licenses: https://doc.qt.io/qt-6.8/licenses-used-in-qt.html

The LGPL version 3, with the GPL version 3 it refers to, is printed at the end of this file.
"""

FFMPEG = """DialPOS Support uses FFmpeg libraries (avcodec-61.dll, avformat-61.dll, avutil-59.dll, swresample-5.dll,
swscale-8.dll) under the GNU Lesser General Public License version 2.1 or later. They come unmodified with Qt 6.8.3
and are linked dynamically, so you can replace them by your own compatible build.

Copyright (c) 2000-2024 the FFmpeg developers.
Source code: https://ffmpeg.org/releases/ and https://download.qt.io/archive/qt/6.8/6.8.3/

The remote desktop programs also contain parts of FFmpeg as built by Chromium 140, see "ffmpeg (in Chromium)".
Source code: https://chromium.googlesource.com/chromium/third_party/ffmpeg and
https://github.com/barry-ran/quickdesk-remoting

The LGPL version 2.1 is printed at the end of this file.
"""

MICROSOFT = """The Microsoft Visual C++ runtime (msvcp140*.dll, vcruntime140*.dll), d3dcompiler_47.dll and dxil.dll are
redistributable components of Microsoft Visual Studio and the Windows SDK, distributed under their license terms.
Copyright (c) Microsoft Corporation. All rights reserved.

The Segoe Fluent Icons font is Copyright (c) Microsoft Corporation, distributed under its own license terms.
"""


def get(url):
    with urllib.request.urlopen(url, timeout=60) as answer:
        text = answer.read().decode("utf-8-sig").replace("\r\n", "\n")
    return f"{text.strip()}\n\nSource: {url}\n"


def chromium_parts(path, wanted, owner):
    """One section per notice of the wanted projects. Projects with the same text share it."""
    page = Path(path).read_text(encoding="utf-8")
    texts, found = {}, set()
    for part in page.split('<div class="product">')[1:]:
        title = html.unescape(re.search(r'class="title">([^<]*)', part)[1]).strip()
        if title not in wanted:
            continue
        found.add(title)
        home = re.search(r'class="homepage"><a href="([^"]*)"', part)
        text = html.unescape(re.sub(r"<[^>]+>", "", re.search(r"<pre>(.*?)</pre>", part, re.S)[1])).strip("\n")
        text = "\n".join(line.rstrip() for line in text.replace("\r", "").replace("\f", "").split("\n"))
        texts.setdefault(text, {})[title] = html.unescape(home[1]) if home else ""
    if wanted - found:
        sys.exit(f"not in the Chromium list: {sorted(wanted - found)}")
    sections = []
    for text, names in texts.items():
        homes = "\n".join(sorted({url for url in names.values() if url}))
        sections.append((f"{', '.join(sorted(names, key=str.lower))} (in {owner})", f"{homes}\n\n{text}"))
    return sorted(sections, key=lambda section: section[0].lower())


def write(path, sections):
    parts = [INTRO]
    for title, text in sections:
        parts.append(f"{LINE}\n{title}\n{LINE}\n\n{text.strip()}\n")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(parts), encoding="utf-8", newline="\n")
    print(f"{path}: {len(sections)} sections, {path.stat().st_size} bytes")


def main(chromium_page):
    old = (ROOT / "LICENSE").read_text(encoding="utf-8")
    quickdesk = ("QuickDesk", "DialPOS Support is a modified version of QuickDesk "
                 "(https://github.com/barry-ran/QuickDesk).\n\n" + old)
    chromium = ("Chromium and Chromium Remoting",
                "The remote desktop programs come from quickdesk-remoting (https://github.com/barry-ran/quickdesk-remoting),"
                "\nwhich is based on Chromium Remoting.\n\n" + get(RAW + "chromium/chromium/main/LICENSE"))
    apache = ("Apache License 2.0", get(SPDX + "Apache-2.0.txt"))

    write(ROOT / "THIRD_PARTY_LICENSES", [
        quickdesk,
        chromium,
        ("Qt", QT),
        ("FFmpeg", FFMPEG),
        ("PCRE2 (in Qt)", get(RAW + "PCRE2Project/pcre2/pcre2-10.44/LICENCE")),
        ("spdlog", get(RAW + "gabime/spdlog/v1.x/LICENSE")),
        ("fmt (in spdlog)", get(RAW + "fmtlib/fmt/11.0.2/LICENSE")),
        ("RapidOCR", "RapidOcrOnnx.dll (https://github.com/RapidAI/RapidOcrOnnx) reads text on the screen.\n"
                     "Licensed under the Apache License 2.0, printed at the end of this file."),
        ("PaddleOCR models", "The files in the models folder.\nCopyright (c) 2016 PaddlePaddle Authors. All Rights Reserved."
                             "\nLicensed under the Apache License 2.0, printed at the end of this file."
                             "\nSource: https://github.com/PaddlePaddle/PaddleOCR"),
        ("ONNX Runtime (in RapidOCR)", get(RAW + "microsoft/onnxruntime/main/LICENSE")),
        ("OpenCV (in RapidOCR)", get(RAW + "opencv/opencv/4.11.0/COPYRIGHT") +
         "\nLicensed under the Apache License 2.0, printed at the end of this file."),
        ("Clipper (in RapidOCR)", "Copyright (c) Angus Johnson 2010-2017. http://www.angusj.com\n\n" + get(SPDX + "BSL-1.0.txt")),
        ("Rust libraries", "DialPOS-Support-MCP.exe, DialPOS-Support-Skill-Host.exe and the programs in the skills folder"
                           "\nare written in Rust. The file RUST_LICENSES.txt in the licenses folder lists their libraries."),
        ("Microsoft components", MICROSOFT),
        *chromium_parts(chromium_page, CHROMIUM, "Chromium"),
        apache,
        ("GNU Lesser General Public License version 2.1", get(SPDX + "LGPL-2.1-only.txt")),
        ("GNU Lesser General Public License version 3", get(SPDX + "LGPL-3.0-only.txt")),
    ])

    # Flutter collects the notices of the Dart packages itself. These are the parts it does not know about.
    mobile = CHROMIUM & set("""Abseil|abseil|Alliance for Open Media Video Codec|BoringSSL|dav1d is an AV1 decoder :)|fft
General Purpose FFT (Fast Fourier/Cosine/Sine Transform) Package|In line A-law and u-law conversion routines|jsoncpp
libsrtp|libvpx|libyuv|OpenH264|opus|PFFFT: a pretty fast FFT.|Protocol Buffers|Protocol Buffers [Lite]
Recurrent neural network for audio noise reduction|spl sqrt floor|The ITU G.722 codec, encode and decode part.
libcxx|libcxxabi|WebRTC""".replace("\n", "|").split("|"))
    write(ROOT / "quickdesk-android/assets/THIRD_PARTY_LICENSES", [
        quickdesk,
        chromium,
        ("Shizuku API", get(RAW + "RikkaApps/Shizuku-API/master/LICENSE")),
        *chromium_parts(chromium_page, mobile, "WebRTC"),
    ])


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
