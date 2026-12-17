#!/bin/bash
# Builds "dist/Jabake VPN Installer.dmg" from the source in this repo.
#   ./build.sh              installer that works on Apple Silicon and Intel Macs
#   ./build.sh --this-mac   only for the kind of Mac it runs on (install.sh uses this)
#
# Downloads the two engines (checked against fixed checksums), builds the app for
# Apple Silicon and Intel, packs the installer and checks it. It never touches an
# installed copy of Jabake VPN, your key, the server or the update feed.
set -euo pipefail

# Keep these the same as the newest build on the update feed, or new installs
# will miss updates.
VERSION="2.1.3"
BUILD="6"

XR_VER="26.11.9"
XR_URL="https://github.com/XTLS/Xray-core/releases/download/v$XR_VER"
XR_ARM_SHA="233f0c66681cd0726f81a6b2b6ed6a5710869e312047b522e46ed53035bebd26"
XR_X86_SHA="488963e676e06f5e48547f9dd38116aaca8de4234959b4272ae8f284e658dfd0"
SB_VER="1.14.4"
SB_URL="https://github.com/SagerNet/sing-box/releases/download/v$SB_VER"
SB_ARM_SHA="0d8c7f5ed5d587b0f1a5e9772a708ec3bfa4ac4c9329604b01d8d9c2ba406838"
SB_X86_SHA="eae86b9b033bba50b7c44ab719e4bfac0aca05efd28483390ed3aa510f32db25"
ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="$ROOT/mac"
DMG="$ROOT/dist/Jabake VPN Installer.dmg"
ARCHS="arm64 x86_64"
if [ "${1:-}" = --this-mac ]; then
  # Newer Apple tools can't build the Intel half, and one Mac only needs its own.
  # sysctl gives the real chip even when Terminal runs under Rosetta.
  if [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ]; then ARCHS=arm64; else ARCHS=x86_64; fi
  DMG="$ROOT/dist/Jabake VPN (this Mac only).dmg"
fi
PLISTBUDDY="${PLISTBUDDY:-/usr/libexec/PlistBuddy}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/jabake-build.XXXXXX")"
MNT="$WORK/mnt"
MOUNTED=0
cleanup() {
  # Only ever removes the temporary folder made above.
  if [ "$MOUNTED" = 1 ]; then hdiutil detach -quiet "$MNT" || hdiutil detach -quiet -force "$MNT" || return 0; fi
  case "$WORK" in */jabake-build.??????) rm -rf "${WORK:?}" ;; esac
}
trap cleanup EXIT
step() { printf '\n==> %s\n' "$*"; }
fail() {
  printf '\nSTOPPED: %s\n' "$*"
  exit 1
}
trap 'fail "Something went wrong on line $LINENO. Copy everything above and send it to Claude."' ERR
sha_ok() { [ "$(shasum -a 256 "$1" | cut -d' ' -f1)" = "$2" ]; }
fetch() {
  curl -fsSL --retry 3 -o "$3" "$1" || fail "Couldn't download $1"
  sha_ok "$3" "$2" || fail "The download $1 doesn't match its checksum."
}

step "1/4 Getting ready"
[ "$(uname -s)" = Darwin ] || fail "This only runs on a Mac."
[ -d "$SRC" ] || fail "The mac folder is missing."
xcode-select -p >/dev/null 2>&1 || fail "Apple's Command Line Tools are missing. Run: xcode-select --install"
FREE_MB="$(df -Pm "$WORK" | awk 'NR==2 {print $4}')"
[ "$FREE_MB" -ge 1200 ] || fail "Only $FREE_MB MB free. Free up about 1.2 GB and run this again."

step "2/4 Downloading the engines"
for a in $ARCHS; do
  if [ "$a" = arm64 ]; then
    fetch "$XR_URL/Xray-macos-arm64-v8a.zip" "$XR_ARM_SHA" "$WORK/xr-$a.zip"
    fetch "$SB_URL/sing-box-$SB_VER-darwin-arm64.tar.gz" "$SB_ARM_SHA" "$WORK/sb-$a.tgz"
  else
    fetch "$XR_URL/Xray-macos-64.zip" "$XR_X86_SHA" "$WORK/xr-$a.zip"
    fetch "$SB_URL/sing-box-$SB_VER-darwin-amd64.tar.gz" "$SB_X86_SHA" "$WORK/sb-$a.tgz"
  fi
  mkdir -p "$WORK/$a"
  unzip -oq "$WORK/xr-$a.zip" xray -d "$WORK/$a"
  tar -xzf "$WORK/sb-$a.tgz" -C "$WORK/$a" --strip-components 1
done

