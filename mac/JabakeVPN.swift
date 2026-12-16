// Jabake VPN — native window with a power button, plus a menu bar switch.
// Built on the Mac by the app's launcher:  xcrun swiftc -O -swift-version 5 JabakeVPN.swift
//
// Engines (installed once into /Library/JabakeVPN, owned by root, run by launchd):
//   xray      VLESS + REALITY to your server (genuine Chrome handshake), main + backup route
//   sing-box  system-wide tunnel (TUN), DNS through the tunnel, automatic failover

import AppKit
import CryptoKit

// MARK: - Paths

let fm = FileManager.default
let resDir: String = {
    if let r = ProcessInfo.processInfo.environment["JABAKE_RES"], !r.isEmpty { return r }
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    return exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources").path
}()
let launcherPath = ((resDir as NSString).deletingLastPathComponent as NSString).appendingPathComponent("MacOS/jabake")
let dataDir = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Jabake VPN")
let keyFile = dataDir + "/key.txt"
let secretFile = dataDir + "/api-secret"
let installedFile = dataDir + "/installed.sha256"
let helperDir = "/Library/JabakeVPN"
let helperCtl = helperDir + "/jabakectl"
let engineLog = helperDir + "/engine.log"
let helperVersion = "2.1"
let updateFeed = "https://jabake-vpn.vercel.app/u/f11b05b886a8b7e2b931ddb8"
let updatePublicKey = "pchyIRL48k3qKxaFfTIWavktXCaoq7czR4GZJfvv2ZY="
let contentsDir = (resDir as NSString).deletingLastPathComponent
let bundlePath = (contentsDir as NSString).deletingLastPathComponent
let appliedBuildFile = resDir + "/applied-build"

// MARK: - Small helpers

func matches(_ s: String, _ pattern: String) -> Bool {
    return s.range(of: pattern, options: .regularExpression) != nil
}

