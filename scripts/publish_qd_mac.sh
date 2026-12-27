#!/bin/bash

echo
echo
echo "---------------------------------------------------------------"
echo "check ENV"
echo "---------------------------------------------------------------"

if [ -z "$ENV_QT_PATH" ]; then
    ENV_QT_PATH="/Users/kun.ran/Qt/6.8.6"
fi
echo "ENV_QT_PATH: $ENV_QT_PATH"

{
    cd "$(dirname "$0")"
    script_path=$(pwd)
    cd - > /dev/null
} &> /dev/null

old_cd=$(pwd)
cd "$(dirname "$0")"

build_mode=Release
arch=arm64
errno=1

echo
echo
echo "---------------------------------------------------------------"
echo "parse arguments"
echo "---------------------------------------------------------------"

while [ $# -gt 0 ]; do
    case "$(echo "$1" | tr '[:upper:]' '[:lower:]')" in
        debug)   build_mode=Debug ;;
        release) build_mode=Release ;;
        arm64|arm)      arch=arm64 ;;
        x64|x86_64|intel) arch=x64 ;;
    esac
    shift
done

echo "[*] arch: $arch"
echo "[*] build mode: $build_mode"
echo

qt_mac_path="$ENV_QT_PATH/macos"
publish_path="$script_path/../publish/$build_mode"
release_path="$script_path/../output/$arch/$build_mode"
if [ "$arch" = "x64" ]; then
    src_out_path="$script_path/../../src/out/$build_mode-x64"
else
    src_out_path="$script_path/../../src/out/$build_mode"
fi

echo "[*] Qt macOS path: $qt_mac_path"
echo "[*] publish path: $publish_path"
echo "[*] output path: $release_path"
echo "[*] src/out path: $src_out_path"
echo

export PATH="$qt_mac_path/bin:$PATH"

echo
echo
echo "---------------------------------------------------------------"
echo "begin publish"
echo "---------------------------------------------------------------"

if [ ! -d "$release_path" ]; then
    echo "[!] error: output path does not exist: $release_path"
    echo "[!] please run build_qd_mac.sh $build_mode first"
    cd "$old_cd"
    exit 1
fi

if [ -d "$publish_path" ]; then
    echo "[*] cleaning old publish dir..."
    xattr -rc "$publish_path" 2>/dev/null
    rm -rf "$publish_path"
fi
echo "[*] creating publish dir: $publish_path"
mkdir -p "$publish_path"

# The name people see in Finder, the Dock and the permission questions.
app_path="$publish_path/DialPOS Support.app"
echo "[*] copying QuickDesk.app..."
cp -R "$release_path/QuickDesk.app" "$app_path"

macos_dir="$app_path/Contents/MacOS"
frameworks_dir="$app_path/Contents/Frameworks"
resources_dir="$app_path/Contents/Resources"
mkdir -p "$resources_dir"

echo "[*] copying host and client..."
thirdparty_path="$script_path/../QuickDesk/3rdparty/quickdesk-remoting/$arch"
echo "[*] 3rdparty path: $thirdparty_path"
mkdir -p "$frameworks_dir"

if [ -d "$src_out_path/quickdesk_host.app" ]; then
    cp -R "$src_out_path/quickdesk_host.app" "$frameworks_dir/"
    echo "[*] copied quickdesk_host.app from src/out"
elif [ -d "$thirdparty_path/quickdesk_host.app" ]; then
    cp -R "$thirdparty_path/quickdesk_host.app" "$frameworks_dir/"
    echo "[*] copied quickdesk_host.app from 3rdparty"
else
    echo "[!] warning: quickdesk_host.app not found"
fi

if [ -f "$src_out_path/quickdesk_client" ]; then
    cp "$src_out_path/quickdesk_client" "$frameworks_dir/"
    echo "[*] copied quickdesk_client from src/out"
elif [ -f "$thirdparty_path/quickdesk_client" ]; then
    cp "$thirdparty_path/quickdesk_client" "$frameworks_dir/"
    echo "[*] copied quickdesk_client from 3rdparty"
else
    echo "[!] warning: quickdesk_client not found"
fi

if [ -f "$src_out_path/icudtl.dat" ]; then
    cp "$src_out_path/icudtl.dat" "$resources_dir/"
    echo "[*] copied icudtl.dat to QuickDesk.app Resources from src/out"
elif [ -f "$thirdparty_path/icudtl.dat" ]; then
    cp "$thirdparty_path/icudtl.dat" "$resources_dir/"
    echo "[*] copied icudtl.dat to QuickDesk.app Resources from 3rdparty"
else
    echo "[!] warning: icudtl.dat not found"
fi

