#!/bin/bash
# Starts the VPN engines on a throwaway Mac exactly as the app does, from a copy
# marked "downloaded from the internet". Only for the GitHub build.
set -uo pipefail
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "This test only runs on GitHub."; exit 1; }
cd "$(dirname "$0")"
APP="/Applications/Jabake VPN.app"; D=/Library/JabakeVPN
W="$(mktemp -d)"
python3 - "$APP" "$W" <<'PY'
import sys,re,os
app,w=sys.argv[1:]; r=app+'/Contents/Resources'
s=open('mac/JabakeVPN.swift').read()
b=s[s.index('let script = """\n',s.index('func installHelper'))+len('let script = """\n'):]; b=b[:b.index('\n    """')]
b=re.sub(r'(?m)^    ','',b).replace("\\(resDir)",r).replace("\\(tmp)",w).replace("\\(user)",os.environ['USER']).replace("\\(helperVersion)","test").replace('\\\\n','\\n')
assert '\\(' not in b, b
open(w+'/install.sh','w').write(b+'\n')
v={'__SERVER2__':'192.0.2.1','__PORT2__':'8443','__UUID2__':'11111111-2222-3333-4444-555555555555','__SNI2__':'dl.google.com','__PBK2__':'ImtmfSGhHDW9yDHcjNpGqrFKcvSxhQKMwwKiFvKJJiQ','__SID2__':'0123456789abcdef','__SVC__':'abcdef',
 '__SERVER__':'192.0.2.1','__PORT__':'443','__UUID__':'11111111-2222-3333-4444-555555555555','__SNI__':'www.microsoft.com','__PBK__':'ImtmfSGhHDW9yDHcjNpGqrFKcvSxhQKMwwKiFvKJJiQ','__SID__':'0123456789abcdef','__SECRET__':'00112233445566778899aabbccddeeff'}
for src,dst in (('config-template.json','config.json'),('xray-client-template.json','xray.json')):
    t=open(r+'/'+src).read()
    for k,x in v.items(): t=t.replace(k,x)
    open(w+'/'+dst,'w').write(t)
PY
[ $? = 0 ] || exit 1
start() {
  ( sleep 45; sudo "$D/jabakectl" stop ) >/dev/null 2>&1 & local dog=$!
  OUT="$(sudo "$D/jabakectl" start 2>&1)"; local rc=$?
  sudo "$D/jabakectl" stop >/dev/null 2>&1; kill $dog 2>/dev/null
  echo "--- $1: exit $rc"; echo "$OUT"
  return $rc
}
echo "gatekeeper: $(spctl --status 2>&1)"
xattr -cr "$APP"; sudo /bin/sh "$W/install.sh"; start "clean copy"; CLEAN=$?
xattr -r -w com.apple.quarantine "0081;65f00000;Safari;11111111-2222-3333-4444-555555555555" "$APP"
sudo /bin/sh "$W/install.sh"; echo "marks on installed files:"; ls -l@ "$D" | grep -A1 -E 'xray|sing|jabakectl'
start "downloaded copy"; DL=$?
echo "--- direct run:"; sudo "$D/xray" version 2>&1 | head -2
python3 -c "import socket,time;s=[socket.socket(),socket.socket()];[(x.bind(('127.0.0.1',p)),x.listen()) for x,p in zip(s,(10808,10809))];time.sleep(60)" & sleep 1
start "another VPN app on ports 10808 and 10809"; PORTS=$?
python3 -c "import socket,time;s=socket.socket();s.bind(('127.0.0.1',41808));s.listen();time.sleep(60)" & sleep 1
start "our own port taken (should explain)"
case "$OUT" in *"Another VPN or proxy app"*) BUSY=0 ;; *) BUSY=1 ;; esac
kill $! 2>/dev/null; sleep 1
sudo sed -i '' 's/0123456789abcdef/0123456/' "$D/xray.json"
start "damaged key forced in (should explain)"
case "$OUT" in *"key is damaged"*) BAD=0 ;; *) BAD=1 ;; esac
for t in "PORTS:works beside another VPN app" "BUSY:explains a busy port" "BAD:explains a damaged key"; do
  [ "$(eval echo \$${t%%:*})" = 0 ] && echo "PASSED: ${t#*:}" || { echo "FAILED: ${t#*:}"; MORE=1; }
done
if [ $DL != 0 ]; then
  log show --last 1m --style compact 2>/dev/null | grep -iE 'jabake' | grep -iE 'quarantine|deny|denied|bootstrap|reject|syspolicy|error' | head -15
  sudo xattr -cr "$D"; start "downloaded copy, mark removed"
fi
[ $CLEAN = 0 ] && echo "PASSED: engines start from a clean copy" || echo "FAILED: engines don't start from a clean copy"
[ $DL = 0 ] && echo "PASSED: engines start from a downloaded copy" || echo "FAILED: engines don't start from a downloaded copy"
[ $CLEAN = 0 ] && [ $DL = 0 ] && [ -z "${MORE:-}" ]
