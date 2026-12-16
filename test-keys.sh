#!/bin/bash
# Checks the app's own key reader against keys mangled by chat and email apps.
set -euo pipefail
cd "$(dirname "$0")"; W="$(mktemp -d)"
{ echo 'import Foundation'
  sed -n '/^func matches(/,/^}/p' mac/JabakeVPN.swift
  sed -n '/^struct Route {/,/^func loadSecret/p' mac/JabakeVPN.swift | sed '$d'
  cat <<'SWIFT'
let U = "11111111-2222-3333-4444-555555555555", P = "ImtmfSGhHDW9yDHcjNpGqrFKcvSxhQKMwwKiFvKJJiQ"
let a = "vless://\(U)@192.0.2.1:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.microsoft.com&fp=chrome&pbk=\(P)&sid=0123456789abcdef&type=tcp#Jabake%20VPN"
let b = "vless://\(U)@192.0.2.1:8443?encryption=none&security=reality&sni=dl.google.com&fp=chrome&pbk=\(P)&sid=0123456789abcdef&type=grpc&serviceName=abcdef123456#Jabake%20Backup"
func wrap(_ s: String, _ n: Int, _ sep: String) -> String {
    var out = "", i = 0
    for c in s { if i > 0 && i % n == 0 { out += sep }; out.append(c); i += 1 }
    return out
}
func cut(_ s: String, _ at: String, _ extra: Int) -> String { return String(s[..<s.index(s.range(of: at)!.upperBound, offsetBy: extra)]) }
var bad = 0
func expect(_ name: String, _ text: String, _ routes: Int) {
    let k = parseKey(text)
    var n = 0
    if let k = k {
        n = k.backup == nil ? 1 : 2
        if k.primary.pbk != P || k.primary.sid != "0123456789abcdef" || k.primary.port != 443 { n = -1 }
        if let x = k.backup, x.service != "abcdef123456" || x.port != 8443 { n = -2 }
        if parseKey(k.text) == nil { n = -3 }
    }
    print("\(n == routes ? "PASSED" : "FAILED"): key \(name)\(n == routes ? "" : " (got \(n), wanted \(routes))")")
    if n != routes { bad += 1 }
}
expect("both lines", a + "\n" + b, 2)
expect("main line only", a, 1)
expect("both on one line", a + " " + b, 2)
expect("stuck together", a + b, 2)
expect("text around it", "here's your key!\n\n" + a + "\n" + b + "\nlmk if it works #1 friend", 2)
expect("no name at the end", cut(a, "type=tcp", 0) + "\nthanks", 1)
for n in [20, 37, 64, 72, 76] {
    expect("broken every \(n) letters", wrap(a, n, "\n") + "\n" + wrap(b, n, "\n"), 2)
    expect("broken every \(n) letters with spaces", wrap(a, n, "\r\n  ") + "\r\n" + wrap(b, n, "\r\n  "), 2)
}
expect("with &amp;", (a + "\n" + b).replacingOccurrences(of: "&", with: "&amp;"), 2)
expect("with invisible characters", wrap(a + "\n" + b, 30, "\u{200B}"), 2)
expect("cut inside pbk is refused", cut(a, "pbk=", 30), 0)
expect("cut inside sid is refused", cut(a, "sid=", 7), 0)
expect("cut inside sid, even, is refused", cut(a, "sid=", 8), 0)
expect("cut before type is refused", cut(a, "abcdef", 0), 0)
expect("not a key is refused", "hello", 0)
exit(bad == 0 ? 0 : 1)
SWIFT
} > "$W/main.swift"
xcrun swiftc -o "$W/keys" "$W/main.swift"
"$W/keys"