# Copy MCP bridge
echo "[*] copying quickdesk-mcp..."
mcp_output="$script_path/../output/$arch/$build_mode/quickdesk-mcp"
if [ -f "$mcp_output" ]; then
    cp "$mcp_output" "$frameworks_dir/"
    echo "[*] copied quickdesk-mcp from output"
else
    echo "[!] warning: quickdesk-mcp not found (run build_mcp_mac.sh first)"
fi
echo

# Copy skill-host and built-in skills
echo "[*] copying the licenses..."
licenses_dir="$app_path/Contents/Resources/licenses"
mkdir -p "$licenses_dir"
cp "$script_path/../LICENSE" "$script_path/../THIRD_PARTY_LICENSES" "$licenses_dir/"
python3 "$script_path/rust_licenses.py" "$licenses_dir/RUST_LICENSES.txt" \
    "$script_path/../quickdesk-mcp/Cargo.toml" "$script_path/../quickdesk-skill-host/Cargo.toml" || exit 1

echo "[*] copying quickdesk-skill-host..."
skill_host_output="$script_path/../output/$arch/$build_mode/quickdesk-skill-host"
if [ -f "$skill_host_output" ]; then
    cp "$skill_host_output" "$frameworks_dir/"
    echo "[*] copied quickdesk-skill-host from output"
else
    echo "[!] warning: quickdesk-skill-host not found (run build_skill_host_mac.sh first)"
fi

echo "[*] copying built-in skills..."
# Apple's bundle convention requires Contents/Frameworks/ to contain only
# frameworks / dylibs / executables. The skills directory holds mixed
# content (Mach-O binaries + SKILL.md), which prevents codesign from
# sealing the bundle ("code has no resources but signature indicates they
# must be present") and triggers the "app is damaged" Gatekeeper error.
# Place it under Contents/Resources/ instead, which is the documented
# location for arbitrary application resources.
skills_output="$script_path/../output/$arch/$build_mode/skills"
if [ -d "$skills_output" ]; then
    mkdir -p "$resources_dir/skills"
    cp -R "$skills_output/"* "$resources_dir/skills/"
    echo "[*] copied skills directory to Contents/Resources/skills"
else
    echo "[!] warning: skills directory not found (run build_skill_host_mac.sh first)"
fi
echo

echo "[*] running macdeployqt..."
macdeployqt "$app_path" -qmldir="$script_path/../QuickDesk/qml"
if [ $? -ne 0 ]; then
    echo "[!] macdeployqt failed"
    cd "$old_cd"
    exit 1
fi

# Fix dylib dependencies that reference build-machine-only paths
rapidocr_dylib="$app_path/Contents/Frameworks/libRapidOcrOnnx.dylib"
if [ -f "$rapidocr_dylib" ]; then
    bad_dep=$(otool -L "$rapidocr_dylib" | grep "/usr/local/opt/llvm" | awk '{print $1}')
    if [ -n "$bad_dep" ]; then
        echo "[*] fixing libRapidOcrOnnx.dylib: removing build-machine dep ($bad_dep)"
        # Not libSystem: the library links it already, and macOS 15 refuses a library that links the same one twice.
        install_name_tool -change "$bad_dep" "/usr/lib/system/libunwind.dylib" "$rapidocr_dylib"
    fi
fi

echo "[*] cleaning unnecessary Qt dependencies..."

plugins_dir="$app_path/Contents/PlugIns"
frameworks_dir="$app_path/Contents/Frameworks"
resources_dir="$app_path/Contents/Resources"

# PlugIns
rm -rf "$plugins_dir/iconengines"
rm -rf "$plugins_dir/virtualkeyboard"
rm -rf "$plugins_dir/printsupport"
rm -rf "$plugins_dir/platforminputcontexts"
rm -rf "$plugins_dir/bearer"
rm -rf "$plugins_dir/qmltooling"
rm -rf "$plugins_dir/generic"

# imageformats - keep only jpeg
if [ -d "$plugins_dir/imageformats" ]; then
    echo "[*] cleaning imageformats..."
    rm -f "$plugins_dir/imageformats/libqgif.dylib"
    rm -f "$plugins_dir/imageformats/libqicns.dylib"
    rm -f "$plugins_dir/imageformats/libqico.dylib"
    rm -f "$plugins_dir/imageformats/libqmacheif.dylib"
    rm -f "$plugins_dir/imageformats/libqmacjp2.dylib"
    rm -f "$plugins_dir/imageformats/libqsvg.dylib"
    rm -f "$plugins_dir/imageformats/libqtga.dylib"
    rm -f "$plugins_dir/imageformats/libqtiff.dylib"
    rm -f "$plugins_dir/imageformats/libqwbmp.dylib"
    rm -f "$plugins_dir/imageformats/libqwebp.dylib"
