// "Feeds Ledger Setup.exe": a windowed installer for Feeds Ledger -- no terminal.
//   1. Asks what this PC is: a Member PC (runs the app for itself) or the
//      Host PC (also serves the public address https://feeds-ledger.pages.dev
//      and sends the weekly Discord reminder).
//   2. Asks for the settings: the passphrase for the shared settings
//      (.env.enc), or the database URL; on a host, the host key if needed.
//   3. Runs installer\setup.ps1 -Unattended with those answers and shows its
//      progress (Node.js, Git, download/update, settings, build, background
//      tasks, public address). setup.ps1 does the actual work, so the
//      terminal way (install.bat) and this window always do the same thing.
// Which setup.ps1 it runs: the one next to it when it sits in a Feeds Ledger
// folder; otherwise the newest one from GitHub; otherwise (offline) the copy
// built into this .exe. It asks for administrator rights once (manifest),
// because the app runs as a background task that starts with Windows.
// Running it again updates the app and keeps the settings.
// Rebuild with installer\build-launcher.bat. Written for C# 5 (the compiler
// that comes with Windows).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

static class Program
{
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();

    [STAThread]
    static int Main(string[] args)
    {
        try { SetProcessDPIAware(); } catch { }
        ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        var form = new SetupForm();
        // --screenshot <folder>: saves each page as a PNG and exits (for checking the design).
        if (args.Length == 2 && args[0] == "--screenshot") { form.SaveScreenshots(args[1]); return 0; }
        Application.Run(form);
        return form.ExitCode;
    }
}

static class Theme
{
    public static readonly Color Bg = Color.FromArgb(0x0b, 0x12, 0x0f);
    public static readonly Color Surface = Color.FromArgb(0x11, 0x1b, 0x16);
    public static readonly Color Surface2 = Color.FromArgb(0x19, 0x26, 0x1f);
    public static readonly Color Border = Color.FromArgb(0x2a, 0x3b, 0x32);
    public static readonly Color Text = Color.FromArgb(0xec, 0xfd, 0xf5);
    public static readonly Color Text2 = Color.FromArgb(0xa3, 0xb8, 0xad);
    public static readonly Color Muted = Color.FromArgb(0x6b, 0x80, 0x75);
    public static readonly Color Accent = Color.FromArgb(0x4a, 0xde, 0x80);
    public static readonly Color Green = Color.FromArgb(0x22, 0xc5, 0x5e);
    public static readonly Color GreenDark = Color.FromArgb(0x16, 0xa3, 0x4a);
    public static readonly Color Amber = Color.FromArgb(0xfb, 0xbf, 0x24);
    public static readonly Color Red = Color.FromArgb(0xf8, 0x71, 0x71);
    public static readonly Font Body = new Font("Segoe UI", 10f);
    public static readonly Font Small = new Font("Segoe UI", 9f);
    public static readonly Font Bold = new Font("Segoe UI Semibold", 10.5f);
    public static readonly Font Heading = new Font("Segoe UI Semibold", 13f);
    public static readonly Font Title = new Font("Segoe UI Semibold", 20f);
    public static readonly Font Mono = new Font("Consolas", 9f);
    public static readonly Font Glyph = new Font("Segoe UI Symbol", 11f);
}

// A selectable option card (Member PC / Host PC).
class Card : Panel
{
    public bool Selected;
    readonly Label title, desc;
    public event EventHandler Picked;

