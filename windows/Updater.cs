// Signed updates for Jabake VPN for Windows.
// manifest.json is signed with Ed25519; only the public key is in the app. Every download is pinned by SHA-256.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;
using System.Web.Script.Serialization;

namespace JabakeVPN
{
    /// Ed25519 signature check (RFC 8032), written out so it works on every Windows 10/11 PC.
    static class Ed25519
    {
        static readonly BigInteger P = BigInteger.Pow(2, 255) - 19;
        static readonly BigInteger L = BigInteger.Pow(2, 252) + BigInteger.Parse("27742317777372353535851937790883648493");
        static readonly BigInteger D = Mod(-121665 * Inv(121666));
        static readonly BigInteger I = BigInteger.ModPow(2, (P - 1) / 4, P);
        static readonly BigInteger[] B;

        static Ed25519()
        {
            BigInteger by = Mod(4 * Inv(5));
            BigInteger bx = RecoverX(by, 0);
            B = new[] { bx, by, BigInteger.One, Mod(bx * by) };
        }

        static BigInteger Mod(BigInteger a) { BigInteger r = a % P; return r.Sign < 0 ? r + P : r; }
        static BigInteger Inv(BigInteger a) { return BigInteger.ModPow(Mod(a), P - 2, P); }

        static BigInteger RecoverX(BigInteger y, int sign)
        {
            if (y >= P) return -1;
            BigInteger x2 = Mod((y * y - 1) * Inv(D * y * y + 1));
            if (x2.IsZero) return sign == 0 ? BigInteger.Zero : (BigInteger)(-1);
            BigInteger x = BigInteger.ModPow(x2, (P + 3) / 8, P);
            if (Mod(x * x - x2) != 0) x = Mod(x * I);
            if (Mod(x * x - x2) != 0) return -1;
            if ((int)(x % 2) != sign) x = P - x;
            return x;
        }

        // Extended coordinates (X, Y, Z, T)
        static BigInteger[] Add(BigInteger[] p, BigInteger[] q)
        {
            BigInteger a = Mod((p[1] - p[0]) * (q[1] - q[0]));
            BigInteger b = Mod((p[1] + p[0]) * (q[1] + q[0]));
            BigInteger c = Mod(2 * p[3] * q[3] * D);
            BigInteger d = Mod(2 * p[2] * q[2]);
            BigInteger e = b - a, f = d - c, g = d + c, h = b + a;
            return new[] { Mod(e * f), Mod(g * h), Mod(f * g), Mod(e * h) };
        }

        static BigInteger[] Mul(BigInteger s, BigInteger[] p)
        {
            BigInteger[] q = { BigInteger.Zero, BigInteger.One, BigInteger.One, BigInteger.Zero };
            while (s > 0)
            {
                if (!s.IsEven) q = Add(q, p);
                p = Add(p, p);
                s >>= 1;
            }
            return q;
        }

        static bool Equal(BigInteger[] p, BigInteger[] q)
        {
            return Mod(p[0] * q[2] - q[0] * p[2]) == 0 && Mod(p[1] * q[2] - q[1] * p[2]) == 0;
        }

        static BigInteger FromLE(byte[] b, int off, int len)
        {
            var t = new byte[len + 1];
            Array.Copy(b, off, t, 0, len);
            return new BigInteger(t);
        }

        static BigInteger[] Decompress(byte[] b, int off)
        {
            var t = new byte[32];
            Array.Copy(b, off, t, 0, 32);
            int sign = t[31] >> 7;
            t[31] &= 0x7f;
            BigInteger y = FromLE(t, 0, 32);
            BigInteger x = RecoverX(y, sign);
            if (x.Sign < 0) return null;
            return new[] { x, y, BigInteger.One, Mod(x * y) };
        }

