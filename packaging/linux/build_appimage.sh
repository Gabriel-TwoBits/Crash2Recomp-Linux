#!/usr/bin/env bash
# Builds dist/Crash2Recomp-Linux-<version>-x86_64.AppImage: the launcher (PyInstaller,
# with its own Python and Qt), the Linux recompiler and the vendored framework.
#   _build/build_recompiler.sh
#   packaging/linux/build_appimage.sh --upstream-zip Crash2Recompiled-<version>-windows-x64.zip
# The official Windows release of the same version supplies the files this repository
# does not carry: the overlay tools, the licence texts and the data/userdata notes.
# It never contains a disc image, the game's executable, generated code or saves:
# the player builds the game from their own disc (packaging/linux/AppRun).
# Tools: python3 with venv, cmake/ninja/clang for the player's build, and appimagetool
# (APPIMAGETOOL=path, else downloaded into _build/tools).
set -euo pipefail
cd -- "$(dirname -- "$0")/../.."

APPIMAGETOOL_URL=https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage
ICON_SIZE_PX=256
# Upstream copies these from its own release tooling, not from this repository.
UPSTREAM_FILES=(
    "recompiler/tools/compile_overlays.py"
    "recompiler/tools/overlay_xref.py"
    "LICENSES/OpenBIOS-MIT.txt"
    "LICENSES/psxrecomp-PolyForm-Noncommercial.txt"
    "LICENSES/THIRD_PARTY_ATTRIBUTION.md"
    "data/PUT YOUR DISC HERE.txt"
    "userdata/README.txt"
)
# The framework subset upstream ships beside the recompiler.
FRAMEWORK_PARTS=(bios cmake lib recompiler runtime third_party LICENSE THIRD_PARTY_ATTRIBUTION.md .gitignore)
HELPERS=(psxrecomp-game psxrecomp-bios psxrecomp-toml)

