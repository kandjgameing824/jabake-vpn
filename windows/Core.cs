// Jabake VPN for Windows: keys, engine configs, engines, and small helpers.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;

namespace JabakeVPN
{
    static class App
    {
        public const string Version = "1.0.0";
        public const int Build = 1;
        public const string TaskName = "Jabake VPN";
        public const string UpdateFeed = "https://jabake-vpn.vercel.app/u/f11b05b886a8b7e2b931ddb8/win";
        public const string UpdatePublicKey = "pchyIRL48k3qKxaFfTIWavktXCaoq7czR4GZJfvv2ZY=";
        public const int ApiPort = 41890;
        public const int XrayPort = 41808;

        public static readonly string ExePath = System.Reflection.Assembly.GetExecutingAssembly().Location;
        public static readonly string InstallDir = Path.GetDirectoryName(ExePath);
        public static readonly string EngineDir = Path.Combine(InstallDir, "engines");
        public static readonly string DataDir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Jabake VPN");
        public static readonly string RunDir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Jabake VPN");
        public static readonly string KeyFile = Path.Combine(DataDir, "key.dat");
        public static readonly string LogFile = Path.Combine(RunDir, "engine.log");
        public static readonly string AppliedBuildFile = Path.Combine(InstallDir, "applied-build");
        public static readonly string AppliedVersionFile = Path.Combine(InstallDir, "applied-version");

        public static int CurrentBuild()
        {
            int applied = 0;
            try { int.TryParse(File.ReadAllText(AppliedBuildFile).Trim(), out applied); } catch { }
            return Math.Max(Build, applied);
        }

        public static string CurrentVersion()
        {
            try
            {
                string v = File.ReadAllText(AppliedVersionFile).Trim();
                int b = 0;
                int.TryParse(File.ReadAllText(AppliedBuildFile).Trim(), out b);
                if (v.Length > 0 && b > Build) return v;
            }
            catch { }
            return Version;
        }

        public static bool IsElevated()
        {
            using (var id = WindowsIdentity.GetCurrent())
                return new WindowsPrincipal(id).IsInRole(WindowsBuiltInRole.Administrator);
        }

        public static bool Matches(string s, string pattern)
        {
            return s != null && Regex.IsMatch(s, pattern);
        }

        public static string Sha256File(string path)
        {
            try
            {
                using (var sha = SHA256.Create())
                using (var f = File.OpenRead(path))
                    return BitConverter.ToString(sha.ComputeHash(f)).Replace("-", "").ToLowerInvariant();
            }
            catch { return null; }
        }

        /// Runs a program hidden and returns its exit code and output (or -1 on failure).
        public static int RunHidden(string file, string args, int timeoutMs, out string output)
        {
            output = "";
            try
            {
                var psi = new ProcessStartInfo(file, args)
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    WorkingDirectory = InstallDir,
                };
                using (var p = Process.Start(psi))
                {
                    var err = p.StandardError.ReadToEndAsync();
                    string o = p.StandardOutput.ReadToEnd();
                    if (!p.WaitForExit(timeoutMs)) { try { p.Kill(); } catch { } return -1; }
                    output = o + err.Result;
                    return p.ExitCode;
                }
            }
            catch (Exception e) { output = e.Message; return -1; }
        }

        public static void EnableModernTls()
        {
            try { ServicePointManager.SecurityProtocol |= (SecurityProtocolType)3072 | (SecurityProtocolType)12288; }
            catch { ServicePointManager.SecurityProtocol |= (SecurityProtocolType)3072; }
        }