        public static bool Verify(byte[] publicKey, byte[] message, byte[] signature)
        {
            if (publicKey == null || publicKey.Length != 32 || signature == null || signature.Length != 64) return false;
            BigInteger[] a = Decompress(publicKey, 0);
            BigInteger[] r = Decompress(signature, 0);
            if (a == null || r == null) return false;
            BigInteger s = FromLE(signature, 32, 32);
            if (s >= L) return false;
            byte[] h;
            using (var sha = SHA512.Create())
            {
                var buf = new byte[64 + message.Length];
                Array.Copy(signature, 0, buf, 0, 32);
                Array.Copy(publicKey, 0, buf, 32, 32);
                Array.Copy(message, 0, buf, 64, message.Length);
                h = sha.ComputeHash(buf);
            }
            BigInteger k = FromLE(h, 0, 64) % L;
            return Equal(Mul(s, B), Add(r, Mul(k, a)));
        }
    }

    class UpdateFile { public string Dest, Url, Sha256; }
    class EngineAsset { public string Name, Version, Url, Sha256, Member; }
    class ServerSpec { public string Host, Sni, Pbk, Sid, Sni2, Svc; public int Port, Port2; }

    class Manifest
    {
        public int Build;
        public string Version = "", Notes = "";
        public List<UpdateFile> Files = new List<UpdateFile>();
        public List<EngineAsset> Engines = new List<EngineAsset>();
        public ServerSpec Server;
    }

    class StagedFile { public string Tmp, Dest; }

    class PreparedUpdate
    {
        public Manifest Manifest;
        public List<StagedFile> Files = new List<StagedFile>();
        public string WorkDir;
        public string Error = "";
    }

    static class Updater
    {
        static int Int(object o) { try { return Convert.ToInt32(o); } catch { return 0; } }
        static string Str(Dictionary<string, object> d, string k) { object v; return d.TryGetValue(k, out v) ? v as string : null; }

        public static Manifest Parse(string json)
        {
            var o = new JavaScriptSerializer().DeserializeObject(json) as Dictionary<string, object>;
            if (o == null || !o.ContainsKey("build") || Str(o, "version") == null) return null;
            var m = new Manifest { Build = Int(o["build"]), Version = Str(o, "version"), Notes = Str(o, "notes") ?? "" };
            object filesObj;
            if (o.TryGetValue("files", out filesObj) && filesObj is object[])
            {
                foreach (var item in (object[])filesObj)
                {
                    var f = item as Dictionary<string, object>;
                    if (f == null) return null;
                    string dest = Str(f, "dest"), url = Str(f, "url"), sha = Str(f, "sha256");
                    if (!App.Matches(dest, @"^[A-Za-z0-9._ -]+\.(exe|json|txt)$") || dest.Contains("..")) return null;
                    if (url == null || !url.StartsWith("https://", StringComparison.Ordinal)) return null;
                    if (!App.Matches(sha, "^[0-9a-f]{64}$")) return null;
                    m.Files.Add(new UpdateFile { Dest = dest, Url = url, Sha256 = sha });
                }
            }
            object enginesObj;
            if (o.TryGetValue("engines", out enginesObj) && enginesObj is Dictionary<string, object>)
            {
                foreach (var kv in (Dictionary<string, object>)enginesObj)
                {
                    if (kv.Key != "xray" && kv.Key != "sing-box") return null;
                    var e = kv.Value as Dictionary<string, object>;
                    if (e == null || Str(e, "version") == null) return null;
                    object assetObj;
                    if (!e.TryGetValue("x64", out assetObj)) continue;
                    var a = assetObj as Dictionary<string, object>;
                    if (a == null) return null;
                    string url = Str(a, "url"), sha = Str(a, "sha256"), member = Str(a, "member");
                    if (url == null || !url.StartsWith("https://", StringComparison.Ordinal)) return null;
                    if (!App.Matches(sha, "^[0-9a-f]{64}$")) return null;
                    if (!App.Matches(member, "^[A-Za-z0-9._/-]+$") || member.Contains("..")) return null;
                    m.Engines.Add(new EngineAsset { Name = kv.Key, Version = Str(e, "version"), Url = url, Sha256 = sha, Member = member });
                }
            }
            object serverObj;
            if (o.TryGetValue("server", out serverObj) && serverObj is Dictionary<string, object>)
            {
                var s = (Dictionary<string, object>)serverObj;
                if (Str(s, "host") != null && Str(s, "sni") != null && Str(s, "pbk") != null && Str(s, "sid") != null)
                {
                    m.Server = new ServerSpec
                    {
                        Host = Str(s, "host"), Port = s.ContainsKey("port") ? Int(s["port"]) : 0,
                        Sni = Str(s, "sni"), Pbk = Str(s, "pbk"), Sid = Str(s, "sid"),
                        Port2 = s.ContainsKey("port2") ? Int(s["port2"]) : 0, Sni2 = Str(s, "sni2") ?? "", Svc = Str(s, "svc") ?? "",
                    };
                }
            }
            return m;
        }