fi

# sqldrivers - keep only sqlite
if [ -d "$plugins_dir/sqldrivers" ]; then
    echo "[*] cleaning sqldrivers (keep sqlite)..."
    for f in "$plugins_dir/sqldrivers/"*.dylib; do
        if [[ "$(basename "$f")" != *sqlite* ]]; then
            rm -f "$f"
        fi
    done
fi

# Frameworks - remove unnecessary styles and components
rm -rf "$frameworks_dir/QtVirtualKeyboard.framework"
rm -rf "$frameworks_dir/QtVirtualKeyboardSettings.framework"
rm -rf "$frameworks_dir/QtSvg.framework"
rm -rf "$frameworks_dir/QtQuickControls2FluentWinUI3StyleImpl.framework"
rm -rf "$frameworks_dir/QtQuickControls2Fusion.framework"
rm -rf "$frameworks_dir/QtQuickControls2FusionStyleImpl.framework"
rm -rf "$frameworks_dir/QtQuickControls2IOSStyleImpl.framework"
rm -rf "$frameworks_dir/QtQuickControls2Imagine.framework"
rm -rf "$frameworks_dir/QtQuickControls2ImagineStyleImpl.framework"
rm -rf "$frameworks_dir/QtQuickControls2Material.framework"
rm -rf "$frameworks_dir/QtQuickControls2MaterialStyleImpl.framework"
rm -rf "$frameworks_dir/QtQuickControls2Universal.framework"
rm -rf "$frameworks_dir/QtQuickControls2UniversalStyleImpl.framework"

# PlugIns/quick - remove unnecessary style and virtual keyboard plugins
echo "[*] cleaning unnecessary quick plugins..."
rm -f "$plugins_dir/quick/libqtquickcontrols2fluentwinui3styleimplplugin.dylib"
rm -f "$plugins_dir/quick/libqtquickcontrols2fluentwinui3styleplugin.dylib"
rm -f "$plugins_dir/quick/libqtquickcontrols2fusionstyleimplplugin.dylib"
rm -f "$plugins_dir/quick/libqtquickcontrols2fusionstyleplugin.dylib"
rm -f "$plugins_dir/quick/libqtquickcontrols2imaginestyleimplplugin.dylib"
rm -f "$plugins_dir/quick/libqtquickcontrols2imaginestyleplugin.dylib"
rm -f "$plugins_dir/quick/libqtquickcontrols2iosstyleimplplugin.dylib"
rm -f "$plugins_dir/quick/libqtquickcontrols2iosstyleplugin.dylib"
rm -f "$plugins_dir/quick/libqtquickcontrols2materialstyleimplplugin.dylib"
rm -f "$plugins_dir/quick/libqtquickcontrols2materialstyleplugin.dylib"
rm -f "$plugins_dir/quick/libqtquickcontrols2universalstyleimplplugin.dylib"
rm -f "$plugins_dir/quick/libqtquickcontrols2universalstyleplugin.dylib"
rm -f "$plugins_dir/quick/libqtvkbbuiltinstylesplugin.dylib"
rm -f "$plugins_dir/quick/libqtvkbcomponentsplugin.dylib"
rm -f "$plugins_dir/quick/libqtvkbhangulplugin.dylib"
rm -f "$plugins_dir/quick/libqtvkblayoutsplugin.dylib"
rm -f "$plugins_dir/quick/libqtvkbopenwnnplugin.dylib"
rm -f "$plugins_dir/quick/libqtvkbpinyinplugin.dylib"
rm -f "$plugins_dir/quick/libqtvkbplugin.dylib"
rm -f "$plugins_dir/quick/libqtvkbpluginsplugin.dylib"
rm -f "$plugins_dir/quick/libqtvkbsettingsplugin.dylib"
rm -f "$plugins_dir/quick/libqtvkbstylesplugin.dylib"
rm -f "$plugins_dir/quick/libqtvkbtcimeplugin.dylib"
rm -f "$plugins_dir/quick/libqtvkbthaiplugin.dylib"

echo "[*] cleaning unnecessary files..."
rm -rf "$app_path/Contents/MacOS/logs"
rm -rf "$app_path/Contents/MacOS/db"
rm -rf "$app_path/Contents/translations"

# Clean stale files that would break code signing
find "$frameworks_dir/quickdesk_host.app" -name "*.log" -delete 2>/dev/null

