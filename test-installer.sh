#!/bin/bash
# Installs the built DMG on a throwaway Mac and checks that the window opens.
# Only for the GitHub build: it replaces /Applications/Jabake VPN.app.
set -euo pipefail
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "This test only runs on GitHub."; exit 1; }
cd "$(dirname "$0")"
M="$(mktemp -d)"; APP="/Applications/Jabake VPN.app"
U="$APP/Contents/MacOS/JabakeVPN-UI"
for _ in $(seq 1 20); do pgrep -f "$U" >/dev/null && break; sleep 1; done
sleep 3
pgrep -f "$U" >/dev/null || { echo "FAILED: install.sh: the window never opened"; exit 1; }
ls -d dist/replaced-*/"Jabake VPN.app" >/dev/null && echo "PASSED: install.sh replaced the broken copy and opened"
pkill -f "$U"; sleep 2
mv "$APP" "$M-from-install.app"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$M" "dist/Jabake VPN Installer.dmg"
ditto "$M/Jabake VPN.app" "$APP"
hdiutil detach -quiet "$M"
opens() {
  open "$APP"
  for _ in $(seq 1 20); do
    sleep 1
    if pgrep -f "$APP/Contents/MacOS/JabakeVPN-UI" >/dev/null; then
      sleep 3
      pgrep -f "$APP/Contents/MacOS/JabakeVPN-UI" >/dev/null || { echo "FAILED: $1: the window opened, then closed"; exit 1; }
      echo "PASSED: $1"
      pkill -f "$APP/Contents/MacOS/JabakeVPN-UI"; sleep 2
      return 0
    fi
  done
  echo "FAILED: $1: the window never opened"; exit 1
}
echo "Mac: $(uname -m), macOS $(sw_vers -productVersion)"
opens "fresh install"
chmod a-x "$APP/Contents/MacOS/JabakeVPN-UI" "$APP/Contents/Resources/xray" "$APP/Contents/Resources/sing-box"
opens "copy that lost its permission to run"
[ -x "$APP/Contents/Resources/xray" ] && [ -x "$APP/Contents/Resources/sing-box" ] && echo "PASSED: engines repaired too"