        /// Downloads the feed and checks its signature before reading anything in it. Returns null + reason on failure.
        public static Manifest Fetch(out string why)
        {
            why = "";
            string dir = Path.Combine(Path.GetTempPath(), "jabake-feed-" + Guid.NewGuid().ToString("N"));
            try
            {
                Directory.CreateDirectory(dir);
                App.Download(App.UpdateFeed + "/manifest.json", Path.Combine(dir, "m.json"));
                App.Download(App.UpdateFeed + "/manifest.sig", Path.Combine(dir, "m.sig"));
                byte[] data = File.ReadAllBytes(Path.Combine(dir, "m.json"));
                byte[] sig = Convert.FromBase64String(File.ReadAllText(Path.Combine(dir, "m.sig")).Trim());
                if (!Ed25519.Verify(Convert.FromBase64String(App.UpdatePublicKey), data, sig))
                {
                    why = "The update didn't carry a valid signature, so it was ignored.";
                    return null;
                }
                var m = Parse(Encoding.UTF8.GetString(data));
                if (m == null) why = "The update information was unreadable.";
                return m;
            }
            catch (Exception)
            {
                why = "Couldn't reach the update server. Check your internet connection and try again.";
                return null;
            }
            finally { try { Directory.Delete(dir, true); } catch { } }
        }

        public static string EngineVersion(string name)
        {
            string exe = Path.Combine(App.EngineDir, name + ".exe");
            if (!File.Exists(exe)) return "";
            string o;
            if (App.RunHidden(exe, "version", 8000, out o) != 0) return "";
            string first = o.Split('\n')[0].Trim();
            var parts = first.Split(' ');
            if (name == "xray" && parts.Length >= 2 && parts[0] == "Xray") return parts[1];
            if (name == "sing-box" && parts.Length >= 3 && parts[1] == "version") return parts[2];
            return "";
        }

        /// Downloads and verifies everything. Nothing in the app changes here.
        public static PreparedUpdate Prepare(Manifest m)
        {
            var p = new PreparedUpdate { Manifest = m, WorkDir = Path.Combine(Path.GetTempPath(), "jabake-update-" + Guid.NewGuid().ToString("N")) };
            try
            {
                Directory.CreateDirectory(p.WorkDir);
                int i = 0;
                foreach (var f in m.Files)
                {
                    if (App.Sha256File(Path.Combine(App.InstallDir, f.Dest)) == f.Sha256) continue;
                    string tmp = Path.Combine(p.WorkDir, "file" + (i++));
                    App.Download(f.Url, tmp);
                    if (App.Sha256File(tmp) != f.Sha256) { p.Error = f.Dest + " didn't match its fingerprint, so the update was stopped."; return p; }
                    p.Files.Add(new StagedFile { Tmp = tmp, Dest = f.Dest });
                }
                foreach (var e in m.Engines)
                {
                    if (EngineVersion(e.Name) == e.Version) continue;
                    string zip = Path.Combine(p.WorkDir, e.Name + ".zip");
                    App.Download(e.Url, zip);
                    if (App.Sha256File(zip) != e.Sha256) { p.Error = "The " + e.Name + " download didn't match its fingerprint, so the update was stopped."; return p; }
                    string outFile = Path.Combine(p.WorkDir, e.Name + ".exe");
                    using (var z = ZipFile.OpenRead(zip))
                    {
                        var entry = z.Entries.FirstOrDefault(x => x.FullName.Replace('\\', '/') == e.Member);
                        if (entry == null) { p.Error = "Couldn't unpack the " + e.Name + " engine."; return p; }
                        entry.ExtractToFile(outFile, true);
                    }
                    p.Files.Add(new StagedFile { Tmp = outFile, Dest = "engines\\" + e.Name + ".exe" });
                }
            }
            catch (Exception ex)
            {
                p.Error = "Couldn't download the update: " + ex.Message;
            }
            return p;
        }