upstream_zip=""
while [[ $# -gt 0 ]]; do
    case $1 in
    --upstream-zip) upstream_zip="${2:?--upstream-zip needs a path}"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done
[[ -f $upstream_zip ]] || { echo 'Need --upstream-zip: the official Windows release zip of the same version.' >&2; exit 1; }
upstream_zip="$(readlink -f -- "$upstream_zip")"

cli=_build/build-cli
framework=_build/Crash2Recomp/psxrecomp
for exe in psxrecomp "${HELPERS[@]}"; do
    [[ -x $cli/$exe ]] || { echo "Missing $cli/$exe: run _build/build_recompiler.sh first." >&2; exit 1; }
done
[[ -d $framework/runtime ]] || { echo "Missing the vendored framework at $framework." >&2; exit 1; }

version="$(sed -n 's/^VERSION = "\(.*\)"$/\1/p' launcher/crash2launcher/version.py)"
[[ -n $version ]] || { echo 'VERSION not found in launcher/crash2launcher/version.py' >&2; exit 1; }
upstream_version="$(python3 -I -c 'import sys, zipfile; print(zipfile.ZipFile(sys.argv[1]).read("version.txt").decode().strip())' "$upstream_zip")"
[[ $upstream_version == "$version" ]] || {
    echo "Upstream zip is $upstream_version, the launcher is $version: use the matching release." >&2; exit 1;
}
codegen_hash="$("$cli/psxrecomp-game" --codegen-hash | head -n 1)"
commit="$(git rev-parse --short HEAD)"
output="dist/Crash2Recomp-Linux-$version-x86_64.AppImage"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
appdir="$work/AppDir"
payload="$appdir/usr/share/crash2recomp-linux"
mkdir -p "$payload/recompiler/libexec" "$payload/recompiler/share" "$payload/recompiler/framework"

# The launcher, frozen as upstream does on Windows (launcher/crash2launcher.spec).
venv=_build/appimage-venv
if [[ ! -x $venv/bin/python ]]; then
    python3 -m venv "$venv"
fi
"$venv/bin/python" -m pip install --quiet -r launcher/requirements.txt 'pyinstaller>=6,<7'
(cd launcher && "../$venv/bin/python" -m PyInstaller crash2launcher.spec --noconfirm \
    --distpath "$work/pyinstaller-dist" --workpath "$work/pyinstaller-work")
cp -a "$work/pyinstaller-dist/Crash2Launcher" "$payload/Crash2Launcher"

install -m755 "$cli/psxrecomp" "$payload/recompiler/psxrecomp"
for exe in "${HELPERS[@]}"; do
    install -m755 "$cli/$exe" "$payload/recompiler/libexec/$exe"
done
install -m644 "$framework/recompiler/seeds/phase2_ghidra_seeds.json" "$payload/recompiler/share/"
for part in "${FRAMEWORK_PARTS[@]}"; do
    cp -a "$framework/$part" "$payload/recompiler/framework/$part"
done
find "$payload/recompiler/framework" -name __pycache__ -prune -exec rm -rf {} +
python3 -I - "$upstream_zip" "$payload" "${UPSTREAM_FILES[@]}" <<'PY'
import sys
import zipfile
from pathlib import Path

archive, payload, names = zipfile.ZipFile(sys.argv[1]), Path(sys.argv[2]), sys.argv[3:]
for name in names:
    target = payload / name
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(archive.read(name))
PY

# Qt/PySide6 is LGPL v3, which supplements GPL v3: both texts go with the replaceable Qt
# files. The PySide6 wheels carry no licence file, so the texts come from the system.
licenses=/usr/share/common-licenses
[[ -f $licenses/LGPL-3 && -f $licenses/GPL-3 ]] || {
    echo "Need the LGPL-3 and GPL-3 texts in $licenses (Debian: base-files)." >&2; exit 1;
}
install -m644 "$licenses/LGPL-3" "$payload/LICENSES/PySide6-LGPL-3.0.txt"
install -m644 "$licenses/GPL-3" "$payload/LICENSES/PySide6-GPL-3.0.txt"

install -m644 packaging/linux/START_HERE.txt "$payload/START_HERE.txt"
printf '%s\n' "$version" > "$payload/version.txt"
printf '{\n  "built": "%s",\n  "codegen_hash": "%s",\n  "version": "%s"\n}\n' \
    "$(date '+%Y-%m-%d %H:%M:%S')" "$codegen_hash" "$version" > "$payload/bundle.json"
printf '%s %s %s\n' "$version" "$commit" "$(date -u '+%Y%m%dT%H%M%SZ')" > "$payload/.appimage-build"

# The launcher draws its own icon (launcher/crash2launcher/ui/appicon.py): no game artwork.
(cd launcher && QT_QPA_PLATFORM=offscreen "../$venv/bin/python" - "$appdir/crash2recomp-linux.png" "$ICON_SIZE_PX" <<'PY'
import sys
from PySide6.QtGui import QGuiApplication
from crash2launcher.ui.appicon import _render

app = QGuiApplication([])
if not _render(int(sys.argv[2])).save(sys.argv[1]):
    raise SystemExit("could not write the icon")
PY
)
install -m755 packaging/linux/AppRun "$appdir/AppRun"
cat > "$appdir/crash2recomp-linux.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Crash Bandicoot 2 Recompiled
Comment=Builds and runs Crash Bandicoot 2 natively from your own disc image (unofficial Linux build)
Exec=AppRun
Icon=crash2recomp-linux
Categories=Game;
Terminal=false
EOF

# Nothing from a disc, a built game or a save goes into the package. The only .bin is
# OpenBIOS, the MIT replacement BIOS upstream ships.
forbidden="$(find "$payload" \( -iname '*.cue' -o -iname '*.chd' -o -iname '*.iso' -o -iname '*.img' \
    -o -iname '*.mcd' -o -iname '*.sav' -o -iname 'SCUS_*' -o -iname '*.bin' \) \
    ! -path "$payload/recompiler/framework/bios/openbios.bin" -print)"
for dir in game generated input; do
    if [[ -e $payload/$dir ]]; then
        forbidden+=$'\n'"$payload/$dir"
    fi
done
if [[ -n ${forbidden//[$'\n']/} ]]; then
    printf 'Refusing to package game or player files:\n%s\n' "$forbidden" >&2
    exit 1
fi

tool="${APPIMAGETOOL:-}"
if [[ -z $tool ]]; then
    tool=_build/tools/appimagetool
    if [[ ! -x $tool ]]; then
        mkdir -p _build/tools
        curl -fsSL -o "$tool" "$APPIMAGETOOL_URL"
        chmod +x "$tool"
    fi
fi
mkdir -p dist
rm -f "$output"
# APPIMAGE_EXTRACT_AND_RUN: appimagetool itself runs without FUSE (containers, CI).
APPIMAGE_EXTRACT_AND_RUN=1 ARCH=x86_64 "$tool" --no-appstream "$appdir" "$output" >/dev/null
echo "Built $output ($(du -h "$output" | cut -f1)), codegen hash $codegen_hash"