    public Card(string titleText, string descText)
    {
        BackColor = Theme.Surface;
        Cursor = Cursors.Hand;
        DoubleBuffered = true;
        title = new Label { Text = titleText, Font = Theme.Bold, ForeColor = Theme.Text, AutoSize = false, Location = new Point(44, 14), Size = new Size(600, 24), BackColor = Color.Transparent };
        desc = new Label { Text = descText, Font = Theme.Small, ForeColor = Theme.Text2, AutoSize = false, Location = new Point(44, 40), Size = new Size(600, 40), BackColor = Color.Transparent };
        Controls.Add(title);
        Controls.Add(desc);
        foreach (Control c in new Control[] { this, title, desc })
            c.Click += (s, e) => { if (Picked != null) Picked(this, EventArgs.Empty); };
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using (var pen = new Pen(Selected ? Theme.Accent : Theme.Border, Selected ? 2f : 1f))
            g.DrawRectangle(pen, 1, 1, Width - 3, Height - 3);
        var r = new Rectangle(16, 17, 16, 16);
        using (var pen = new Pen(Selected ? Theme.Accent : Theme.Muted, 2f)) g.DrawEllipse(pen, r);
        if (Selected) using (var b = new SolidBrush(Theme.Accent)) g.FillEllipse(b, 20, 21, 8, 8);
    }
}

class SetupForm : Form
{
    public int ExitCode = 1;

    const string AppName = "Feeds Ledger";
    const string LatestScript = "https://raw.githubusercontent.com/jorsen/coop-ledger/main/installer/setup.ps1";
    const string LocalSite = "http://localhost:3100";
    const string PublicSite = "https://feeds-ledger.pages.dev";
    const string TunnelTask = "CoopLedger Public URL";
    static readonly string[] StepNames =
    {
        "Check this PC (Node.js, Git)",
        "Download or update the app",
        "Settings",
        "Install and build the app",
        "Run it in the background",
        "Public address",
    };

    readonly string here, dir;
    readonly bool hereIsCopy;
    bool hadDatabase, hadKey, wasHost;

    Label subtitle;
    Panel body;
    Button backBtn, nextBtn, cancelBtn;
    int page;

    // Page 1.
    Card memberCard, hostCard;
    bool host;

    // Page 2.
    TextBox passBox, urlBox, keyBox;
    CheckBox awakeBox;
    bool useUrl, changeDatabase, keepAwake = true;

    // Page 3.
    readonly Label[] glyphs = new Label[StepNames.Length];
    readonly Label[] stepTexts = new Label[StepNames.Length];
    int currentStep = -1;
    Label stepNow, errorLabel;
    ProgressBar bar;
    TextBox logBox;
    LinkLabel detailsLink;
    bool running, failed;
    string failMessage;
    readonly List<string> warnings = new List<string>();
    readonly StringBuilder log = new StringBuilder();
    Process proc;