        /// HTTPS GET. direct=true ignores any system proxy so the request goes through the tunnel itself.
        public static string HttpGet(string url, int timeoutMs, bool direct, string bearer)
        {
            var req = (HttpWebRequest)WebRequest.Create(url);
            req.Timeout = timeoutMs;
            req.ReadWriteTimeout = timeoutMs;
            req.UserAgent = "JabakeVPN/" + Version;
            if (direct) req.Proxy = null;
            if (bearer != null) req.Headers["Authorization"] = "Bearer " + bearer;
            using (var resp = (HttpWebResponse)req.GetResponse())
            using (var r = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                return r.ReadToEnd();
        }

        public static void Download(string url, string path)
        {
            if (!url.StartsWith("https://", StringComparison.Ordinal)) throw new Exception("Only https downloads are allowed.");
            var req = (HttpWebRequest)WebRequest.Create(url);
            req.Timeout = 60000;
            req.ReadWriteTimeout = 120000;
            req.UserAgent = "JabakeVPN/" + Version;
            using (var resp = (HttpWebResponse)req.GetResponse())
            using (var s = resp.GetResponseStream())
            using (var f = File.Create(path))
                s.CopyTo(f);
        }
    }

    // ---------------------------------------------------------------- Jabake key (vless:// links)

    class Route
    {
        public string Host, Uuid, Sni, Pbk, Sid, Type, Service;
        public int Port;
    }

    class Key
    {
        public Route Primary;
        public Route Backup;
        public string Text;

        static readonly Regex Link = new Regex(
            @"^vless://([0-9a-fA-F-]{36})@(\[[0-9a-fA-F:]+\]|[A-Za-z0-9.-]+):(\d{1,5})/?\?([^#\s]*)(#\S*)?$");

        public static Route ParseRoute(string raw)
        {
            int i = raw.IndexOf("vless://", StringComparison.Ordinal);
            if (i < 0) return null;
            var m = Link.Match(raw.Substring(i));
            if (!m.Success) return null;
            var q = new Dictionary<string, string>();
            foreach (string part in m.Groups[4].Value.Split('&'))
            {
                if (part.Length == 0) continue;
                int eq = part.IndexOf('=');
                string k = eq < 0 ? part : part.Substring(0, eq);
                string v = eq < 0 ? "" : Uri.UnescapeDataString(part.Substring(eq + 1).Replace('+', ' '));
                q[k] = v;
            }
            Func<string, string> get = n => q.ContainsKey(n) ? q[n] : "";
            var r = new Route
            {
                Uuid = m.Groups[1].Value,
                Host = m.Groups[2].Value.Trim('[', ']'),
                Port = int.Parse(m.Groups[3].Value),
                Sni = get("sni"),
                Pbk = get("pbk"),
                Sid = get("sid"),
                Type = (q.ContainsKey("type") ? q["type"] : "tcp").ToLowerInvariant(),
                Service = get("serviceName"),
            };
            if (!App.Matches(r.Uuid, "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")) return null;
            if (!App.Matches(r.Host, "^[A-Za-z0-9.:-]+$")) return null;
            if (r.Port < 1 || r.Port > 65535) return null;
            if (!App.Matches(r.Sni, "^[A-Za-z0-9.-]+$")) return null;
            if (!App.Matches(r.Pbk, "^[A-Za-z0-9_-]{40,50}$")) return null;
            if (!App.Matches(r.Sid, "^[0-9a-fA-F]{0,16}$")) return null;
            if (!App.Matches(r.Type, "^(tcp|raw|grpc)$")) return null;
            if (!App.Matches(r.Service, "^[A-Za-z0-9_.-]*$")) return null;
            if (r.Type == "grpc" && r.Service.Length == 0) return null;
            return r;
        }

        public static Key Parse(string text)
        {
            if (text == null) return null;
            var routes = new List<Route>();
            var links = new List<string>();
            foreach (string t in Regex.Split(text, @"\s+"))
            {
                int i = t.IndexOf("vless://", StringComparison.Ordinal);
                if (i < 0) continue;
                var r = ParseRoute(t);
                if (r == null) continue;
                routes.Add(r);
                links.Add(t.Substring(i));
            }
            var primary = routes.FirstOrDefault(r => r.Type != "grpc");
            if (primary == null) return null;
            return new Key { Primary = primary, Backup = routes.FirstOrDefault(r => r.Type == "grpc"), Text = string.Join("\r\n", links) };
        }