# macdeployqt creates symlinks under Contents/Resources/qml/QtQuick/Controls/<Style>/
# that point at Contents/PlugIns/quick/libqtquickcontrols2<style>*.dylib so the QML
# engine can pick up styles by name. We strip those style plugins above to slim the
# bundle, which leaves the symlinks dangling. `codesign --deep --strict` then trips
# over them with "No such file or directory" and the whole bundle is rejected as
# damaged. Remove every broken symlink before signing.
echo "[*] removing dangling symlinks left by Qt cleanup..."
removed_links=0
while IFS= read -r -d '' link; do
    if [ ! -e "$link" ]; then
        rm -f "$link"
        removed_links=$((removed_links + 1))
    fi
done < <(find "$app_path" -type l -print0 2>/dev/null)
echo "[*] removed $removed_links dangling symlink(s)"

# The part that shares the screen has its own name and icon in macOS settings.
host_app="$frameworks_dir/quickdesk_host.app"
if [ -d "$host_app" ]; then
    host_plist="$host_app/Contents/Info.plist"
    /usr/libexec/PlistBuddy \
        -c "Set :CFBundleIdentifier com.dialpos.support.host" \
        -c "Set :CFBundleName DialPOS Support" \
        -c "Set :NSMicrophoneUsageDescription DialPOS Support needs microphone access to capture audio for remote sessions." \
        "$host_plist" || { cd "$old_cd"; exit 1; }
    cp "$script_path/../QuickDesk/res/QuickDesk.icns" "$host_app/Contents/Resources/quickdesk_host.icns"
fi

# QD_SIGN_IDENTITY = "Developer ID Application: ..." makes a build that Apple can notarize.
# Without it the app is signed ad hoc, and only opens on another Mac after a warning.
sign_identity="${QD_SIGN_IDENTITY:--}"
if [ "$sign_identity" = "-" ]; then
    sign_options=(--timestamp=none)
else
    sign_options=(--timestamp --options runtime)
fi
app_entitlements="$script_path/../QuickDesk/res/mac_app.entitlements"
host_entitlements="$script_path/../QuickDesk/res/mac_host.entitlements"

# sign <file or bundle> [codesign options]; stops the script when signing fails.
sign() {
    local target="$1"
    shift
    codesign --force --sign "$sign_identity" "${sign_options[@]}" "$@" "$target" || {
        echo "[!] signing failed: $target"
        exit 1
    }
}

echo "[*] code signing (inside-out), identity: $sign_identity"
# Strict inside-out order is required so that codesign can seal the outer
# bundle. Any unsigned Mach-O found while sealing the parent will produce
# "code object is not signed at all" and the bundle ends up with
# "Sealed Resources=none", which Gatekeeper reports as "app is damaged".
#
# Order:
#   1. Mach-O resources under Contents/Resources/ (skills/*)
#   2. Plugin dylibs under Contents/PlugIns/
#   3. Loose dylibs and frameworks under Contents/Frameworks/
#   4. Helper executables and nested .app bundles under Contents/Frameworks/
#   5. The outer .app bundle (with --deep --strict self-verification)

sign_mach_o_tree() {
    local root="$1"
    [ -d "$root" ] || return 0
    while IFS= read -r -d '' bin; do
        case "$(file -b "$bin" 2>/dev/null)" in
            Mach-O*)
                sign "$bin"
                ;;
        esac
    done < <(find "$root" -type f -print0)
}

# 1) Mach-O binaries shipped as resources (built-in skills).
#    New crates under Contents/Resources/skills/ are picked up automatically.
sign_mach_o_tree "$resources_dir/skills"

# 2) Qt plugin dylibs.
sign_mach_o_tree "$plugins_dir"

# 3) Loose dylibs and frameworks at the top level of Frameworks/.
for library in "$frameworks_dir"/*.dylib "$frameworks_dir"/*.framework; do
    [ -e "$library" ] && sign "$library"
done

# 4) Helper executables and the nested host app.
for helper in quickdesk_client quickdesk-mcp quickdesk-skill-host; do
    [ -f "$frameworks_dir/$helper" ] && sign "$frameworks_dir/$helper"
done
[ -d "$host_app" ] && sign "$host_app" --entitlements "$host_entitlements"

# 5) Outer bundle. No --deep: it would sign the parts above again, with this app's entitlements.
sign "$app_path" --entitlements "$app_entitlements"

echo "[*] verifying signature (this MUST succeed or the dmg will be 'damaged')..."
if ! codesign --verify --deep --strict --verbose=2 "$app_path"; then
    echo "[!] code signature verification failed"
    cd "$old_cd"
    exit 1
fi
codesign -dv --verbose=2 "$app_path" 2>&1 | grep -E 'Sealed Resources|Identifier|Authority|Signature|flags' || true
echo "[*] code signing done"

echo
echo
echo "---------------------------------------------------------------"
echo "[*] publish finished!"
echo "---------------------------------------------------------------"
echo "[*] publish dir: $publish_path"
echo

cd "$old_cd"
exit 0