step "3/4 Building Jabake VPN $VERSION"
UI=(); XR=(); SB=()
for a in $ARCHS; do
  if ! xcrun swiftc -O -swift-version 5 -target "$a-apple-macos12" -o "$WORK/$a/ui" "$SRC/JabakeVPN.swift" > "$WORK/swift.log" 2>&1; then
    cat "$WORK/swift.log"
    if [ "$a" = x86_64 ] && [ "$ARCHS" != x86_64 ]; then
      fail "These Apple tools can't build the Intel half. To install on this Mac, run ./install.sh"
    fi
    fail "The app window didn't build. Copy everything above and send it to Claude."
  fi
  UI+=("$WORK/$a/ui"); XR+=("$WORK/$a/xray"); SB+=("$WORK/$a/sing-box")
done
NEW="$WORK/dmg/Jabake VPN.app"
C="$NEW/Contents"
mkdir -p "$C/MacOS" "$C/Resources" "$MNT"
cp "$SRC/Info.plist" "$C/Info.plist"
"$PLISTBUDDY" -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" "$C/Info.plist"
cp "$SRC/jabake" "$C/MacOS/jabake"
for f in config-template.json config-template-single.json xray-client-template.json xray-client-template-single.json \
         jabakectl com.jabake.vpn.xray.plist com.jabake.vpn.singbox.plist jabake-server-setup.sh \
         AppIcon.icns askpass sing-box-LICENSE.txt xray-LICENSE.txt; do
  cp "$SRC/$f" "$C/Resources/$f"
done
lipo -create "${UI[@]}" -output "$C/MacOS/JabakeVPN-UI"
lipo -create "${XR[@]}" -output "$C/Resources/xray"
lipo -create "${SB[@]}" -output "$C/Resources/sing-box"
chmod 755 "$C/MacOS/jabake" "$C/MacOS/JabakeVPN-UI" "$C/Resources/askpass" "$C/Resources/sing-box" \
          "$C/Resources/xray" "$C/Resources/jabakectl" "$C/Resources/jabake-server-setup.sh"
xattr -cr "$NEW"
plutil -lint "$C/Info.plist" >/dev/null || fail "Info.plist is broken."
bash -n "$C/MacOS/jabake" || fail "The launcher has a mistake in it."
for b in MacOS/JabakeVPN-UI Resources/sing-box Resources/xray; do echo "$b: $(lipo -archs "$C/$b")"; done
XR_OUT="$("$C/Resources/xray" version)" || fail "The Xray engine won't run."
SB_OUT="$("$C/Resources/sing-box" version)" || fail "The sing-box engine won't run."
case "$XR_OUT" in *"$XR_VER"*) ;; *) fail "Wrong Xray version." ;; esac
case "$SB_OUT" in *"$SB_VER"*) ;; *) fail "Wrong sing-box version." ;; esac
cp "$SRC/READ ME FIRST.txt" "$WORK/dmg/READ ME FIRST.txt"
ln -s /Applications "$WORK/dmg/Applications"
KEY_RE='vless://[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-'
if LC_ALL=C grep -rqaE "$KEY_RE" "$NEW" "$WORK/dmg/READ ME FIRST.txt"; then
  fail "A personal key is inside the app, so this installer isn't safe to share."
fi

step "4/4 Making the installer"
hdiutil create -quiet -volname "Jabake VPN" -srcfolder "$WORK/dmg" -fs HFS+ -format UDZO -imagekey zlib-level=9 "$WORK/new.dmg" ||
  fail "macOS couldn't build the disk image."
hdiutil verify -quiet "$WORK/new.dmg" || fail "The disk image is damaged."
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$MNT" "$WORK/new.dmg" || fail "The disk image won't open."
MOUNTED=1
for b in MacOS/jabake MacOS/JabakeVPN-UI Resources/sing-box Resources/xray Resources/jabakectl Resources/askpass; do
  [ -x "$MNT/Jabake VPN.app/Contents/$b" ] || fail "$b can't run from the installer."
done
for b in MacOS/JabakeVPN-UI Resources/sing-box Resources/xray; do
  for a in $ARCHS; do
    lipo -archs "$MNT/Jabake VPN.app/Contents/$b" | grep -qw "$a" || fail "$b is missing its $a half."
  done
done
diff -r "$NEW" "$MNT/Jabake VPN.app" >/dev/null || fail "The app inside the installer doesn't match the build."
hdiutil detach -quiet "$MNT" || hdiutil detach -quiet -force "$MNT" || fail "Couldn't close the test copy."
MOUNTED=0
mkdir -p "$ROOT/dist"
mv -f "$WORK/new.dmg" "$DMG"

echo
echo "DONE: Jabake VPN $VERSION, $(du -h "$DMG" | cut -f1 | tr -d ' ')"
echo "$DMG"
if [ -z "${CI:-}" ]; then open -R "$DMG"; fi
