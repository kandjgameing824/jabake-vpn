#!/bin/bash
# Builds Jabake VPN, installs it on this Mac and opens it. Replaces an older or broken copy.
set -euo pipefail
cd "$(dirname "$0")"
if ! xcrun -f swiftc >/dev/null 2>&1 || ! xcrun --sdk macosx --show-sdk-path >/dev/null 2>&1; then
  echo "Apple's tools aren't ready yet. Run: xcode-select --install"
  echo "Wait for it to finish, then run: \"$PWD/install.sh\""
  exit 1
fi
if pgrep -f "Jabake VPN.app/Contents/MacOS/JabakeVPN-UI" >/dev/null; then
  echo "Jabake VPN is open. Quit it, then run: \"$PWD/install.sh\""
  exit 1
fi
CI=1 ./build.sh --this-mac
P=/Applications
if [ ! -w "$P" ] || { [ ! -d "$P/Jabake VPN.app" ] && [ -d "$HOME/Applications/Jabake VPN.app" ]; }; then
  P="$HOME/Applications"; mkdir -p "$P"
fi
APP="$P/Jabake VPN.app"
if [ -e "$APP" ]; then
  OLD="dist/replaced-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$OLD"
  mv "$APP" "$OLD/"
  echo "Your old copy was moved to $PWD/$OLD"
fi
M="$(mktemp -d)"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$M" "dist/Jabake VPN (this Mac only).dmg"
ditto "$M/Jabake VPN.app" "$APP"
hdiutil detach -quiet "$M" || true
open "$APP"
echo "INSTALLED. Paste your key into Jabake VPN, then click the power button."