func trimmed(_ s: String) -> String {
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Runs a program and returns its exit code and combined output.
func runTool(_ path: String, _ args: [String]) -> (code: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, error.localizedDescription) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

/// Runs a shell command as root after the standard macOS password prompt.
func adminRun(_ shell: String, prompt: String) -> (ok: Bool, cancelled: Bool, out: String) {
    func q(_ s: String) -> String {
        return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
    let source = "do shell script \(q(shell)) with prompt \(q(prompt)) with administrator privileges"
    guard let script = NSAppleScript(source: source) else { return (false, false, "AppleScript is unavailable.") }
    var err: NSDictionary?
    let result = script.executeAndReturnError(&err)
    if let e = err {
        let num = (e[NSAppleScript.errorNumber] as? Int) ?? 0
        let msg = (e[NSAppleScript.errorMessage] as? String) ?? "Unknown error"
        return (false, num == -128, msg)
    }
    return (true, false, result.stringValue ?? "")
}

// MARK: - Jabake key (vless:// links)

struct Route {
    var host: String
    var port: Int
    var uuid: String
    var sni: String
    var pbk: String
    var sid: String
    var type: String
    var service: String
}

struct Key {
    var primary: Route
    var backup: Route?
    var text: String
}

func parseRoute(_ raw: String) -> Route? {
    guard let start = raw.range(of: "vless://") else { return nil }
    let s = String(raw[start.lowerBound...])
    guard let c = URLComponents(string: s), let uuid = c.user, let rawHost = c.host, let port = c.port else { return nil }
    var q: [String: String] = [:]
    for item in c.queryItems ?? [] { q[item.name] = item.value ?? "" }
    let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    let r = Route(host: host, port: port, uuid: uuid,
                  sni: q["sni"] ?? "", pbk: q["pbk"] ?? "", sid: q["sid"] ?? "",
                  type: (q["type"] ?? "tcp").lowercased(), service: q["serviceName"] ?? "")
    guard matches(r.uuid, "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"),
          matches(r.host, "^[A-Za-z0-9.:-]+$"),
          r.port >= 1 && r.port <= 65535,
          matches(r.sni, "^[A-Za-z0-9.-]+$"),
          matches(r.pbk, "^[A-Za-z0-9_-]{43}$"),
          matches(r.sid, "^([0-9a-fA-F]{2}){1,8}$"),
          q["type"] != nil,  // comes after sid, so a key without it was cut short
          matches(r.type, "^(tcp|raw|grpc)$"),
          matches(r.service, "^[A-Za-z0-9_.-]*$") else { return nil }
    if r.type == "grpc" && r.service.isEmpty { return nil }
    return r
}

/// Links to try for one "vless://" piece, best first. Chat and email apps often break a
/// long key across lines or slip in invisible characters, so put it back together first.
func linkCandidates(_ chunk: String) -> [String] {
    func squeeze(_ s: String) -> String { return s.components(separatedBy: .whitespacesAndNewlines).joined() }
    func firstWord(_ s: String) -> String {
        return s.components(separatedBy: .whitespacesAndNewlines).first(where: { !$0.isEmpty }) ?? ""
    }
    var out: [String] = []
    if let hash = chunk.range(of: "#") {
        out.append("vless://" + squeeze(String(chunk[..<hash.lowerBound])) + "#" + firstWord(String(chunk[hash.upperBound...])))
    }
    out.append("vless://" + firstWord(chunk))
    return out
}

func parseKey(_ text: String) -> Key? {
    var clean = text.replacingOccurrences(of: "&amp;", with: "&")
    clean.unicodeScalars.removeAll { (0x200B...0x200F).contains($0.value) || [0x00AD, 0x2060, 0xFEFF].contains($0.value) }
    var links: [String] = []
    var routes: [Route] = []
    for chunk in clean.components(separatedBy: "vless://").dropFirst() {
        for link in linkCandidates(chunk) {
            if let r = parseRoute(link) {
                routes.append(r)
                links.append(link)
                break
            }
        }
    }
    guard let primary = routes.first(where: { $0.type != "grpc" }) else { return nil }
    let backup = routes.first(where: { $0.type == "grpc" })
    return Key(primary: primary, backup: backup, text: links.joined(separator: "\n"))
}

func loadSecret() -> String {
    if let s = try? String(contentsOfFile: secretFile, encoding: .utf8), matches(trimmed(s), "^[0-9a-f]{16,64}$") {
        return trimmed(s)
    }
    var bytes: [UInt8] = []
    for _ in 0..<16 { bytes.append(UInt8.random(in: 0...255)) }
    let s = bytes.map { String(format: "%02x", $0) }.joined()
    try? fm.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
    try? s.write(toFile: secretFile, atomically: true, encoding: .utf8)
    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secretFile)
    return s
}

// MARK: - Engine configs

struct Configs {
    var front: String
    var xray: String
}

enum ConfigError: Error, CustomStringConvertible {
    case template(String)
    var description: String {
        switch self { case .template(let s): return s }
    }
}

func fillTemplate(_ name: String, _ k: Key, secret: String) throws -> String {
    guard var t = try? String(contentsOfFile: resDir + "/" + name, encoding: .utf8) else {
        throw ConfigError.template("The app is missing \(name). Reinstall Jabake VPN.")
    }
    let p = k.primary
    let b = k.backup ?? k.primary
    let values: [(String, String)] = [
        ("__SERVER2__", b.host), ("__PORT2__", String(b.port)), ("__UUID2__", b.uuid),
        ("__SNI2__", b.sni), ("__PBK2__", b.pbk), ("__SID2__", b.sid), ("__SVC__", b.service),
        ("__SERVER__", p.host), ("__PORT__", String(p.port)), ("__UUID__", p.uuid),
        ("__SNI__", p.sni), ("__PBK__", p.pbk), ("__SID__", p.sid),
        ("__SECRET__", secret),
    ]
    for (placeholder, value) in values {
        t = t.replacingOccurrences(of: placeholder, with: value)
    }
    do {
        _ = try JSONSerialization.jsonObject(with: Data(t.utf8))
    } catch {
        throw ConfigError.template("\(name) produced invalid settings: \(error.localizedDescription)")
    }
    return t
}

func buildConfigs(_ k: Key, secret: String) throws -> Configs {
    let single = (k.backup == nil)
    let front = try fillTemplate(single ? "config-template-single.json" : "config-template.json", k, secret: secret)
    let xray = try fillTemplate(single ? "xray-client-template-single.json" : "xray-client-template.json", k, secret: secret)
    return Configs(front: front, xray: xray)
}

func configHash(_ c: Configs) -> String {
    let digest = SHA256.hash(data: Data((helperVersion + "\n" + c.front + "\n" + c.xray).utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
}

func needsInstall(_ c: Configs) -> Bool {
    for f in ["jabakectl", "xray", "sing-box", "com.jabake.vpn.xray.plist", "com.jabake.vpn.singbox.plist"] {
        if !fm.fileExists(atPath: helperDir + "/" + f) { return true }
    }
    let saved = (try? String(contentsOfFile: installedFile, encoding: .utf8)).map(trimmed)
    return saved != configHash(c)
}

/// Copies engines + configs into /Library/JabakeVPN and allows password-free on/off. One password prompt.
func installHelper(_ c: Configs) -> (ok: Bool, cancelled: Bool, out: String) {
    let user = NSUserName()
    guard matches(user, "^[A-Za-z0-9._-]+$"), !resDir.contains("'") else {
        return (false, false, "Unsupported user name or app location.")
    }
    for f in ["sing-box", "xray", "jabakectl", "com.jabake.vpn.xray.plist", "com.jabake.vpn.singbox.plist"] {
        if !fm.fileExists(atPath: resDir + "/" + f) {
            return (false, false, "The app is missing \(f). Reinstall Jabake VPN.")
        }
    }
    let tmp = NSTemporaryDirectory() + "jabake-" + UUID().uuidString
    let script = """
    set -e
    D=/Library/JabakeVPN
    R='\(resDir)'
    T='\(tmp)'
    /bin/mkdir -p "$D"
    /usr/sbin/chown root:wheel "$D"
    /bin/chmod 755 "$D"
    WAS=0
    if [ -x "$D/jabakectl" ] && [ "$("$D/jabakectl" status)" != "stopped" ]; then WAS=1; "$D/jabakectl" stop >/dev/null 2>&1 || true; fi
    /usr/bin/pkill -f 'Application Support/Jabake VPN/config.json' 2>/dev/null || true
    /usr/bin/install -m 755 -o root -g wheel "$R/sing-box" "$D/sing-box"
    /usr/bin/install -m 755 -o root -g wheel "$R/xray" "$D/xray"
    /usr/bin/install -m 755 -o root -g wheel "$R/jabakectl" "$D/jabakectl"
    /usr/bin/install -m 644 -o root -g wheel "$R/com.jabake.vpn.xray.plist" "$D/com.jabake.vpn.xray.plist"
    /usr/bin/install -m 644 -o root -g wheel "$R/com.jabake.vpn.singbox.plist" "$D/com.jabake.vpn.singbox.plist"
    /usr/bin/install -m 600 -o root -g wheel "$T/config.json" "$D/config.json"
    /usr/bin/install -m 600 -o root -g wheel "$T/xray.json" "$D/xray.json"
    /usr/bin/xattr -c "$D"/* 2>/dev/null || true
    /usr/bin/touch "$D/engine.log"
    /bin/chmod 644 "$D/engine.log"
    /bin/mkdir -p /private/etc/sudoers.d
    /usr/bin/printf '%s ALL=(root) NOPASSWD: /Library/JabakeVPN/jabakectl\\n' '\(user)' > "$T/sudoers"
    /usr/sbin/visudo -cf "$T/sudoers" >/dev/null
    /usr/bin/install -m 440 -o root -g wheel "$T/sudoers" /private/etc/sudoers.d/jabake-vpn
    /usr/bin/printf '%s\\n' '\(helperVersion)' > "$D/version"
    /bin/chmod 644 "$D/version"
    if [ $WAS = 1 ]; then "$D/jabakectl" start >/dev/null 2>&1 || true; fi
    echo INSTALLED
    """
    do {
        try fm.createDirectory(atPath: tmp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try c.front.write(toFile: tmp + "/config.json", atomically: true, encoding: .utf8)
        try c.xray.write(toFile: tmp + "/xray.json", atomically: true, encoding: .utf8)
        try script.write(toFile: tmp + "/install.sh", atomically: true, encoding: .utf8)
    } catch {
        return (false, false, "Couldn't prepare the install: \(error.localizedDescription)")
    }
    let r = adminRun("/bin/sh '\(tmp)/install.sh' 2>&1",
                     prompt: "Jabake VPN needs your password once to install its on/off switch.")
    try? fm.removeItem(atPath: tmp)
    if r.ok {
        try? fm.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
        try? configHash(c).write(toFile: installedFile, atomically: true, encoding: .utf8)
    }
    return r
}

// MARK: - Engine state

enum EngineState {
    case stopped, running, partial, legacy
}

func readEngineState() -> EngineState {
    let out = runTool("/bin/ps", ["-axww", "-o", "command="]).out
    var sb = false, xr = false, legacy = false
    for line in out.split(separator: "\n") {
        let l = String(line)
        if l.hasPrefix("/Library/JabakeVPN/sing-box run") { sb = true }
        if l.hasPrefix("/Library/JabakeVPN/xray run") { xr = true }
        if l.contains("sing-box run") && l.contains("Application Support/Jabake VPN/config.json") { legacy = true }
    }
    if sb && xr { return .running }
    if legacy { return .legacy }
    if sb || xr { return .partial }
    return .stopped
}

// MARK: - Updates (signed feed on Vercel)
//
// manifest.json is signed with an Ed25519 key; only the matching public key is in the app.
// Every file and engine download is pinned by SHA-256 inside the signed manifest.

struct UpdateFile {
    var dest: String
    var url: String
    var sha256: String
    var mode: Int
}

struct EngineAsset {
    var url: String
    var sha256: String
    var member: String
}

struct EngineSpec {
    var name: String
    var version: String
    var assets: [String: EngineAsset]
}

struct ServerSpec {
    var host: String
    var port: Int
    var sni: String
    var pbk: String
    var sid: String
    var port2: Int
    var sni2: String
    var svc: String
}

struct Manifest {
    var build: Int
    var version: String
    var notes: String
    var files: [UpdateFile]
    var engines: [EngineSpec]
    var server: ServerSpec?
}

struct StagedFile {
    var tmp: String
    var dest: String
    var mode: Int
}

struct PreparedUpdate {
    var manifest: Manifest
    var files: [StagedFile]
    var workDir: String
    var error: String
}

func bundleInfo(_ key: String) -> String {
    guard let d = NSDictionary(contentsOfFile: contentsDir + "/Info.plist") else { return "" }
    return (d[key] as? String) ?? ""
}

func currentBuild() -> Int {
    let plistBuild = Int(bundleInfo("CFBundleVersion")) ?? 0
    let applied = Int(trimmed((try? String(contentsOfFile: appliedBuildFile, encoding: .utf8)) ?? "")) ?? 0
    return max(plistBuild, applied)
}

func currentVersion() -> String {
    if let v = try? String(contentsOfFile: resDir + "/applied-version", encoding: .utf8), !trimmed(v).isEmpty {
        return trimmed(v)
    }
    return bundleInfo("CFBundleShortVersionString")
}

func sha256Hex(_ data: Data) -> String {
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func sha256File(_ path: String) -> String? {
    guard let d = fm.contents(atPath: path) else { return nil }
    return sha256Hex(d)
}

func machineArch() -> String {
    var u = utsname()
    uname(&u)
    let machine = withUnsafeBytes(of: &u.machine) { raw -> String in
        let bytes = raw.prefix(while: { $0 != 0 })
        return String(decoding: bytes, as: UTF8.self)
    }
    return machine.contains("arm64") ? "arm64" : "x86_64"
}

func download(_ url: String, to path: String) -> Bool {
    guard url.hasPrefix("https://") else { return false }
    let r = runTool("/usr/bin/curl", ["-fsSL", "--retry", "2", "--max-time", "600", "-o", path, url])
    return r.code == 0 && fm.fileExists(atPath: path)
}

func engineVersion(_ name: String) -> String {
    let path = resDir + "/" + name
    guard fm.isExecutableFile(atPath: path) else { return "" }
    let out = runTool(path, ["version"]).out
    let first = out.split(separator: "\n").first.map(String.init) ?? ""
    let parts = first.split(separator: " ").map(String.init)
    if name == "xray", parts.count >= 2, parts[0] == "Xray" { return parts[1] }
    if name == "sing-box", parts.count >= 3, parts[1] == "version" { return parts[2] }
    return ""
}

func parseManifest(_ data: Data) -> Manifest? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let build = o["build"] as? Int, let version = o["version"] as? String else { return nil }
    var files: [UpdateFile] = []
    for f in (o["files"] as? [[String: Any]]) ?? [] {
        guard let dest = f["dest"] as? String, let url = f["url"] as? String, let sha = f["sha256"] as? String,
              matches(dest, "^(Info\\.plist|Resources/[A-Za-z0-9._ -]+|MacOS/[A-Za-z0-9._ -]+)$"),
              !dest.contains(".."), url.hasPrefix("https://"), matches(sha, "^[0-9a-f]{64}$") else { return nil }
        let mode = (f["mode"] as? Int) ?? 0o644
        files.append(UpdateFile(dest: dest, url: url, sha256: sha, mode: mode))
    }
    var engines: [EngineSpec] = []
    for (name, value) in (o["engines"] as? [String: Any]) ?? [:] {
        guard name == "xray" || name == "sing-box", let e = value as? [String: Any],
              let v = e["version"] as? String else { return nil }
        var assets: [String: EngineAsset] = [:]
        for arch in ["arm64", "x86_64"] {
            if let a = e[arch] as? [String: Any], let url = a["url"] as? String,
               let sha = a["sha256"] as? String, let member = a["member"] as? String,
               url.hasPrefix("https://"), matches(sha, "^[0-9a-f]{64}$"),
               matches(member, "^[A-Za-z0-9._/-]+$"), !member.contains("..") {
                assets[arch] = EngineAsset(url: url, sha256: sha, member: member)
            }
        }
        engines.append(EngineSpec(name: name, version: v, assets: assets))
    }
    var server: ServerSpec? = nil
    if let s = o["server"] as? [String: Any], let host = s["host"] as? String, let port = s["port"] as? Int,
       let sni = s["sni"] as? String, let pbk = s["pbk"] as? String, let sid = s["sid"] as? String {
        server = ServerSpec(host: host, port: port, sni: sni, pbk: pbk, sid: sid,
                            port2: (s["port2"] as? Int) ?? 0, sni2: (s["sni2"] as? String) ?? "",
                            svc: (s["svc"] as? String) ?? "")
    }
    return Manifest(build: build, version: version, notes: (o["notes"] as? String) ?? "",
                    files: files, engines: engines, server: server)
}

/// Downloads the feed and checks its signature before reading anything in it.
func fetchManifest() -> (Manifest?, String) {
    let tmp = NSTemporaryDirectory() + "jabake-feed-" + UUID().uuidString
    try? fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(atPath: tmp) }
    guard download(updateFeed + "/manifest.json", to: tmp + "/m.json"),
          download(updateFeed + "/manifest.sig", to: tmp + "/m.sig"),
          let data = fm.contents(atPath: tmp + "/m.json"),
          let sigText = try? String(contentsOfFile: tmp + "/m.sig", encoding: .utf8),
          let sig = Data(base64Encoded: trimmed(sigText)) else {
        return (nil, "Couldn't reach the update server. Check your internet connection and try again.")
    }
    guard let keyData = Data(base64Encoded: updatePublicKey),
          let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
          key.isValidSignature(sig, for: data) else {
        return (nil, "The update didn't carry a valid signature, so it was ignored.")
    }
    guard let m = parseManifest(data) else { return (nil, "The update information was unreadable.") }
    return (m, "")
}

/// Downloads and verifies everything an update needs. Nothing in the app changes here.
func prepareUpdate(_ m: Manifest) -> PreparedUpdate {
    let work = NSTemporaryDirectory() + "jabake-update-" + UUID().uuidString
    try? fm.createDirectory(atPath: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var staged: [StagedFile] = []
    func fail(_ msg: String) -> PreparedUpdate {
        return PreparedUpdate(manifest: m, files: [], workDir: work, error: msg)
    }
    for (i, f) in m.files.enumerated() {
        if sha256File(contentsDir + "/" + f.dest) == f.sha256 { continue }
        let tmp = work + "/file\(i)"
        guard download(f.url, to: tmp) else { return fail("Couldn't download \(f.dest).") }
        guard sha256File(tmp) == f.sha256 else {
            return fail("\(f.dest) didn't match its fingerprint, so the update was stopped.")
        }
        staged.append(StagedFile(tmp: tmp, dest: f.dest, mode: f.mode))
    }
    let arch = machineArch()
    for e in m.engines {
        if engineVersion(e.name) == e.version { continue }
        guard let a = e.assets[arch] else { continue }
        let archive = work + "/\(e.name)-archive"
        guard download(a.url, to: archive) else { return fail("Couldn't download the \(e.name) engine.") }
        guard sha256File(archive) == a.sha256 else {
            return fail("The \(e.name) download didn't match its fingerprint, so the update was stopped.")
        }
        let out = work + "/\(e.name)-x"
        try? fm.createDirectory(atPath: out, withIntermediateDirectories: true)
        let r: (code: Int32, out: String)
        if a.url.hasSuffix(".zip") {
            r = runTool("/usr/bin/unzip", ["-oq", archive, a.member, "-d", out])
        } else {
            r = runTool("/usr/bin/tar", ["-xzf", archive, "-C", out, a.member])
        }
        let bin = out + "/" + a.member
        guard r.code == 0, fm.fileExists(atPath: bin) else { return fail("Couldn't unpack the \(e.name) engine.") }
        staged.append(StagedFile(tmp: bin, dest: "Resources/" + e.name, mode: 0o755))
    }
    return PreparedUpdate(manifest: m, files: staged, workDir: work, error: "")
}

/// Moves verified files into the app. Asks for the password only if the app folder isn't writable.
func installStaged(_ p: PreparedUpdate) -> (ok: Bool, out: String) {
    let bfile = p.workDir + "/applied-build"
    let vfile = p.workDir + "/applied-version"
    try? "\(p.manifest.build)\n".write(toFile: bfile, atomically: true, encoding: .utf8)
    try? "\(p.manifest.version)\n".write(toFile: vfile, atomically: true, encoding: .utf8)
    var all = p.files
    all.append(StagedFile(tmp: bfile, dest: "Resources/applied-build", mode: 0o644))
    all.append(StagedFile(tmp: vfile, dest: "Resources/applied-version", mode: 0o644))

    if fm.isWritableFile(atPath: resDir) && fm.isWritableFile(atPath: contentsDir + "/MacOS")
        && fm.isWritableFile(atPath: contentsDir) {
        for f in all {
            let dest = contentsDir + "/" + f.dest
            let staging = dest + ".jabake-new"
            do {
                if fm.fileExists(atPath: staging) { try fm.removeItem(atPath: staging) }
                try fm.copyItem(atPath: f.tmp, toPath: staging)
                try fm.setAttributes([.posixPermissions: f.mode], ofItemAtPath: staging)
                if fm.fileExists(atPath: dest) { try fm.removeItem(atPath: dest) }
                try fm.moveItem(atPath: staging, toPath: dest)
            } catch {
                return (false, "Couldn't write \(f.dest): \(error.localizedDescription)")
            }
        }
        return (true, "")
    }
    guard !contentsDir.contains("'"), !p.workDir.contains("'") else { return (false, "Unsupported app location.") }
    var script = "set -e\n"
    for f in all {
        let dest = contentsDir + "/" + f.dest
        script += "/bin/cp -f '\(f.tmp)' '\(dest).jabake-new'\n"
        script += "/bin/chmod \(String(f.mode, radix: 8)) '\(dest).jabake-new'\n"
        script += "/bin/mv -f '\(dest).jabake-new' '\(dest)'\n"
    }
    let scriptPath = p.workDir + "/install-update.sh"
    do {
        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
    } catch {
        return (false, error.localizedDescription)
    }
    let r = adminRun("/bin/sh '\(scriptPath)'", prompt: "Jabake VPN needs your password to install an update.")
    return (r.ok, r.cancelled ? "The update was cancelled." : r.out)
}

func touchesHelper(_ files: [StagedFile]) -> Bool {
    let names: Set<String> = ["Resources/sing-box", "Resources/xray", "Resources/jabakectl",
                              "Resources/com.jabake.vpn.xray.plist", "Resources/com.jabake.vpn.singbox.plist",
                              "Resources/config-template.json", "Resources/config-template-single.json",
                              "Resources/xray-client-template.json", "Resources/xray-client-template-single.json"]
    return files.contains { names.contains($0.dest) }
}

func needsRelaunch(_ files: [StagedFile]) -> Bool {
    return files.contains { $0.dest.hasPrefix("MacOS/") || $0.dest == "Info.plist" }
}

/// Rewrites a user's key for a moved/re-keyed server, keeping their personal ID.
func applyServer(_ s: ServerSpec, to k: Key) -> Key? {
    guard matches(s.host, "^[A-Za-z0-9.-]+$"), s.port > 0, s.port < 65536,
          matches(s.sni, "^[A-Za-z0-9.-]+$"), matches(s.pbk, "^[A-Za-z0-9_-]{40,50}$"),
          matches(s.sid, "^[0-9a-fA-F]{0,16}$") else { return nil }
    let uuid = k.primary.uuid
    var lines = ["vless://\(uuid)@\(s.host):\(s.port)?encryption=none&flow=xtls-rprx-vision&security=reality&sni=\(s.sni)&fp=chrome&pbk=\(s.pbk)&sid=\(s.sid)&type=tcp#Jabake%20VPN"]
    if s.port2 > 0, s.port2 < 65536, matches(s.sni2, "^[A-Za-z0-9.-]+$"), matches(s.svc, "^[A-Za-z0-9_.-]+$") {
        lines.append("vless://\(uuid)@\(s.host):\(s.port2)?encryption=none&security=reality&sni=\(s.sni2)&fp=chrome&pbk=\(s.pbk)&sid=\(s.sid)&type=grpc&serviceName=\(s.svc)#Jabake%20Backup")
    }
    return parseKey(lines.joined(separator: "\n"))
}

// MARK: - Power button

final class PowerButton: NSView {
    enum Look { case off, busy, on }
    var look: Look = .off { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    private var pressed = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { return true }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pressed = false
        needsDisplay = true
        if bounds.contains(p) { onClick?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let color: NSColor
        switch look {
        case .on: color = NSColor(calibratedRed: 0.16, green: 0.72, blue: 0.44, alpha: 1)
        case .busy: color = NSColor(calibratedRed: 0.97, green: 0.66, blue: 0.15, alpha: 1)
        case .off: color = NSColor(calibratedWhite: 0.56, alpha: 1)
        }
        let halo = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
        color.withAlphaComponent(0.18).setFill()
        halo.fill()

        let disc = bounds.insetBy(dx: 12, dy: 12)
        let fill = pressed ? (color.blended(withFraction: 0.25, of: .black) ?? color) : color
        fill.setFill()
        NSBezierPath(ovalIn: disc).fill()

        let c = NSPoint(x: bounds.midX, y: bounds.midY - disc.height * 0.02)
        let r = disc.width * 0.22
        NSColor.white.setStroke()
        let arc = NSBezierPath()
        arc.lineWidth = disc.width * 0.065
        arc.lineCapStyle = .round
        arc.appendArc(withCenter: c, radius: r, startAngle: 120, endAngle: 60, clockwise: false)
        arc.stroke()
        let bar = NSBezierPath()
        bar.lineWidth = disc.width * 0.065
        bar.lineCapStyle = .round
        bar.move(to: NSPoint(x: c.x, y: c.y + r * 0.15))
        bar.line(to: NSPoint(x: c.x, y: c.y + r * 1.25))
        bar.stroke()
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    let power = PowerButton(frame: NSRect(x: 96, y: 236, width: 168, height: 168))
    let updateButton = NSButton(title: "", target: nil, action: nil)
    let updateMenuItem = NSMenuItem(title: "Update Available…", action: #selector(installUpdate), keyEquivalent: "")
    var pendingUpdate: Manifest?
    var updating = false
    let titleLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(wrappingLabelWithString: "")
    var statusItem: NSStatusItem!
    let stateMenuItem = NSMenuItem(title: "Jabake VPN: Off", action: nil, keyEquivalent: "")
    let toggleMenuItem = NSMenuItem(title: "Turn On", action: #selector(toggle), keyEquivalent: "")

    var key: Key?
    var secret = ""
    var state: EngineState = .stopped
    var busy = false
    var busyText = ""
    var exitIP: String?
    var route: String?
    var ticks = 0
    var checking = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        secret = loadSecret()
        loadKey()
        buildMainMenu()
        buildWindow()
        buildStatusItem()
        state = readEngineState()
        if state == .running { scheduleCheck() }
        updateUI()
        Timer.scheduledTimer(timeInterval: 2.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.checkForUpdates(manual: false) }
        Timer.scheduledTimer(timeInterval: 6 * 3600, target: self, selector: #selector(checkForUpdatesQuietly),
                             userInfo: nil, repeats: true)
        if key == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.pasteKey() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { return false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    // MARK: Key storage

    func loadKey() {
        let saved = (try? String(contentsOfFile: keyFile, encoding: .utf8)).flatMap(parseKey)
        let preset = (try? String(contentsOfFile: resDir + "/preset-key.txt", encoding: .utf8)).flatMap(parseKey)
        if let p = preset {
            if saved == nil {
                saveKey(p); key = p; return
            }
            if let s = saved, s.primary.host == p.primary.host, s.backup == nil, p.backup != nil {
                saveKey(p); key = p; return
            }
        }
        key = saved
    }

    func saveKey(_ k: Key) {
        try? fm.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
        try? (k.text + "\n").write(toFile: keyFile, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile)
    }

    // MARK: UI construction

    func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Jabake VPN", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let check = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdatesManually), keyEquivalent: "")
        check.target = self
        appMenu.addItem(check)
        appMenu.addItem(NSMenuItem.separator())
        let remove = NSMenuItem(title: "Uninstall Jabake VPN…", action: #selector(uninstall), keyEquivalent: "")
        remove.target = self
        appMenu.addItem(remove)
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Hide Jabake VPN", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Jabake VPN", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = main
    }

    func label(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, frame: NSRect) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.frame = frame
        return l
    }

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 500),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "Jabake VPN"
        window.isReleasedWhenClosed = false
        window.center()
        guard let v = window.contentView else { return }

        let icon = NSImageView(frame: NSRect(x: 20, y: 434, width: 44, height: 44))
        icon.image = NSApp.applicationIconImage
        v.addSubview(icon)
        v.addSubview(label("Jabake VPN", size: 17, weight: .semibold, color: .labelColor,
                           frame: NSRect(x: 72, y: 454, width: 260, height: 22)))
        v.addSubview(label("VLESS + REALITY · version \(currentVersion())", size: 11.5, weight: .regular, color: .secondaryLabelColor,
                           frame: NSRect(x: 72, y: 436, width: 260, height: 16)))

        power.onClick = { [weak self] in self?.toggle() }
        power.setAccessibilityRole(.button)
        power.setAccessibilityLabel("Turn Jabake VPN on or off")
        v.addSubview(power)

        titleLabel.font = NSFont.systemFont(ofSize: 22, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.frame = NSRect(x: 16, y: 194, width: 328, height: 30)
        v.addSubview(titleLabel)

        detailLabel.font = NSFont.systemFont(ofSize: 12.5)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        detailLabel.frame = NSRect(x: 24, y: 108, width: 312, height: 82)
        v.addSubview(detailLabel)

        updateButton.frame = NSRect(x: 16, y: 70, width: 328, height: 32)
        updateButton.bezelStyle = .rounded
        updateButton.target = self
        updateButton.action = #selector(installUpdate)
        updateButton.isHidden = true
        v.addSubview(updateButton)

        let line = NSBox(frame: NSRect(x: 16, y: 62, width: 328, height: 1))
        line.boxType = .separator
        v.addSubview(line)

        let change = NSButton(title: "Change Server…", target: self, action: #selector(changeServer))
        change.frame = NSRect(x: 14, y: 20, width: 140, height: 32)
        v.addSubview(change)
        let copy = NSButton(title: "Copy Key", target: self, action: #selector(copyKey))
        copy.frame = NSRect(x: 156, y: 20, width: 100, height: 32)
        v.addSubview(copy)
        let log = NSButton(title: "Log", target: self, action: #selector(openLog))
        log.frame = NSRect(x: 258, y: 20, width: 88, height: 32)
        v.addSubview(log)
    }

    func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        stateMenuItem.isEnabled = false
        menu.addItem(stateMenuItem)
        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)
        updateMenuItem.target = self
        updateMenuItem.isHidden = true
        menu.addItem(updateMenuItem)
        menu.addItem(NSMenuItem.separator())
        let open = NSMenuItem(title: "Open Jabake VPN", action: #selector(showWindow), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let quit = NSMenuItem(title: "Quit Jabake VPN", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.addItem(quit)
        statusItem.menu = menu
    }

    @objc func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: State

    @objc func tick() {
        ticks += 1
        if busy { return }
        let newState = readEngineState()
        if newState != state {
            state = newState
            exitIP = nil
            route = nil
            if state == .running { scheduleCheck() }
        } else if state == .running && ticks % 8 == 0 {
            scheduleCheck()
        }
        updateUI()
    }

    /// Asks the internet which IP we appear from, and asks sing-box which route is active.
    func scheduleCheck() {
        if checking { return }
        checking = true
        let secretCopy = secret
        DispatchQueue.global(qos: .utility).async {
            Thread.sleep(forTimeInterval: 1.0)
            let ipResult = runTool("/usr/bin/curl", ["-4", "-fsS", "--max-time", "8", "https://api.ipify.org"])
            let ip = ipResult.code == 0 ? trimmed(ipResult.out) : ""
            let api = runTool("/usr/bin/curl", ["-fsS", "--max-time", "2", "-H", "Authorization: Bearer " + secretCopy,
                                                "http://127.0.0.1:19090/proxies/auto"])
            var now: String? = nil
            if api.code == 0, let obj = try? JSONSerialization.jsonObject(with: Data(api.out.utf8)) as? [String: Any] {
                now = obj["now"] as? String
            }
            let foundRoute = now
            DispatchQueue.main.async {
                self.checking = false
                if self.state == .running {
                    self.exitIP = ip
                    self.route = foundRoute
                    self.updateUI()
                }
            }
        }
    }

    func routeText() -> String {
        if route == "primary" { return "Route: main (TCP 443)" }
        if route == "backup" { return "Route: backup (TCP 8443)" }
        return key?.backup != nil ? "Main + backup routes ready" : "Route: main (TCP 443)"
    }

    func updateUI() {
        let host = key?.primary.host ?? ""
        var look = PowerButton.Look.off
        var title = ""
        var detail = ""
        if busy {
            look = .busy
            title = busyText
            detail = host.isEmpty ? "" : "Server \(host)"
        } else if key == nil {
            title = "No server yet"
            detail = "Click Change Server… to set up a server or paste your Jabake key."
        } else {
            switch state {
            case .running:
                if let ip = exitIP {
                    if ip == host {
                        look = .on
                        title = "Protected"
                        detail = "Your internet goes through your server (\(ip)).\n\(routeText())"
                    } else if ip.isEmpty {
                        look = .busy
                        title = "No internet yet"
                        detail = "The VPN is on but nothing is getting through. It keeps retrying both routes. If this lasts, turn it off and on, or open the Log."
                    } else {
                        look = .busy
                        title = "On, but not tunneling"
                        detail = "Traffic is leaving from \(ip) instead of \(host). Turn it off and on again."
                    }
                } else {
                    look = .on
                    title = "Connecting…"
                    detail = "Checking the tunnel to \(host)…"
                }
            case .partial:
                look = .busy
                title = "Half running"
                detail = "One of the two engines stopped. Click the button to turn it off, then on again."
            case .legacy:
                look = .busy
                title = "Old version is running"
                detail = "Click the button to stop the old Jabake VPN connection, then click again to connect."
            case .stopped:
                title = "Off"
                detail = "Click the button to connect to \(host)."
            }
        }
        power.look = look
        titleLabel.stringValue = title
        detailLabel.stringValue = detail

        if let u = pendingUpdate {
            updateButton.title = "Update available: version \(u.version) — Install"
            updateButton.isHidden = false
            updateMenuItem.title = "Install Update (version \(u.version))…"
            updateMenuItem.isHidden = false
        } else {
            updateButton.isHidden = true
            updateMenuItem.isHidden = true
        }
        updateButton.isEnabled = !busy

        let isOn = (state != .stopped)
        stateMenuItem.title = "Jabake VPN: " + (busy ? busyText : title)
        toggleMenuItem.title = isOn ? "Turn Off" : "Turn On"
        toggleMenuItem.isEnabled = !busy
        if let button = statusItem?.button {
            let symbol = (look == .on) ? "lock.shield.fill" : (look == .busy ? "shield.lefthalf.filled" : "shield")
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: "Jabake VPN") {
                img.isTemplate = true
                button.image = img
                button.title = ""
            } else {
                button.title = look == .on ? "J●" : "J○"
            }
        }
    }

    // MARK: Turning on and off

    @objc func toggle() {
        if busy { return }
        guard key != nil else { changeServer(); return }
        switchEngine(on: state == .stopped) { _ in }
    }

    func switchEngine(on: Bool, completion: @escaping (Bool) -> Void) {
        guard let k = key else { completion(false); return }
        busy = true
        busyText = on ? "Connecting…" : "Disconnecting…"
        updateUI()

        if !on && state == .legacy {
            let r = adminRun("/usr/bin/pkill -f 'Application Support/Jabake VPN/config.json'; exit 0",
                             prompt: "Jabake VPN needs your password to stop the old version.")
            finish(ok: r.ok || r.cancelled, failTitle: "Couldn't stop the old version", failText: r.out, completion: completion)
            return
        }

        if on {
            let configs: Configs
            do {
                configs = try buildConfigs(k, secret: secret)
            } catch {
                finish(ok: false, failTitle: "Your Jabake key doesn't fit this app", failText: "\(error)", completion: completion)
                return
            }
            if needsInstall(configs) {
                busyText = "Installing…"
                updateUI()
                let r = installHelper(configs)
                if !r.ok {
                    if r.cancelled {
                        finish(ok: false, failTitle: "", failText: "", completion: completion)
                    } else {
                        finish(ok: false, failTitle: "Couldn't install the Jabake VPN switch", failText: r.out, completion: completion)
                    }
                    return
                }
                busyText = "Connecting…"
                updateUI()
            }
        }

        let command = on ? "start" : "stop"
        DispatchQueue.global(qos: .userInitiated).async {
            let r = runTool("/usr/bin/sudo", ["-n", helperCtl, command])
            let needsPassword = (r.code != 0) && (r.out.lowercased().contains("password") || r.out.lowercased().contains("sudo"))
            DispatchQueue.main.async {
                if needsPassword {
                    let a = adminRun("'\(helperCtl)' \(command)", prompt: "Jabake VPN needs your password to switch the VPN.")
                    self.finish(ok: a.ok || a.cancelled, failTitle: on ? "Jabake VPN couldn't connect" : "Jabake VPN couldn't disconnect",
                                failText: a.out, completion: completion)
                } else {
                    self.finish(ok: r.code == 0, failTitle: on ? "Jabake VPN couldn't connect" : "Jabake VPN couldn't disconnect",
                                failText: r.out, completion: completion)
                }
            }
        }
    }

    func finish(ok: Bool, failTitle: String, failText: String, completion: @escaping (Bool) -> Void) {
        busy = false
        exitIP = nil
        route = nil
        state = readEngineState()
        if state == .running { scheduleCheck() }
        updateUI()
        if !ok && !failTitle.isEmpty { showError(failTitle, failText) }
        completion(ok)
    }

    /// After the key changes: if the VPN is on, restart it with the new settings.
    func applyNewKey() {
        updateUI()
        if state == .stopped {
            let a = NSAlert()
            a.messageText = "Turn on Jabake VPN now?"
            a.informativeText = "Server: \(key?.primary.host ?? "")"
            a.addButton(withTitle: "Turn On")
            a.addButton(withTitle: "Not Now")
            if a.runModal() == .alertFirstButtonReturn { switchEngine(on: true) { _ in } }
        } else {
            switchEngine(on: false) { [weak self] _ in self?.switchEngine(on: true) { _ in } }
        }
    }

    // MARK: Buttons

    @objc func changeServer() {
        if busy { return }
        let a = NSAlert()
        a.messageText = "Change Server"
        a.informativeText = "Paste a Jabake key you already have, or set up a fresh Ubuntu server you just rented."
        a.addButton(withTitle: "Paste Key…")
        a.addButton(withTitle: "Set Up New Server…")
        a.addButton(withTitle: "Cancel")
        let r = a.runModal()
        if r == .alertFirstButtonReturn { pasteKey() }
        if r == .alertSecondButtonReturn { setUpServer() }
    }

    func pasteKey() {
        let a = NSAlert()
        a.messageText = "Paste your Jabake key"
        a.informativeText = "Your personal key starts with vless:// — paste both lines if you have two (main + backup). You get it from the person who runs your Jabake VPN server."
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 90))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 370, height: 90))
        tv.isRichText = false
        tv.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.autoresizingMask = [.width]
        scroll.documentView = tv
        a.accessoryView = scroll
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = tv
        guard a.runModal() == .alertFirstButtonReturn else { return }
        guard let k = parseKey(tv.string) else {
            if tv.string.contains("vless://") {
                showError("That key is incomplete", "Part of it is missing or got changed on the way. Ask for it again, then copy all of it, from vless:// to the very end.")
            } else {
                showError("That doesn't look like a Jabake key", "A Jabake key starts with vless:// and comes from the person who runs your server.")
            }
            return
        }
        saveKey(k)
        key = k
        applyNewKey()
    }

    func setUpServer() {
        busy = true
        busyText = "Setting up server…"
        updateUI()
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: launcherPath)
            var env = ProcessInfo.processInfo.environment
            env["JABAKE_ACTION"] = "setup-server"
            p.environment = env
            var ok = false
            do {
                try p.run()
                p.waitUntilExit()
                ok = (p.terminationStatus == 0)
            } catch {
                ok = false
            }
            let finished = ok
            DispatchQueue.main.async {
                self.busy = false
                let newKey = (try? String(contentsOfFile: keyFile, encoding: .utf8)).flatMap(parseKey)
                if finished, let k = newKey {
                    self.key = k
                    self.applyNewKey()
                } else {
                    self.updateUI()
                }
            }
        }
    }

    @objc func copyKey() {
        guard let k = key else { changeServer(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(k.text, forType: .string)
        let a = NSAlert()
        a.messageText = "Jabake key copied"
        a.informativeText = "To use it on an iPhone, paste it into the free OneXray app. Apps built on sing-box (like Hiddify) won't work with this server. Keep it private: it's your personal key."
        a.runModal()
    }

    @objc func openLog() {
        if fm.fileExists(atPath: engineLog) {
            NSWorkspace.shared.open(URL(fileURLWithPath: engineLog))
        } else {
            showError("No log yet", "The log appears after Jabake VPN is turned on for the first time.")
        }
    }

    // MARK: Updates

    @objc func checkForUpdatesManually() { checkForUpdates(manual: true) }
    @objc func checkForUpdatesQuietly() { checkForUpdates(manual: false) }

    func checkForUpdates(manual: Bool) {
        if updating { return }
        DispatchQueue.global(qos: .utility).async {
            let (found, why) = fetchManifest()
            DispatchQueue.main.async {
                if let m = found, m.build > currentBuild() {
                    self.pendingUpdate = m
                    self.updateUI()
                    if manual { self.installUpdate() }
                    return
                }
                if found != nil {
                    self.pendingUpdate = nil
                    self.updateUI()
                }
                if manual {
                    let a = NSAlert()
                    a.messageText = found != nil ? "Jabake VPN is up to date" : "Couldn't check for updates"
                    a.informativeText = found != nil ? "You have version \(currentVersion())." : why
                    a.runModal()
                }
            }
        }
    }

    @objc func installUpdate() {
        guard let m = pendingUpdate, !updating, !busy else { return }
        if bundlePath.contains("/AppTranslocation/") || bundlePath.hasPrefix("/Volumes/") {
            showError("Move Jabake VPN to Applications first",
                      "Updates can't be installed while the app runs from the installer or Downloads. Drag Jabake VPN into your Applications folder, open it from there, and try again.")
            return
        }
        let a = NSAlert()
        a.messageText = "Update to Jabake VPN \(m.version)?"
        a.informativeText = m.notes.isEmpty ? "A new version is ready." : m.notes
        a.addButton(withTitle: "Update")
        a.addButton(withTitle: "Later")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        updating = true
        busy = true
        busyText = "Updating…"
        updateUI()
        DispatchQueue.global(qos: .userInitiated).async {
            let prepared = prepareUpdate(m)
            DispatchQueue.main.async {
                self.finishUpdate(prepared)
            }
        }
    }

    func finishUpdate(_ p: PreparedUpdate) {
        defer { try? fm.removeItem(atPath: p.workDir) }
        if !p.error.isEmpty {
            updating = false
            busy = false
            updateUI()
            showError("The update didn't install", p.error + "\n\nNothing was changed.")
            return
        }
        let r = installStaged(p)
        if !r.ok {
            updating = false
            busy = false
            updateUI()
            showError("The update didn't install", r.out)
            return
        }
        var keyChanged = false
        if let s = p.manifest.server, let k = key, let nk = applyServer(s, to: k), nk.text != k.text {
            saveKey(nk)
            key = nk
            keyChanged = true
        }
        if touchesHelper(p.files) || keyChanged {
            try? fm.removeItem(atPath: installedFile)
            if readEngineState() != .stopped, let k = key, let c = try? buildConfigs(k, secret: secret) {
                busyText = "Applying update…"
                updateUI()
                let ir = installHelper(c)
                if !ir.ok && !ir.cancelled {
                    showError("The update installed, but the VPN couldn't restart", ir.out)
                }
            }
        }
        pendingUpdate = nil
        updating = false
        busy = false
        state = readEngineState()
        updateUI()
        if needsRelaunch(p.files) {
            relaunch()
            return
        }
        let a = NSAlert()
        a.messageText = "Updated to Jabake VPN \(p.manifest.version)"
        a.informativeText = p.manifest.notes
        a.runModal()
    }

    func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    // MARK: Uninstall

    @objc func uninstall() {
        let a = NSAlert()
        a.messageText = "Uninstall Jabake VPN?"
        a.informativeText = "This turns the VPN off and removes its engines, its on/off switch and your saved key from this Mac. You'll need your key again if you reinstall."
        a.addButton(withTitle: "Uninstall")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let script = "if [ -x /Library/JabakeVPN/jabakectl ]; then /Library/JabakeVPN/jabakectl stop >/dev/null 2>&1 || true; fi; "
            + "/usr/bin/pkill -f 'Application Support/Jabake VPN/config.json' 2>/dev/null || true; "
            + "/bin/rm -rf /Library/JabakeVPN /private/etc/sudoers.d/jabake-vpn; echo REMOVED"
        let r = adminRun(script, prompt: "Jabake VPN needs your password to uninstall.")
        if !r.ok {
            if !r.cancelled { showError("Couldn't uninstall", r.out) }
            return
        }
        try? fm.removeItem(atPath: dataDir)
        let done = NSAlert()
        done.messageText = "Jabake VPN was removed"
        done.informativeText = "Last step: drag the Jabake VPN app to the Trash."
        done.runModal()
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: bundlePath)])
        NSApp.terminate(nil)
    }

    func showError(_ title: String, _ text: String) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        var t = trimmed(text)
        if t.count > 900 { t = String(t.prefix(900)) + "…" }
        a.informativeText = t.isEmpty ? "Unknown error." : t
        a.runModal()
    }
}

// MARK: - Main

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.regular)
app.run()