        // Saved with Windows' per-user encryption (DPAPI), so only this Windows account can read it.
        public static Key Load()
        {
            try
            {
                byte[] enc = File.ReadAllBytes(App.KeyFile);
                byte[] raw = ProtectedData.Unprotect(enc, Entropy, DataProtectionScope.CurrentUser);
                return Parse(Encoding.UTF8.GetString(raw));
            }
            catch { return null; }
        }

        public void Save()
        {
            Directory.CreateDirectory(App.DataDir);
            byte[] enc = ProtectedData.Protect(Encoding.UTF8.GetBytes(Text), Entropy, DataProtectionScope.CurrentUser);
            File.WriteAllBytes(App.KeyFile, enc);
        }

        static readonly byte[] Entropy = Encoding.UTF8.GetBytes("jabake-vpn-key-v1");

        public static void Delete()
        {
            try { File.Delete(App.KeyFile); } catch { }
        }
    }

    // ---------------------------------------------------------------- Engine configs

    static class Configs
    {
        /// The server's IP address. Looked up before the tunnel starts, so the engines never need DNS for it.
        public static string ResolveIP(string host)
        {
            IPAddress ip;
            if (IPAddress.TryParse(host, out ip)) return ip.ToString();
            var all = Dns.GetHostAddresses(host);
            var v4 = all.FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork);
            var pick = v4 ?? all.FirstOrDefault();
            if (pick == null) throw new Exception("Couldn't find the address of " + host + ".");
            return pick.ToString();
        }

        static string Cidr(string ip)
        {
            return ip + (ip.Contains(":") ? "/128" : "/32");
        }

        public static void Build(Key k, string secret, out string front, out string xray, out string serverIP)
        {
            bool single = k.Backup == null;
            Route p = k.Primary;
            Route b = k.Backup ?? k.Primary;
            string ip1 = ResolveIP(p.Host);
            string ip2 = ResolveIP(b.Host);
            serverIP = ip1;
            var exclude = new List<string> { "\"" + Cidr(ip1) + "\"" };
            if (ip2 != ip1) exclude.Add("\"" + Cidr(ip2) + "\"");

            var values = new List<KeyValuePair<string, string>>
            {
                Kv("__SERVER2__", ip2), Kv("__PORT2__", b.Port.ToString()), Kv("__UUID2__", b.Uuid),
                Kv("__SNI2__", b.Sni), Kv("__PBK2__", b.Pbk), Kv("__SID2__", b.Sid), Kv("__SVC__", b.Service),
                Kv("__SERVER__", ip1), Kv("__PORT__", p.Port.ToString()), Kv("__UUID__", p.Uuid),
                Kv("__SNI__", p.Sni), Kv("__PBK__", p.Pbk), Kv("__SID__", p.Sid),
                Kv("__SECRET__", secret), Kv("__EXCLUDE__", string.Join(", ", exclude)),
            };
            front = Fill(single ? "config-template-single.json" : "config-template.json", values);
            xray = Fill(single ? "xray-client-template-single.json" : "xray-client-template.json", values);
        }

        static KeyValuePair<string, string> Kv(string a, string b) { return new KeyValuePair<string, string>(a, b); }

        static string Fill(string name, List<KeyValuePair<string, string>> values)
        {
            string path = Path.Combine(App.InstallDir, name);
            if (!File.Exists(path)) throw new Exception("The app is missing " + name + ". Reinstall Jabake VPN.");
            string t = File.ReadAllText(path);
            foreach (var kv in values) t = t.Replace(kv.Key, kv.Value);
            try { new JavaScriptSerializer().DeserializeObject(t); }
            catch (Exception e) { throw new Exception(name + " produced invalid settings: " + e.Message); }
            return t;
        }

