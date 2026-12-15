// Jabake VPN for Windows: window, power button, tray icon.
using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("Jabake VPN")]
[assembly: AssemblyDescription("Jabake VPN")]
[assembly: AssemblyProduct("Jabake VPN")]
[assembly: AssemblyCompany("Jabake VPN")]
[assembly: AssemblyCopyright("Jabake VPN")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]
[assembly: AssemblyInformationalVersion("1.0.0")]

namespace JabakeVPN
{
    enum Look { Off, Busy, On }

    class PowerButton : Control
    {
        Look look = Look.Off;
        bool hover, pressed;
        public event EventHandler Pressed;

        public PowerButton()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint |
                     ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor | ControlStyles.Selectable, true);
            BackColor = Color.Transparent;
            Cursor = Cursors.Hand;
            TabStop = true;
            AccessibleRole = AccessibleRole.PushButton;
            AccessibleName = "Turn Jabake VPN on or off";
        }

        public Look Look { get { return look; } set { if (look != value) { look = value; Invalidate(); } } }

        static Color Fill(Look l)
        {
            switch (l)
            {
                case Look.On: return Color.FromArgb(41, 184, 112);
                case Look.Busy: return Color.FromArgb(247, 168, 38);
                default: return Color.FromArgb(124, 135, 146);
            }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            float w = Math.Min(ClientSize.Width, ClientSize.Height);
            float ring = w * 0.07f;
            var outer = new RectangleF((ClientSize.Width - w) / 2f + 1, (ClientSize.Height - w) / 2f + 1, w - 2, w - 2);
            Color c = Fill(look);
            if (hover && !pressed) c = ControlPaint.Light(c, 0.12f);
            if (pressed) c = ControlPaint.Dark(c, 0.06f);
            using (var halo = new SolidBrush(Color.FromArgb(56, Fill(look)))) g.FillEllipse(halo, outer);
            var inner = RectangleF.Inflate(outer, -ring, -ring);
            using (var b = new SolidBrush(c)) g.FillEllipse(b, inner);
            if (Focused && ShowFocusCues)
                using (var fp = new Pen(SystemColors.Highlight, 2f) { DashStyle = DashStyle.Dot }) g.DrawEllipse(fp, RectangleF.Inflate(outer, -1, -1));

            float cx = inner.X + inner.Width / 2f, cy = inner.Y + inner.Height / 2f;
            float r = inner.Width * 0.22f;
            using (var pen = new Pen(Color.White, inner.Width * 0.055f) { StartCap = LineCap.Round, EndCap = LineCap.Round })
            {
                g.DrawArc(pen, cx - r, cy - r + r * 0.12f, 2 * r, 2 * r, -60, 300);
                g.DrawLine(pen, cx, cy - r * 1.25f, cx, cy - r * 0.15f);
            }
        }

        protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hover = false; pressed = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) { if (e.Button == MouseButtons.Left) { pressed = true; Focus(); Invalidate(); } base.OnMouseDown(e); }
        protected override void OnMouseUp(MouseEventArgs e)
        {
            bool was = pressed;
            pressed = false;
            Invalidate();
            base.OnMouseUp(e);
            if (was && e.Button == MouseButtons.Left && ClientRectangle.Contains(e.Location) && Pressed != null) Pressed(this, EventArgs.Empty);
        }
        protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
        protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }
        protected override bool IsInputKey(Keys k) { return k == Keys.Space || k == Keys.Enter || base.IsInputKey(k); }
        protected override void OnKeyUp(KeyEventArgs e)
        {
            base.OnKeyUp(e);
            if ((e.KeyCode == Keys.Space || e.KeyCode == Keys.Enter) && Pressed != null) Pressed(this, EventArgs.Empty);
        }
    }

    class MainForm : Form
    {
        readonly PowerButton power = new PowerButton();
        readonly Label titleLabel = new Label();
        readonly Label detailLabel = new Label();
        readonly Label versionLabel = new Label();
        readonly Button updateButton = new Button();
        readonly NotifyIcon tray = new NotifyIcon();
        readonly ToolStripMenuItem stateItem = new ToolStripMenuItem("Jabake VPN: Off") { Enabled = false };
        readonly ToolStripMenuItem toggleItem = new ToolStripMenuItem("Turn On");
        readonly ToolStripMenuItem updateItem = new ToolStripMenuItem("Install Update…") { Visible = false };
        readonly System.Windows.Forms.Timer ticker = new System.Windows.Forms.Timer { Interval = 2000 };
        readonly System.Windows.Forms.Timer updateTimer = new System.Windows.Forms.Timer { Interval = 6 * 3600 * 1000 };
        readonly Engines engines = new Engines();
        Icon iconOff, iconBusy, iconOn;

        Key key;
        EngineState state = EngineState.Stopped;
        bool busy, checking, updating, quitting, toldAboutTray;
        string busyText = "";
        string exitIP;
        string route;
        int ticks;
        Manifest pendingUpdate;
        readonly bool reconnectOnStart;

        public MainForm(bool reconnect)
        {
            reconnectOnStart = reconnect;
            Text = "Jabake VPN";
            AutoScaleDimensions = new SizeF(96F, 96F);
            AutoScaleMode = AutoScaleMode.Dpi;
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = SystemColors.Window;
            ClientSize = new Size(360, 492);
            Font = new Font("Segoe UI", 9F);
            Icon = AppIcon(32);

            var pic = new PictureBox { Bounds = new Rectangle(20, 18, 44, 44), SizeMode = PictureBoxSizeMode.Zoom, Image = AppImage() };
            var name = new Label { Text = "Jabake VPN", Bounds = new Rectangle(74, 18, 260, 26), Font = new Font("Segoe UI Semibold", 13F), AutoSize = false };
            versionLabel.Text = "VLESS + REALITY · version " + App.CurrentVersion();
            versionLabel.Bounds = new Rectangle(75, 44, 260, 18);
            versionLabel.ForeColor = SystemColors.GrayText;

            power.Bounds = new Rectangle(96, 80, 168, 168);
            power.Pressed += (s, e) => Toggle();
            power.TabIndex = 0;

            titleLabel.Bounds = new Rectangle(16, 262, 328, 36);
            titleLabel.TextAlign = ContentAlignment.MiddleCenter;
            titleLabel.Font = new Font("Segoe UI Semibold", 16F);
            detailLabel.Bounds = new Rectangle(24, 300, 312, 84);
            detailLabel.TextAlign = ContentAlignment.TopCenter;
            detailLabel.ForeColor = SystemColors.GrayText;
            detailLabel.Font = new Font("Segoe UI", 9.5F);

            updateButton.Bounds = new Rectangle(16, 388, 328, 32);
            updateButton.Visible = false;
            updateButton.Click += (s, e) => InstallUpdate();

            var line = new Label { Bounds = new Rectangle(16, 428, 328, 1), BorderStyle = BorderStyle.Fixed3D, AutoSize = false };
            var change = new Button { Text = "Change Key…", Bounds = new Rectangle(16, 442, 116, 32) };
            change.Click += (s, e) => PasteKey();
            var copy = new Button { Text = "Copy Key", Bounds = new Rectangle(138, 442, 104, 32) };
            copy.Click += (s, e) => CopyKey();
            var logButton = new Button { Text = "Log", Bounds = new Rectangle(248, 442, 96, 32) };
            logButton.Click += (s, e) => OpenLog();

            Controls.AddRange(new Control[] { pic, name, versionLabel, power, titleLabel, detailLabel, updateButton, line, change, copy, logButton });

            BuildTray();
            ticker.Tick += (s, e) => Tick();
            updateTimer.Tick += (s, e) => CheckForUpdates(false);
        }

        // ---------------------------------------------------------------- icons

        static Stream Res(string name) { return Assembly.GetExecutingAssembly().GetManifestResourceStream(name); }

        static Icon AppIcon(int size)
        {
            using (var s = Res("app.ico")) return s != null ? new Icon(s, size, size) : SystemIcons.Application;
        }

        static Image AppImage()
        {
            using (var s = Res("icon-256.png"))
            {
                if (s == null) return null;
                using (var img = Image.FromStream(s)) return new Bitmap(img);
            }
        }

        static Icon TrayIcon(Color dot)
        {
            int size = Math.Max(16, SystemInformation.SmallIconSize.Width);
            var bmp = new Bitmap(size, size);
            using (var g = Graphics.FromImage(bmp))
            using (var baseIcon = AppIcon(size))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.DrawIcon(baseIcon, new Rectangle(0, 0, size, size));
                float d = size * 0.5f;
                var r = new RectangleF(size - d - 0.5f, size - d - 0.5f, d, d);
                using (var white = new SolidBrush(Color.White)) g.FillEllipse(white, RectangleF.Inflate(r, 1, 1));
                using (var b = new SolidBrush(dot)) g.FillEllipse(b, r);
            }
            return Icon.FromHandle(bmp.GetHicon());
        }

        void BuildTray()
        {
            iconOff = TrayIcon(Color.FromArgb(124, 135, 146));
            iconBusy = TrayIcon(Color.FromArgb(247, 168, 38));
            iconOn = TrayIcon(Color.FromArgb(41, 184, 112));
            var menu = new ContextMenuStrip();
            toggleItem.Click += (s, e) => Toggle();
            updateItem.Click += (s, e) => InstallUpdate();
            var open = new ToolStripMenuItem("Open Jabake VPN");
            open.Font = new Font(open.Font, FontStyle.Bold);
            open.Click += (s, e) => ShowMain();
            var check = new ToolStripMenuItem("Check for Updates…");
            check.Click += (s, e) => CheckForUpdates(true);
            var quit = new ToolStripMenuItem("Quit Jabake VPN");
            quit.Click += (s, e) => Quit();
            menu.Items.AddRange(new ToolStripItem[] { stateItem, toggleItem, updateItem, new ToolStripSeparator(), open, check, new ToolStripSeparator(), quit });
            tray.ContextMenuStrip = menu;
            tray.Icon = iconOff;
            tray.Text = "Jabake VPN";
            tray.Visible = true;
            tray.MouseClick += (s, e) => { if (e.Button == MouseButtons.Left) ShowMain(); };
        }

        // ---------------------------------------------------------------- lifecycle

        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            key = Key.Load();
            UpdateUI();
            ticker.Start();
            updateTimer.Start();
            var t = new System.Windows.Forms.Timer { Interval = 4000 };
            t.Tick += (s, ev) => { t.Stop(); t.Dispose(); CheckForUpdates(false); };
            t.Start();
            if (key == null) BeginInvoke(new Action(PasteKey));
            else if (reconnectOnStart) BeginInvoke(new Action(() => SwitchEngine(true)));
        }

        public void ShowMain()
        {
            if (!Visible) Show();
            if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal;
            Activate();
            BringToFront();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (!quitting && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                Hide();
                if (!toldAboutTray)
                {
                    toldAboutTray = true;
                    tray.ShowBalloonTip(4000, "Jabake VPN is still running",
                        state == EngineState.Stopped ? "It's in the system tray (by the clock)." : "You're still protected. Find it in the system tray (by the clock).", ToolTipIcon.Info);
                }
                return;
            }
            engines.Stop();
            tray.Visible = false;
            base.OnFormClosing(e);
        }

        void Quit()
        {
            if (state != EngineState.Stopped)
            {
                ShowMain();
                var r = MessageBox.Show(this, "Quitting turns the VPN off.", "Quit Jabake VPN?", MessageBoxButtons.OKCancel, MessageBoxIcon.Question);
                if (r != DialogResult.OK) return;
            }
            quitting = true;
            engines.Stop();
            tray.Visible = false;
            Application.Exit();
        }

        // ---------------------------------------------------------------- state

        void Tick()
        {
            ticks++;
            if (busy) return;
            var s = engines.State;
            if (s != state)
            {
                var was = state;
                state = s;
                exitIP = null;
                route = null;
                if (state == EngineState.Partial && was == EngineState.Running)
                {
                    engines.Stop();
                    state = EngineState.Stopped;
                    UpdateUI();
                    tray.ShowBalloonTip(5000, "Jabake VPN disconnected", "One of its engines stopped. Click the power button to reconnect.", ToolTipIcon.Warning);
                    engines.Log("---- an engine stopped unexpectedly");
                    return;
                }
                if (state == EngineState.Running) ScheduleCheck();
            }
            else if (state == EngineState.Running && ticks % 8 == 0)
            {
                ScheduleCheck();
            }
            UpdateUI();
        }

        /// Asks the internet which IP we appear from, and asks the tunnel engine which route it's using.
        void ScheduleCheck()
        {
            if (checking) return;
            checking = true;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                Thread.Sleep(800);
                string ip = "";
                try { ip = App.HttpGet("https://api.ipify.org", 8000, true, null).Trim(); } catch { }
                string r = engines.ActiveRoute();
                BeginInvoke(new Action(() =>
                {
                    checking = false;
                    if (state == EngineState.Running) { exitIP = ip; route = r; UpdateUI(); }
                }));
            });
        }

        string RouteText()
        {
            if (route == "primary") return "Route: main (TCP " + (key != null ? key.Primary.Port : 443) + ")";
            if (route == "backup") return "Route: backup (TCP " + (key != null && key.Backup != null ? key.Backup.Port : 8443) + ")";
            return key != null && key.Backup != null ? "Main + backup routes ready" : "Route: main";
        }

        void UpdateUI()
        {
            string host = key != null ? key.Primary.Host : "";
            string server = engines.ServerIP.Length > 0 ? engines.ServerIP : host;
            Look look = Look.Off;
            string title, detail;
            if (busy)
            {
                look = Look.Busy;
                title = busyText;
                detail = host.Length > 0 ? "Server " + host : "";
            }
            else if (key == null)
            {
                title = "No key yet";
                detail = "Click Change Key… and paste the Jabake key you got from the person who runs your server.";
            }
            else
            {
                switch (state)
                {
                    case EngineState.Running:
                        if (exitIP != null)
                        {
                            if (exitIP == server) { look = Look.On; title = "Protected"; detail = "Your internet goes through your server (" + exitIP + ").\n" + RouteText(); }
                            else if (exitIP.Length == 0) { look = Look.Busy; title = "No internet yet"; detail = "The VPN is on but nothing is getting through. It keeps retrying both routes. If this lasts, turn it off and on, or open the Log."; }
                            else { look = Look.Busy; title = "On, but not tunneling"; detail = "Traffic is leaving from " + exitIP + " instead of " + server + ". Turn it off and on again."; }
                        }
                        else { look = Look.On; title = "Connecting…"; detail = "Checking the tunnel to " + host + "…"; }
                        break;
                    case EngineState.Partial:
                        look = Look.Busy; title = "Half running"; detail = "One of the two engines stopped. Click the button to turn it off, then on again.";
                        break;
                    default:
                        title = "Off"; detail = "Click the button to connect to " + host + ".";
                        break;
                }
            }
            power.Look = look;
            titleLabel.Text = title;
            detailLabel.Text = detail;

            if (pendingUpdate != null)
            {
                updateButton.Text = "Update available: version " + pendingUpdate.Version + " — Install";
                updateButton.Visible = true;
                updateItem.Text = "Install Update (version " + pendingUpdate.Version + ")…";
                updateItem.Visible = true;
            }
            else
            {
                updateButton.Visible = false;
                updateItem.Visible = false;
            }
            updateButton.Enabled = !busy;
            versionLabel.Text = "VLESS + REALITY · version " + App.CurrentVersion();

            bool isOn = state != EngineState.Stopped;
            stateItem.Text = "Jabake VPN: " + title;
            toggleItem.Text = isOn ? "Turn Off" : "Turn On";
            toggleItem.Enabled = !busy;
            tray.Icon = look == Look.On ? iconOn : (look == Look.Busy ? iconBusy : iconOff);
            string tip = "Jabake VPN: " + title;
            tray.Text = tip.Length > 63 ? tip.Substring(0, 63) : tip;
        }

        // ---------------------------------------------------------------- on / off

        void Toggle()
        {
            if (busy) return;
            if (key == null) { PasteKey(); return; }
            SwitchEngine(state == EngineState.Stopped);
        }

        void SwitchEngine(bool on, Action after = null)
        {
            if (busy) return;
            busy = true;
            busyText = on ? "Connecting…" : "Disconnecting…";
            UpdateUI();
            Key k = key;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                string error = "";
                if (on) error = engines.Start(k);
                else engines.Stop();
                BeginInvoke(new Action(() =>
                {
                    busy = false;
                    exitIP = null;
                    route = null;
                    state = engines.State;
                    if (state == EngineState.Running) ScheduleCheck();
                    UpdateUI();
                    if (error.Length > 0) ShowError("Jabake VPN couldn't connect", error);
                    if (after != null) after();
                }));
            });
        }

        // ---------------------------------------------------------------- buttons

        void PasteKey()
        {
            if (busy) return;
            ShowMain();
            using (var dlg = new KeyDialog())
            {
                if (dlg.ShowDialog(this) != DialogResult.OK || dlg.Result == null) { UpdateUI(); return; }
                try { dlg.Result.Save(); }
                catch (Exception e) { ShowError("Couldn't save your key", e.Message); return; }
                key = dlg.Result;
            }
            UpdateUI();
            if (state == EngineState.Stopped)
            {
                var r = MessageBox.Show(this, "Server: " + key.Primary.Host, "Turn on Jabake VPN now?", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
                if (r == DialogResult.Yes) SwitchEngine(true);
            }
            else
            {
                SwitchEngine(false, () => SwitchEngine(true));
            }
        }

        void CopyKey()
        {
            if (key == null) { PasteKey(); return; }
            try { Clipboard.SetText(key.Text); } catch { ShowError("Couldn't copy", "Windows didn't let Jabake VPN use the clipboard. Try again."); return; }
            MessageBox.Show(this, "To use it on an iPhone, paste it into the free OneXray app. Apps built on sing-box (like Hiddify) won't work with this server.\n\nKeep it private: it's your personal key.",
                "Jabake key copied", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }

        void OpenLog()
        {
            if (File.Exists(App.LogFile)) Process.Start("notepad.exe", "\"" + App.LogFile + "\"");
            else ShowError("No log yet", "The log appears after Jabake VPN is turned on for the first time.");
        }

        void ShowError(string title, string text)
        {
            string t = (text ?? "").Trim();
            if (t.Length > 900) t = t.Substring(0, 900) + "…";
            if (t.Length == 0) t = "Unknown error.";
            ShowMain();
            MessageBox.Show(this, t, title, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }

        // ---------------------------------------------------------------- updates

        void CheckForUpdates(bool manual)
        {
            if (updating) return;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                string why;
                Manifest m = Updater.Fetch(out why);
                BeginInvoke(new Action(() =>
                {
                    if (m != null && m.Build > App.CurrentBuild())
                    {
                        bool isNew = pendingUpdate == null || pendingUpdate.Build != m.Build;
                        pendingUpdate = m;
                        UpdateUI();
                        if (manual) InstallUpdate();
                        else if (isNew && !Visible) tray.ShowBalloonTip(5000, "Jabake VPN update available", "Version " + m.Version + " is ready. Open Jabake VPN to install it.", ToolTipIcon.Info);
                        return;
                    }
                    if (m != null) { pendingUpdate = null; UpdateUI(); }
                    if (manual)
                    {
                        if (m != null) MessageBox.Show(this, "You have version " + App.CurrentVersion() + ".", "Jabake VPN is up to date", MessageBoxButtons.OK, MessageBoxIcon.Information);
                        else ShowError("Couldn't check for updates", why);
                    }
                }));
            });
        }

        void InstallUpdate()
        {
            Manifest m = pendingUpdate;
            if (m == null || updating || busy) return;
            ShowMain();
            var r = MessageBox.Show(this, m.Notes.Length > 0 ? m.Notes : "A new version is ready.", "Update to Jabake VPN " + m.Version + "?",
                                    MessageBoxButtons.OKCancel, MessageBoxIcon.Question);
            if (r != DialogResult.OK) return;
            updating = true;
            busy = true;
            busyText = "Updating…";
            UpdateUI();
            Key k = key;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                PreparedUpdate p = Updater.Prepare(m);
                bool wasOn = engines.State != EngineState.Stopped;
                string error = p.Error;
                bool restartEngines = false, relaunch = false;
                Key newKey = null;
                if (error.Length == 0)
                {
                    relaunch = Updater.ReplacesApp(p);
                    if (wasOn && (Updater.TouchesEngines(p) || relaunch || m.Server != null)) { engines.Stop(); restartEngines = true; }
                    error = Updater.Install(p);
                    if (error.Length == 0 && m.Server != null && k != null)
                    {
                        newKey = Updater.ApplyServer(m.Server, k);
                        if (newKey != null && newKey.Text != k.Text) { try { newKey.Save(); } catch { newKey = null; } }
                        else newKey = null;
                    }
                }
                try { Directory.Delete(p.WorkDir, true); } catch { }
                BeginInvoke(new Action(() =>
                {
                    updating = false;
                    busy = false;
                    if (newKey != null) key = newKey;
                    state = engines.State;
                    if (error.Length > 0)
                    {
                        UpdateUI();
                        ShowError("The update didn't install", error + (restartEngines ? "" : "\n\nNothing was changed."));
                        if (restartEngines) SwitchEngine(true);
                        return;
                    }
                    pendingUpdate = null;
                    if (relaunch)
                    {
                        try { Process.Start(new ProcessStartInfo(App.ExePath, wasOn ? "--after-update --reconnect" : "--after-update") { UseShellExecute = false }); }
                        catch (Exception e) { ShowError("Restart Jabake VPN to finish the update", e.Message); }
                        quitting = true;
                        tray.Visible = false;
                        Application.Exit();
                        return;
                    }
                    UpdateUI();
                    if (restartEngines) SwitchEngine(true);
                    MessageBox.Show(this, m.Notes, "Updated to Jabake VPN " + m.Version, MessageBoxButtons.OK, MessageBoxIcon.Information);
                }));
            });
        }
    }

    class KeyDialog : Form
    {
        readonly TextBox box = new TextBox();
        readonly Label error = new Label();
        public Key Result;

        public KeyDialog()
        {
            Text = "Paste your Jabake key";
            AutoScaleDimensions = new SizeF(96F, 96F);
            AutoScaleMode = AutoScaleMode.Dpi;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.CenterParent;
            ClientSize = new Size(460, 268);
            Font = new Font("Segoe UI", 9F);

            var intro = new Label
            {
                Text = "Your personal key starts with vless:// — paste both lines if you have two (main + backup). You get it from the person who runs your Jabake VPN server.",
                Bounds = new Rectangle(16, 14, 428, 44),
            };
            box.Multiline = true;
            box.ScrollBars = ScrollBars.Vertical;
            box.WordWrap = true;
            box.Font = new Font("Consolas", 9F);
            box.Bounds = new Rectangle(16, 62, 428, 120);
            box.AccessibleName = "Jabake key";
            try { string c = Clipboard.GetText(); if (c != null && c.Contains("vless://")) box.Text = c.Trim(); } catch { }
            error.Bounds = new Rectangle(16, 186, 428, 34);
            error.ForeColor = Color.FromArgb(178, 34, 34);
            var save = new Button { Text = "Save", Bounds = new Rectangle(262, 224, 88, 30) };
            var cancel = new Button { Text = "Cancel", Bounds = new Rectangle(356, 224, 88, 30), DialogResult = DialogResult.Cancel };
            save.Click += (s, e) =>
            {
                var k = Key.Parse(box.Text);
                if (k == null) { error.Text = "That doesn't look like a Jabake key. It starts with vless:// and comes from the server setup."; box.Focus(); return; }
                Result = k;
                DialogResult = DialogResult.OK;
                Close();
            };
            AcceptButton = save;
            CancelButton = cancel;
            Controls.AddRange(new Control[] { intro, box, error, save, cancel });
        }
    }

    static class Program
    {
        [DllImport("shcore.dll")] static extern int SetProcessDpiAwareness(int value);
        [DllImport("user32.dll")] static extern bool SetProcessDPIAware();

        static void MakeDpiAware()
        {
            try { SetProcessDpiAwareness(1); return; } catch { }
            try { SetProcessDPIAware(); } catch { }
        }

        [STAThread]
        static int Main(string[] args)
        {
            Func<string, bool> Has = a => Array.IndexOf(args, a) >= 0;

            if (Has("--register-task")) return Launcher.RegisterTask();
            if (Has("--unregister-task")) { Launcher.UnregisterTask(); return 0; }

            // Jabake VPN needs administrator rights to create its network adapter.
            // Normally it starts through its Task Scheduler entry, so Windows doesn't ask every time.
            if (!App.IsElevated())
            {
                if (Launcher.RunTask()) return 0;
                try { Process.Start(new ProcessStartInfo(App.ExePath, "--elevated") { UseShellExecute = true, Verb = "runas" }); }
                catch { }
                return 0;
            }

            bool created;
            var mutex = new Mutex(true, "Local\\JabakeVPN-App", out created);
            var showEvent = new EventWaitHandle(false, EventResetMode.AutoReset, "Local\\JabakeVPN-Show");
            if (!created)
            {
                if (Has("--after-update"))
                {
                    try { created = mutex.WaitOne(20000); } catch (AbandonedMutexException) { created = true; }
                }
                if (!created) { showEvent.Set(); return 0; }
            }

            MakeDpiAware();
            App.EnableModernTls();
            Updater.CleanOldFiles();
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            var form = new MainForm(Has("--reconnect"));
            var listener = new Thread(() =>
            {
                while (true)
                {
                    showEvent.WaitOne();
                    try { form.BeginInvoke(new Action(form.ShowMain)); } catch { }
                }
            }) { IsBackground = true };
            listener.Start();
            Application.Run(form);
            GC.KeepAlive(mutex);
            return 0;
        }
    }
}