    public SetupForm()
    {
        here = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
        hereIsCopy = File.Exists(Path.Combine(here, "package.json")) && File.Exists(Path.Combine(here, @"installer\setup.ps1"));
        // Same rule as setup.ps1: a git copy is used in place; anything else installs into the user's folder.
        dir = hereIsCopy && Directory.Exists(Path.Combine(here, ".git"))
            ? here
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), AppName);
        string env = ReadText(Path.Combine(dir, ".env"));
        hadDatabase = Regex.IsMatch(env, @"(?m)^DATABASE_URL=postgres");
        hadKey = Regex.IsMatch(env, @"(?m)^LINK_SECRET=\S{32,}");
        wasHost = TaskExists(TunnelTask);
        host = wasHost || !hadDatabase;

        SuspendLayout();
        AutoScaleDimensions = new SizeF(96f, 96f);
        AutoScaleMode = AutoScaleMode.Dpi;
        Text = AppName + " setup";
        ClientSize = new Size(720, 580);
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        BackColor = Theme.Bg;
        ForeColor = Theme.Text;
        Font = Theme.Body;
        try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

        var header = new Panel { Location = new Point(0, 0), Size = new Size(720, 92), BackColor = Theme.Surface };
        var logo = new PictureBox { Location = new Point(28, 22), Size = new Size(48, 48), SizeMode = PictureBoxSizeMode.Zoom, BackColor = Color.Transparent };
        try { logo.Image = new Icon(Icon, 48, 48).ToBitmap(); } catch { }
        header.Controls.Add(logo);
        header.Controls.Add(new Label { Text = AppName, Font = Theme.Title, ForeColor = Theme.Accent, AutoSize = true, Location = new Point(86, 14), BackColor = Color.Transparent });
        subtitle = new Label { Font = Theme.Small, ForeColor = Theme.Text2, AutoSize = false, Size = new Size(600, 20), Location = new Point(91, 56), BackColor = Color.Transparent };
        header.Controls.Add(subtitle);
        header.Controls.Add(new Panel { Location = new Point(0, 91), Size = new Size(720, 1), BackColor = Theme.Border });
        Controls.Add(header);

        body = new Panel { Location = new Point(0, 92), Size = new Size(720, 420), BackColor = Theme.Bg };
        Controls.Add(body);

        Controls.Add(new Panel { Location = new Point(0, 512), Size = new Size(720, 1), BackColor = Theme.Border });
        cancelBtn = MakeButton("Cancel", false, new Point(28, 530));
        backBtn = MakeButton("Back", false, new Point(452, 530));
        nextBtn = MakeButton("Next", true, new Point(580, 530));
        cancelBtn.Click += (s, e) => Close();
        backBtn.Click += (s, e) => OnBack();
        nextBtn.Click += (s, e) => OnNext();
        Controls.AddRange(new Control[] { cancelBtn, backBtn, nextBtn });
        AcceptButton = nextBtn;

        ResumeLayout(false);
        PerformLayout();
        ShowPage(0);
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (running)
        {
            if (MessageBox.Show(this, "Setup is still running. Stop it and close?", AppName + " setup", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes)
            {
                e.Cancel = true;
                return;
            }
            KillSetup();
        }
        base.OnFormClosing(e);
    }

    // ---------- Helpers ----------

    static string ReadText(string file)
    {
        try { return File.Exists(file) ? File.ReadAllText(file) : ""; } catch { return ""; }
    }

    static bool TaskExists(string name)
    {
        try
        {
            var psi = new ProcessStartInfo("schtasks.exe", "/query /tn \"" + name + "\"") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
            using (var p = Process.Start(psi)) { p.StandardOutput.ReadToEnd(); p.WaitForExit(); return p.ExitCode == 0; }
        }
        catch { return false; }
    }

    static Button MakeButton(string text, bool primary, Point at)
    {
        var b = new Button
        {
            Text = text, Location = at, Size = new Size(112, 36), FlatStyle = FlatStyle.Flat, Cursor = Cursors.Hand,
            Font = Theme.Bold, BackColor = primary ? Theme.Green : Theme.Surface2, ForeColor = primary ? Theme.Bg : Theme.Text,
        };
        b.FlatAppearance.BorderColor = primary ? Theme.Green : Theme.Border;
        b.FlatAppearance.MouseOverBackColor = primary ? Theme.GreenDark : Theme.Border;
        return b;
    }

    Label AddLabel(string text, Font font, Color color, int x, int y, int w, int h)
    {
        var l = new Label { Text = text, Font = font, ForeColor = color, AutoSize = false, Location = new Point(x, y), Size = new Size(w, h), BackColor = Color.Transparent };
        body.Controls.Add(l);
        return l;
    }

    LinkLabel AddLink(string text, int x, int y, Action onClick)
    {
        var l = new LinkLabel { Text = text, Font = Theme.Small, AutoSize = true, Location = new Point(x, y), LinkColor = Theme.Accent, ActiveLinkColor = Theme.Text, VisitedLinkColor = Theme.Accent, BackColor = Color.Transparent };
        l.LinkClicked += (s, e) => onClick();
        body.Controls.Add(l);
        return l;
    }

    TextBox AddBox(int x, int y, int w, bool secret)
    {
        var t = new TextBox { Location = new Point(x, y), Width = w, Font = new Font("Segoe UI", 11f), BackColor = Theme.Surface2, ForeColor = Theme.Text, BorderStyle = BorderStyle.FixedSingle, UseSystemPasswordChar = secret };
        body.Controls.Add(t);
        return t;
    }

    Panel AddNote(string text, Color accent, int y, int h)
    {
        var p = new Panel { Location = new Point(28, y), Size = new Size(664, h), BackColor = Theme.Surface };
        p.Controls.Add(new Panel { Location = new Point(0, 0), Size = new Size(3, h), BackColor = accent });
        p.Controls.Add(new Label { Text = text, Font = Theme.Small, ForeColor = Theme.Text2, AutoSize = false, Location = new Point(14, 8), Size = new Size(640, h - 14), BackColor = Color.Transparent });
        body.Controls.Add(p);
        return p;
    }

    static void Open(string url)
    {
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); } catch { }
    }

    // ---------- Pages ----------

    void ShowPage(int n)
    {
        page = n;
        body.SuspendLayout();
        foreach (Control c in body.Controls) c.Dispose();
        body.Controls.Clear();
        backBtn.Visible = n == 1 || (n == 2 && failed);
        nextBtn.Visible = true;
        nextBtn.Enabled = true;
        cancelBtn.Visible = n < 3;
        if (n == 0) PageRole();
        else if (n == 1) PageSettings();
        else if (n == 2) PageInstall();
        else PageDone();
        body.ResumeLayout();
    }

    void PageRole()
    {
        subtitle.Text = "Setup  ·  step 1 of 3: this PC";
        nextBtn.Text = "Next";
        AddLabel("What will this PC do?", Theme.Heading, Theme.Text, 28, 22, 660, 28);
        AddLabel("Folder: " + dir, Theme.Small, Theme.Muted, 28, 52, 660, 20);

        memberCard = new Card("Member PC", "Runs Feeds Ledger on this PC only (" + LocalSite + "). Pick this for every PC except the host.") { Location = new Point(28, 86), Size = new Size(664, 86) };
        hostCard = new Card("Host PC", "Also serves the public address " + PublicSite + " that anyone can open from any phone or network, and sends the weekly Discord reminder. Only one PC at a time.") { Location = new Point(28, 184), Size = new Size(664, 86) };
        memberCard.Picked += (s, e) => PickRole(false);
        hostCard.Picked += (s, e) => PickRole(true);
        body.Controls.Add(memberCard);
        body.Controls.Add(hostCard);
        PickRole(host);

        if (wasHost)
            AddNote("This PC is the host right now. Choosing Member PC stops the public address here -- do that when another PC takes over hosting.", Theme.Amber, 290, 52);
        else
            AddNote("Moving hosting to this PC? It takes over the public address as soon as it starts. Set the old host to Member PC so the two don't take turns.", Theme.Border, 290, 52);
    }

    void PickRole(bool isHost)
    {
        host = isHost;
        memberCard.Selected = !isHost;
        hostCard.Selected = isHost;
        memberCard.Invalidate();
        hostCard.Invalidate();
    }

    void PageSettings()
    {
        subtitle.Text = "Setup  ·  step 2 of 3: settings";
        nextBtn.Text = "Install";
        passBox = urlBox = keyBox = null;
        awakeBox = null;
        int y = 22;
        AddLabel("Settings", Theme.Heading, Theme.Text, 28, y, 660, 28);
        y += 40;

        AddLabel("Database", Theme.Bold, Theme.Text, 28, y, 300, 24);
        y += 28;
        if (hadDatabase && !changeDatabase)
        {
            AddLabel("✓  Already set on this PC.", Theme.Body, Theme.Green, 28, y, 300, 24);
            AddLink("Change it", 330, y + 2, () => { changeDatabase = true; ShowPage(1); });
            y += 40;
        }
        else if (!useUrl)
        {
            AddLabel("Passphrase for the shared settings (ask the admin):", Theme.Small, Theme.Text2, 28, y, 660, 20);
            passBox = AddBox(28, y + 22, 420, false);
            AddLink("I have the database URL instead", 462, y + 26, () => { useUrl = true; ShowPage(1); });
            y += 70;
        }
        else
        {
            AddLabel("Database URL (postgresql://...):", Theme.Small, Theme.Text2, 28, y, 660, 20);
            urlBox = AddBox(28, y + 22, 520, false);
            AddLink("Use the passphrase", 562, y + 26, () => { useUrl = false; ShowPage(1); });
            y += 70;
        }

        if (host)
        {
            // The host key normally comes with the passphrase (.env.enc).
            bool needKey = useUrl || (hadDatabase && !changeDatabase && !hadKey);
            if (needKey)
            {
                AddLabel("Host key", Theme.Bold, Theme.Text, 28, y, 300, 24);
                y += 28;
                AddLabel("LINK_SECRET from the admin -- lets this PC update the public address:", Theme.Small, Theme.Text2, 28, y, 660, 20);
                keyBox = AddBox(28, y + 22, 520, true);
                var show = new CheckBox { Text = "Show", Font = Theme.Small, ForeColor = Theme.Text2, AutoSize = true, Location = new Point(560, y + 26), BackColor = Color.Transparent };
                show.CheckedChanged += (s, e) => keyBox.UseSystemPasswordChar = !show.Checked;
                body.Controls.Add(show);
                y += 70;
            }
            awakeBox = new CheckBox { Text = "Keep this PC awake while plugged in (recommended for the host)", Checked = keepAwake, Font = Theme.Body, ForeColor = Theme.Text, AutoSize = true, Location = new Point(28, y), BackColor = Color.Transparent };
            awakeBox.CheckedChanged += (s, e) => keepAwake = awakeBox.Checked;
            body.Controls.Add(awakeBox);
            y += 40;
            AddNote("The public address " + PublicSite + " starts by itself with Windows -- no Cloudflare account or sign-in needed on this PC.", Theme.Green, y, 46);
        }
        else if (wasHost)
        {
            AddNote("Member PC: the public address and the weekly Discord reminder stop on this PC.", Theme.Amber, y, 46);
        }

        TextBox first = passBox ?? urlBox ?? keyBox;
        if (first != null && IsHandleCreated) BeginInvoke(new Action(() => first.Focus()));
    }

    void PageInstall()
    {
        subtitle.Text = "Setup  ·  step 3 of 3: installing";
        nextBtn.Text = "Retry";
        nextBtn.Visible = failed;
        AddLabel(failed ? "Setup stopped" : "Installing " + AppName + "...", Theme.Heading, Theme.Text, 28, 22, 660, 28);

        int y = 62;
        for (int i = 0; i < StepNames.Length; i++)
        {
            bool done = i < currentStep || (i == currentStep && !running && !failed && currentStep >= 0);
            bool bad = failed && i == currentStep;
            string glyph = bad ? "✗" : done ? "✓" : i == currentStep ? "●" : "○";
            Color color = bad ? Theme.Red : done ? Theme.Green : i == currentStep ? Theme.Accent : Theme.Muted;
            glyphs[i] = AddLabel(glyph, Theme.Glyph, color, 28, y - 2, 26, 24);
            stepTexts[i] = AddLabel(StepNames[i], Theme.Body, done ? Theme.Text2 : Theme.Text, 56, y, 600, 22);
            y += 29;
        }
        y += 8;
        bar = new ProgressBar { Location = new Point(28, y), Size = new Size(664, 8), Style = ProgressBarStyle.Marquee, MarqueeAnimationSpeed = 25, Visible = !failed };
        body.Controls.Add(bar);
        stepNow = AddLabel("", Theme.Small, Theme.Text2, 28, y + 14, 664, 20);
        stepNow.Visible = !failed;
        errorLabel = AddLabel(failMessage ?? "", Theme.Small, Theme.Red, 28, y + 14, 664, 40);
        errorLabel.Visible = failed;
        detailsLink = AddLink("Show details", 28, y + 58, ToggleDetails);

        logBox = new TextBox
        {
            Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, WordWrap = true, Font = Theme.Mono,
            BackColor = Theme.Surface, ForeColor = Theme.Text2, BorderStyle = BorderStyle.None,
            Location = new Point(28, 50), Size = new Size(664, 356), Visible = false, Text = log.ToString(),
        };
        body.Controls.Add(logBox);
    }

    void ToggleDetails()
    {
        if (logBox.Visible)
        {
            logBox.Visible = false;
            detailsLink.Location = new Point(28, bar.Bottom + 50);
            detailsLink.Text = "Show details";
            return;
        }
        logBox.Visible = true;
        logBox.BringToFront();
        detailsLink.Location = new Point(28, 24);
        detailsLink.Text = "Hide details";
        detailsLink.BringToFront();
        logBox.SelectionStart = logBox.TextLength;
        logBox.ScrollToCaret();
    }

    void PageDone()
    {
        subtitle.Text = "Setup complete";
        nextBtn.Text = "Finish";
        backBtn.Visible = false;
        AddLabel("✓", new Font("Segoe UI Symbol", 30f), Theme.Green, 28, 18, 60, 56);
        AddLabel(AppName + " is installed and running", Theme.Heading, Theme.Text, 84, 30, 600, 28);
        AddLabel("It runs in the background, starts with Windows and restarts itself if it crashes.", Theme.Small, Theme.Text2, 86, 60, 600, 20);

        int y = 104;
        AddLabel("On this PC", Theme.Bold, Theme.Text, 28, y, 190, 24);
        AddLink(LocalSite, 220, y + 3, () => Open(LocalSite));
        y += 34;
        if (host)
        {
            AddLabel("Public address", Theme.Bold, Theme.Text, 28, y, 190, 24);
            AddLink(PublicSite, 220, y + 3, () => Open(PublicSite));
            AddLabel("Works from any phone or network while this PC is on.", Theme.Small, Theme.Text2, 220, y + 24, 470, 20);
            y += 56;
        }
        AddLabel("Shortcut", Theme.Bold, Theme.Text, 28, y, 190, 24);
        AddLabel("\"" + AppName + "\" on the desktop opens it.", Theme.Body, Theme.Text2, 220, y, 470, 24);
        y += 34;
        AddLabel("Folder", Theme.Bold, Theme.Text, 28, y, 190, 24);
        AddLink(dir, 220, y + 3, () => Open(dir));
        y += 40;
        if (warnings.Count > 0)
        {
            int h = 22 + 18 * Math.Min(warnings.Count, 3);
            AddNote("Heads up: " + string.Join("\n", warnings.GetRange(0, Math.Min(warnings.Count, 3)).ToArray()), Theme.Amber, y, h);
            y += h + 12;
        }
        var openBtn = MakeButton("Open " + AppName, false, new Point(28, Math.Min(y, 330)));
        openBtn.Width = 170;
        openBtn.Click += (s, e) => Open(host ? PublicSite : LocalSite);
        body.Controls.Add(openBtn);
        AddLabel("To update: run this setup again.  To remove it: uninstall.bat in the folder.", Theme.Small, Theme.Muted, 28, 386, 664, 20);
    }

    void OnBack()
    {
        if (page == 1) ShowPage(0);
        else if (page == 2 && failed && !running) { failed = false; ShowPage(1); }
    }

    void OnNext()
    {
        if (page == 0) { ShowPage(1); return; }
        if (page == 1)
        {
            if (passBox != null && passBox.Text.Trim().Length == 0) { Warn("Enter the passphrase (ask the admin), or use the database URL."); return; }
            if (urlBox != null && !Regex.IsMatch(urlBox.Text.Trim(), @"^postgres(ql)?://\S+$")) { Warn("The database URL should start with postgresql://"); return; }
            if (keyBox != null && keyBox.Text.Trim().Length > 0 && keyBox.Text.Trim().Length < 32) { Warn("That host key looks too short -- copy the whole LINK_SECRET."); return; }
            if (keyBox != null && keyBox.Text.Trim().Length == 0 &&
                MessageBox.Show(this, "Without the host key the app runs on this PC, but the public address won't point here. Continue anyway?", AppName + " setup", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                return;
            answers = new Dictionary<string, string>
            {
                { "SETUP_PASSPHRASE", passBox != null ? passBox.Text.Trim() : "" },
                { "SETUP_DATABASE_URL", urlBox != null ? urlBox.Text.Trim() : "" },
                { "SETUP_HOST_KEY", keyBox != null ? keyBox.Text.Trim() : "" },
            };
            StartInstall();
            return;
        }
        if (page == 2 && failed) { StartInstall(); return; }
        if (page == 3) { ExitCode = 0; Close(); }
    }

    void Warn(string msg)
    {
        MessageBox.Show(this, msg, AppName + " setup", MessageBoxButtons.OK, MessageBoxIcon.Information);
    }

    // ---------- Install (runs installer\setup.ps1 -Unattended) ----------

    Dictionary<string, string> answers;

    void StartInstall()
    {
        failed = false;
        failMessage = null;
        warnings.Clear();
        currentStep = -1;
        running = true;
        ShowPage(2);
        nextBtn.Visible = false;
        backBtn.Visible = false;
        new Thread(InstallThread) { IsBackground = true }.Start();
    }

    void InstallThread()
    {
        string error = null;
        try
        {
            Status("Getting the setup script...");
            string script = FindScript();
            Log("Setup script: " + script);
            string args = "-NoProfile -ExecutionPolicy Bypass -File \"" + script + "\" -Unattended -Role " + (host ? "host" : "member") +
                (host && keepAwake ? " -KeepAwake" : "") + " -LauncherDir \"" + here + "\"";
            var psi = new ProcessStartInfo("powershell.exe", args)
            {
                UseShellExecute = false, CreateNoWindow = true,
                RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true,
            };
            psi.EnvironmentVariables["NO_COLOR"] = "1";
            psi.EnvironmentVariables["npm_config_update_notifier"] = "false";
            foreach (var kv in answers) psi.EnvironmentVariables[kv.Key] = kv.Value;
            using (proc = new Process { StartInfo = psi })
            {
                DataReceivedEventHandler h = (s, e) => { if (e.Data != null) OnLine(e.Data); };
                proc.OutputDataReceived += h;
                proc.ErrorDataReceived += h;
                proc.Start();
                proc.StandardInput.Close(); // never wait for typed answers
                proc.BeginOutputReadLine();
                proc.BeginErrorReadLine();
                proc.WaitForExit();
                if (proc.ExitCode != 0 && error == null)
                    error = failMessage ?? "Setup stopped (exit code " + proc.ExitCode + ") -- see the details.";
            }
        }
        catch (Exception e)
        {
            error = e.Message;
        }
        proc = null;
        Ui(() =>
        {
            running = false;
            if (error != null)
            {
                failed = true;
                failMessage = error;
                if (currentStep < 0) currentStep = 0;
                ShowPage(2);
                return;
            }
            currentStep = StepNames.Length;
            Open(host ? PublicSite : LocalSite);
            ShowPage(3);
        });
    }

    static readonly Regex StepLine = new Regex(@"STEP (\d+) of \d+");
    static readonly Regex Ansi = new Regex(@"\x1b\[[0-9;?]*[A-Za-z]");
    bool afterFail;

    void OnLine(string raw)
    {
        string line = Ansi.Replace(raw, "");
        Log(line);
        string t = line.Trim();
        var m = StepLine.Match(line);
        if (m.Success)
        {
            int n = int.Parse(m.Groups[1].Value) - 1;
            Ui(() => SetStep(n));
            return;
        }
        if (t.StartsWith("[FAIL]"))
        {
            failMessage = t.Substring(6).Trim();
            afterFail = true;
            return;
        }
        if (afterFail && t.Length > 0 && !t.StartsWith("A full log") && !t.StartsWith("Fix the problem"))
        {
            failMessage += " " + t; // the first help line
            afterFail = false;
            return;
        }
        if (t.StartsWith("[ !! ]")) { lock (warnings) warnings.Add(t.Substring(6).Trim()); }
        if (t.StartsWith("[ OK ]") || t.StartsWith("[ !! ]")) Status(t.Substring(6).Trim());
    }

    void SetStep(int n)
    {
        if (n < 0 || n >= StepNames.Length || glyphs[n] == null) return;
        for (int i = 0; i < n; i++)
        {
            glyphs[i].Text = "✓";
            glyphs[i].ForeColor = Theme.Green;
            stepTexts[i].ForeColor = Theme.Text2;
        }
        glyphs[n].Text = "●";
        glyphs[n].ForeColor = Theme.Accent;
        currentStep = n;
        stepNow.Text = StepNames[n] + "...";
    }

    // The setup script: next to this .exe, else the newest from GitHub, else the built-in copy.
    string FindScript()
    {
        string local = Path.Combine(here, @"installer\setup.ps1");
        if (hereIsCopy) return local;
        string tmp = Path.Combine(Path.GetTempPath(), "feeds-ledger-setup.ps1");
        try
        {
            using (var web = new WebClient())
            {
                web.Headers.Add("User-Agent", "FeedsLedgerSetup");
                web.DownloadFile(LatestScript + "?t=" + DateTime.UtcNow.Ticks, tmp);
            }
            return tmp;
        }
        catch (WebException e)
        {
            Log("Could not get the newest setup script (" + e.Message + "); using the built-in copy.");
            using (var res = Assembly.GetExecutingAssembly().GetManifestResourceStream("setup.ps1"))
            using (var file = File.Create(tmp))
                res.CopyTo(file);
            return tmp;
        }
    }

    void KillSetup()
    {
        var p = proc;
        if (p == null) return;
        try
        {
            using (var k = Process.Start(new ProcessStartInfo("taskkill.exe", "/T /F /PID " + p.Id) { UseShellExecute = false, CreateNoWindow = true }))
                k.WaitForExit(5000);
        }
        catch { }
    }

    void Ui(Action a)
    {
        if (IsDisposed || !IsHandleCreated) return;
        try { Invoke(a); } catch (ObjectDisposedException) { } catch (InvalidOperationException) { }
    }

    void Log(string line)
    {
        lock (log) log.AppendLine(line);
        Ui(() => { if (logBox != null && !logBox.IsDisposed) logBox.AppendText(line + "\r\n"); });
    }

    void Status(string text)
    {
        Ui(() => { if (stepNow != null && !stepNow.IsDisposed) stepNow.Text = text; });
    }

    // ---------- Design check ----------

    public void SaveScreenshots(string folder)
    {
        Directory.CreateDirectory(folder);
        StartPosition = FormStartPosition.Manual;
        Location = new Point(-4000, -4000);
        ShowInTaskbar = false;
        Show();
        Application.DoEvents();
        Action<string> snap = name =>
        {
            Refresh();
            Application.DoEvents();
            using (var bmp = new Bitmap(Width, Height))
            {
                DrawToBitmap(bmp, new Rectangle(0, 0, Width, Height));
                bmp.Save(Path.Combine(folder, name + ".png"));
            }
        };
        host = true; ShowPage(0); snap("1-role");
        hadDatabase = false; useUrl = false; ShowPage(1); snap("2-settings-host");
        useUrl = true; ShowPage(1); snap("3-settings-url");
        host = false; useUrl = false; ShowPage(1); snap("4-settings-member");
        host = true; currentStep = 3; running = true; ShowPage(2); stepNow.Text = "Components installed"; snap("5-installing");
        running = false; failed = true; failMessage = "Wrong passphrase. Double-check it with the admin, then press Back to enter it again."; ShowPage(2); snap("6-failed");
        failed = false; warnings.Add("No host key (LINK_SECRET): the public address will not point to this PC."); ShowPage(3); snap("7-done");
    }
}