        public static string NewSecret()
        {
            var bytes = new byte[16];
            using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(bytes);
            return BitConverter.ToString(bytes).Replace("-", "").ToLowerInvariant();
        }
    }

    // ---------------------------------------------------------------- Engines (xray + sing-box)

    enum EngineState { Stopped, Running, Partial }

    class Engines
    {
        Process xray, tunnel;
        IntPtr job = IntPtr.Zero;
        readonly object logLock = new object();
        StreamWriter log;
        public string Secret = "";
        public string ServerIP = "";
        public bool Single;

        public string XrayExe { get { return Path.Combine(App.EngineDir, "xray.exe"); } }
        public string TunnelExe { get { return Path.Combine(App.EngineDir, "sing-box.exe"); } }

        public EngineState State
        {
            get
            {
                bool a = Alive(xray), b = Alive(tunnel);
                if (a && b) return EngineState.Running;
                if (a || b) return EngineState.Partial;
                return EngineState.Stopped;
            }
        }

        static bool Alive(Process p)
        {
            try { return p != null && !p.HasExited; } catch { return false; }
        }

        /// Starts both engines. Returns "" on success, or a message explaining what went wrong.
        public string Start(Key k)
        {
            Stop();
            KillStale();
            string front, xrayCfg, ip;
            Secret = Configs.NewSecret();
            Single = k.Backup == null;
            try { Configs.Build(k, Secret, out front, out xrayCfg, out ip); }
            catch (Exception e) { return e.Message; }
            ServerIP = ip;
            foreach (string exe in new[] { XrayExe, TunnelExe })
                if (!File.Exists(exe)) return "The app is missing " + Path.GetFileName(exe) + ". Reinstall Jabake VPN.";

            Directory.CreateDirectory(App.RunDir);
            string xrayPath = Path.Combine(App.RunDir, "xray.json");
            string frontPath = Path.Combine(App.RunDir, "sing-box.json");
            File.WriteAllText(xrayPath, xrayCfg, new UTF8Encoding(false));
            File.WriteAllText(frontPath, front, new UTF8Encoding(false));
            OpenLog();
            Log("---- " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " connecting to " + ip + " (Jabake VPN " + App.CurrentVersion() + ")");
            EnsureJob();

            try { xray = Launch(XrayExe, "run -c \"" + xrayPath + "\"", "xray"); }
            catch (Exception e) { Stop(); return "Couldn't start the xray engine: " + e.Message; }
            if (!WaitFor(() => PortOpen(App.XrayPort), xray, 6000))
            {
                string tail = Tail();
                Stop();
                return "The xray engine stopped while starting.\n\n" + tail;
            }

            try { tunnel = Launch(TunnelExe, "run -c \"" + frontPath + "\" -D \"" + App.RunDir + "\"", "tunnel"); }
            catch (Exception e) { Stop(); return "Couldn't start the tunnel engine: " + e.Message; }
            bool up = WaitFor(() => ApiUp(), tunnel, 20000);
            if (up) { Thread.Sleep(1500); up = Alive(tunnel) && Alive(xray); }
            if (!up)
            {
                string tail = Tail();
                Stop();
                return "The tunnel engine stopped while starting.\n\n" + tail;
            }
            Log("---- connected");
            return "";
        }

        public void Stop()
        {
            foreach (var p in new[] { tunnel, xray })
            {
                try { if (p != null && !p.HasExited) { p.Kill(); p.WaitForExit(4000); } } catch { }
            }
            if (tunnel != null || xray != null) Log("---- " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " disconnected");
            tunnel = null;
            xray = null;
        }

        /// Engines left over from a crash, matched by their exact file path so other apps' copies are never touched.
        void KillStale()
        {
            foreach (string name in new[] { "sing-box", "xray" })
            {
                string want = Path.Combine(App.EngineDir, name + ".exe");
                foreach (var p in Process.GetProcessesByName(name))
                {
                    try
                    {
                        if (string.Equals(p.MainModule.FileName, want, StringComparison.OrdinalIgnoreCase))
                        {
                            p.Kill();
                            p.WaitForExit(3000);
                        }
                    }
                    catch { }
                }
            }
        }

        Process Launch(string exe, string args, string tag)
        {
            var psi = new ProcessStartInfo(exe, args)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                WorkingDirectory = App.RunDir,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8,
            };
            var p = new Process { StartInfo = psi, EnableRaisingEvents = true };
            DataReceivedEventHandler h = (s, e) => { if (e.Data != null) Log("[" + tag + "] " + e.Data); };
            p.OutputDataReceived += h;
            p.ErrorDataReceived += h;
            p.Start();
            try { p.PriorityClass = ProcessPriorityClass.Normal; } catch { }
            if (job != IntPtr.Zero) AssignProcessToJobObject(job, p.Handle);
            p.BeginOutputReadLine();
            p.BeginErrorReadLine();
            return p;
        }

        static bool WaitFor(Func<bool> ready, Process p, int ms)
        {
            var sw = Stopwatch.StartNew();
            while (sw.ElapsedMilliseconds < ms)
            {
                if (!Alive(p)) return false;
                if (ready()) return true;
                Thread.Sleep(250);
            }
            return Alive(p) && ready();
        }

        static bool PortOpen(int port)
        {
            try
            {
                using (var c = new TcpClient())
                {
                    var ar = c.BeginConnect(IPAddress.Loopback, port, null, null);
                    if (!ar.AsyncWaitHandle.WaitOne(400)) return false;
                    c.EndConnect(ar);
                    return true;
                }
            }
            catch { return false; }
        }

        bool ApiUp()
        {
            try { App.HttpGet("http://127.0.0.1:" + App.ApiPort + "/version", 800, true, Secret); return true; }
            catch { return false; }
        }

        /// Which route sing-box is using right now: "primary", "backup", or null.
        public string ActiveRoute()
        {
            if (Single) return "primary";
            try
            {
                string json = App.HttpGet("http://127.0.0.1:" + App.ApiPort + "/proxies/auto", 1500, true, Secret);
                var o = new JavaScriptSerializer().DeserializeObject(json) as Dictionary<string, object>;
                if (o != null && o.ContainsKey("now")) return o["now"] as string;
            }
            catch { }
            return null;
        }

        // ---- log

        void OpenLog()
        {
            lock (logLock)
            {
                if (log != null) return;
                try
                {
                    var fi = new FileInfo(App.LogFile);
                    bool append = fi.Exists && fi.Length < 1024 * 1024;
                    var fs = new FileStream(App.LogFile, append ? FileMode.Append : FileMode.Create, FileAccess.Write, FileShare.ReadWrite);
                    log = new StreamWriter(fs, new UTF8Encoding(false)) { AutoFlush = true };
                }
                catch { log = null; }
            }
        }

        public void Log(string line)
        {
            lock (logLock)
            {
                try { if (log != null) log.WriteLine(line); } catch { }
            }
        }

        public string Tail()
        {
            try
            {
                string text;
                using (var fs = new FileStream(App.LogFile, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                using (var r = new StreamReader(fs)) text = r.ReadToEnd();
                var lines = text.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
                int start = 0;
                for (int i = lines.Length - 1; i >= 0; i--) if (lines[i].StartsWith("---- ") && lines[i].Contains("connecting")) { start = i + 1; break; }
                var last = lines.Skip(Math.Max(start, lines.Length - 12)).ToArray();
                return last.Length == 0 ? "(no details in the log)" : string.Join("\n", last);
            }
            catch { return "(no log)"; }
        }

        // ---- job object: if Jabake VPN closes or crashes, Windows stops the engines with it.

        void EnsureJob()
        {
            if (job != IntPtr.Zero) return;
            IntPtr j = CreateJobObject(IntPtr.Zero, null);
            if (j == IntPtr.Zero) return;
            var info = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
            info.BasicLimitInformation.LimitFlags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
            int len = Marshal.SizeOf(typeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION));
            IntPtr ptr = Marshal.AllocHGlobal(len);
            try
            {
                Marshal.StructureToPtr(info, ptr, false);
                if (SetInformationJobObject(j, 9, ptr, (uint)len)) job = j;
            }
            finally { Marshal.FreeHGlobal(ptr); }
        }

        [StructLayout(LayoutKind.Sequential)]
        struct JOBOBJECT_BASIC_LIMIT_INFORMATION
        {
            public long PerProcessUserTimeLimit;
            public long PerJobUserTimeLimit;
            public uint LimitFlags;
            public UIntPtr MinimumWorkingSetSize;
            public UIntPtr MaximumWorkingSetSize;
            public uint ActiveProcessLimit;
            public UIntPtr Affinity;
            public uint PriorityClass;
            public uint SchedulingClass;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct IO_COUNTERS
        {
            public ulong ReadOperationCount, WriteOperationCount, OtherOperationCount;
            public ulong ReadTransferCount, WriteTransferCount, OtherTransferCount;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        {
            public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
            public IO_COUNTERS IoInfo;
            public UIntPtr ProcessMemoryLimit;
            public UIntPtr JobMemoryLimit;
            public UIntPtr PeakProcessMemoryUsed;
            public UIntPtr PeakJobMemoryUsed;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        static extern IntPtr CreateJobObject(IntPtr attributes, string name);

        [DllImport("kernel32.dll")]
        static extern bool SetInformationJobObject(IntPtr job, int infoClass, IntPtr info, uint length);

        [DllImport("kernel32.dll")]
        static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
    }

    // ---------------------------------------------------------------- Opening without a UAC prompt

    static class Launcher
    {
        /// Registers a Task Scheduler entry that opens Jabake VPN with admin rights without asking every time.
        /// Run once by the installer (which already has admin rights).
        public static int RegisterTask()
        {
            string sid;
            using (var id = WindowsIdentity.GetCurrent()) sid = id.User.Value;
            string xml =
"<?xml version=\"1.0\" encoding=\"UTF-16\"?>\r\n" +
"<Task version=\"1.2\" xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\">\r\n" +
"  <RegistrationInfo><Description>Opens Jabake VPN. It needs administrator rights to create its network adapter.</Description></RegistrationInfo>\r\n" +
"  <Triggers />\r\n" +
"  <Principals><Principal id=\"Author\"><UserId>" + sid + "</UserId><LogonType>InteractiveToken</LogonType><RunLevel>HighestAvailable</RunLevel></Principal></Principals>\r\n" +
"  <Settings>\r\n" +
"    <MultipleInstancesPolicy>Parallel</MultipleInstancesPolicy>\r\n" +
"    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>\r\n" +
"    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>\r\n" +
"    <AllowHardTerminate>true</AllowHardTerminate>\r\n" +
"    <StartWhenAvailable>false</StartWhenAvailable>\r\n" +
"    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>\r\n" +
"    <IdleSettings><StopOnIdleEnd>false</StopOnIdleEnd><RestartOnIdle>false</RestartOnIdle></IdleSettings>\r\n" +
"    <AllowStartOnDemand>true</AllowStartOnDemand>\r\n" +
"    <Enabled>true</Enabled>\r\n" +
"    <Hidden>false</Hidden>\r\n" +
"    <RunOnlyIfIdle>false</RunOnlyIfIdle>\r\n" +
"    <WakeToRun>false</WakeToRun>\r\n" +
"    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>\r\n" +
"    <Priority>4</Priority>\r\n" +
"  </Settings>\r\n" +
"  <Actions Context=\"Author\"><Exec><Command>\"" + System.Security.SecurityElement.Escape(App.ExePath) + "\"</Command><Arguments>--from-task</Arguments></Exec></Actions>\r\n" +
"</Task>\r\n";
            string tmp = Path.Combine(Path.GetTempPath(), "jabake-task-" + Guid.NewGuid().ToString("N") + ".xml");
            File.WriteAllText(tmp, xml, Encoding.Unicode);
            string outText;
            int code = App.RunHidden("schtasks.exe", "/Create /TN \"" + App.TaskName + "\" /XML \"" + tmp + "\" /F", 20000, out outText);
            try { File.Delete(tmp); } catch { }
            return code;
        }

        public static void UnregisterTask()
        {
            string o;
            App.RunHidden("schtasks.exe", "/Delete /TN \"" + App.TaskName + "\" /F", 20000, out o);
        }

        public static bool RunTask()
        {
            string o;
            int code = App.RunHidden("schtasks.exe", "/Run /TN \"" + App.TaskName + "\"", 15000, out o);
            return code == 0;
        }
    }
}