        public static bool TouchesEngines(PreparedUpdate p)
        {
            return p.Files.Any(f => f.Dest.StartsWith("engines\\", StringComparison.Ordinal) || f.Dest.EndsWith(".json", StringComparison.Ordinal));
        }

        public static bool ReplacesApp(PreparedUpdate p)
        {
            return p.Files.Any(f => string.Equals(f.Dest, Path.GetFileName(App.ExePath), StringComparison.OrdinalIgnoreCase));
        }

        /// Moves verified files into place. The running app file is renamed first (Windows allows that), then replaced.
        public static string Install(PreparedUpdate p)
        {
            try
            {
                foreach (var f in p.Files)
                {
                    string dest = Path.Combine(App.InstallDir, f.Dest);
                    string old = dest + ".old";
                    if (File.Exists(old)) { try { File.Delete(old); } catch { old = dest + "." + Guid.NewGuid().ToString("N") + ".old"; } }
                    if (File.Exists(dest)) File.Move(dest, old);
                    File.Copy(f.Tmp, dest, true);
                    try { File.Delete(old); } catch { }
                }
                File.WriteAllText(App.AppliedBuildFile, p.Manifest.Build + "\r\n");
                File.WriteAllText(App.AppliedVersionFile, p.Manifest.Version + "\r\n");
                return "";
            }
            catch (Exception e) { return "Couldn't install the update: " + e.Message; }
        }

        /// Leftovers from replacing the running app last time.
        public static void CleanOldFiles()
        {
            foreach (string dir in new[] { App.InstallDir, App.EngineDir })
            {
                try { foreach (string f in Directory.GetFiles(dir, "*.old")) { try { File.Delete(f); } catch { } } } catch { }
            }
        }

        /// Rewrites a key for a moved/re-keyed server, keeping the person's own ID.
        public static Key ApplyServer(ServerSpec s, Key k)
        {
            if (!App.Matches(s.Host, "^[A-Za-z0-9.-]+$") || s.Port <= 0 || s.Port >= 65536) return null;
            if (!App.Matches(s.Sni, "^[A-Za-z0-9.-]+$") || !App.Matches(s.Pbk, "^[A-Za-z0-9_-]{40,50}$") || !App.Matches(s.Sid, "^[0-9a-fA-F]{0,16}$")) return null;
            string uuid = k.Primary.Uuid;
            var lines = new List<string> {
                "vless://" + uuid + "@" + s.Host + ":" + s.Port + "?encryption=none&flow=xtls-rprx-vision&security=reality&sni=" + s.Sni + "&fp=chrome&pbk=" + s.Pbk + "&sid=" + s.Sid + "&type=tcp#Jabake%20VPN" };
            if (s.Port2 > 0 && s.Port2 < 65536 && App.Matches(s.Sni2, "^[A-Za-z0-9.-]+$") && App.Matches(s.Svc, "^[A-Za-z0-9_.-]+$"))
                lines.Add("vless://" + uuid + "@" + s.Host + ":" + s.Port2 + "?encryption=none&security=reality&sni=" + s.Sni2 + "&fp=chrome&pbk=" + s.Pbk + "&sid=" + s.Sid + "&type=grpc&serviceName=" + s.Svc + "#Jabake%20Backup");
            return Key.Parse(string.Join("\n", lines));
        }
    }
}
